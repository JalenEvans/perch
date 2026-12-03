/// Logic behind the repo's cross-platform check runner (`tool/check.dart`) and
/// template verifier (`tool/verify_templates.dart`).
library perch_tool;

import 'dart:convert';
import 'dart:io';

final RegExp _dartVersion = RegExp(r'Dart SDK version:\s*(\d+)\.(\d+)');

/// Parses the `M.m` Dart version from `dart --version` [output], for example
/// `Dart SDK version: 3.10.4 (stable) ...` gives `3.10`.
///
/// Returns null if no `Dart SDK version: M.m` is found.
String? parseDartVersion(String output) {
  final match = _dartVersion.firstMatch(output);
  return match == null ? null : '${match[1]}.${match[2]}';
}

/// Whether the format check should run for [dartVersion] (`M.m`): true for
/// Dart 3.7 and newer, where the formatter's output stabilized.
bool shouldCheckFormat(String dartVersion) {
  final parts = dartVersion.split('.');
  final major = int.parse(parts[0]);
  final minor = parts.length > 1 ? int.parse(parts[1]) : 0;
  return major > 3 || (major == 3 && minor >= 7);
}

/// The executables of one Flutter SDK.
class SdkPaths {
  /// Creates the paths of the SDK rooted at [sdkDir].
  const SdkPaths({
    required this.sdkDir,
    required this.flutter,
    required this.dart,
  });

  /// The SDK root, for example `$HOME/fvm/versions/3.50.0`.
  final String sdkDir;

  /// `<sdkDir>/bin/flutter`, or `flutter.bat` on Windows.
  final String flutter;

  /// `<sdkDir>/bin/cache/dart-sdk/bin/dart`, or `dart.exe` on Windows.
  final String dart;
}

String _dropTrailingSeparator(String path) {
  var end = path.length;
  while (end > 1 && (path[end - 1] == '/' || path[end - 1] == r'\')) {
    end--;
  }
  return path.substring(0, end);
}

/// Reads [name] from [env]; names are case-insensitive when [ignoreCase].
/// Empty values count as unset.
String? _env(Map<String, String> env, String name, {required bool ignoreCase}) {
  String? value = env[name];
  if (value == null && ignoreCase) {
    for (final entry in env.entries) {
      if (entry.key.toLowerCase() == name.toLowerCase()) {
        value = entry.value;
        break;
      }
    }
  }
  return (value == null || value.isEmpty) ? null : value;
}

/// Resolves the Flutter SDK for [version].
///
/// If [sdkDir] is given it is the SDK root. Otherwise the root is
/// `<cache>/versions/<version>`, where `<cache>` is `env['FVM_CACHE_PATH']`,
/// else `$HOME/fvm` (macOS/Linux) or `%LOCALAPPDATA%\fvm` (Windows).
///
/// [os] is a `Platform.operatingSystem` value (`macos`, `linux`, `windows`),
/// which selects path separators and executable names. Throws
/// [ArgumentError] if no SDK location can be determined from [env].
SdkPaths resolveSdk({
  required String version,
  String? sdkDir,
  required Map<String, String> env,
  required String os,
}) {
  final windows = os == 'windows';
  final sep = windows ? r'\' : '/';

  final String root;
  if (sdkDir != null && sdkDir.isNotEmpty) {
    root = _dropTrailingSeparator(sdkDir);
  } else {
    var cache = _env(env, 'FVM_CACHE_PATH', ignoreCase: windows);
    if (cache == null) {
      if (windows) {
        final local = _env(env, 'LOCALAPPDATA', ignoreCase: true);
        if (local == null) {
          throw ArgumentError(
            'Cannot locate the Flutter SDK: set FVM_CACHE_PATH or '
            'LOCALAPPDATA, or pass --sdk.',
          );
        }
        cache = '${_dropTrailingSeparator(local)}${sep}fvm';
      } else {
        final home = _env(env, 'HOME', ignoreCase: false);
        if (home == null) {
          throw ArgumentError(
            'Cannot locate the Flutter SDK: set FVM_CACHE_PATH or HOME, '
            'or pass --sdk.',
          );
        }
        cache = '${_dropTrailingSeparator(home)}${sep}fvm';
      }
    }
    root = '${_dropTrailingSeparator(cache)}${sep}versions$sep$version';
  }

  final flutter = windows ? 'bin${sep}flutter.bat' : 'bin${sep}flutter';
  final dart = [
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    windows ? 'dart.exe' : 'dart',
  ].join(sep);
  return SdkPaths(
    sdkDir: root,
    flutter: '$root$sep$flutter',
    dart: '$root$sep$dart',
  );
}

/// Reads a file's text, or returns null if it cannot be read.
String? _readFileOrNull(String path) {
  try {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  } on FileSystemException {
    return null;
  }
}

/// The version of the Flutter SDK at [sdkDir], or null. Never throws.
///
/// First `<sdkDir>/bin/cache/flutter.version.json`'s `frameworkVersion`
/// (Flutter 3.50 has no `version` file), then the first line of
/// `<sdkDir>/version` (Flutter 3.10). A JSON that is unusable falls back to
/// the `version` file. [readFile] returns a file's text or null; it defaults
/// to the real file system.
String? sdkVersionAt(String sdkDir, {String? Function(String path)? readFile}) {
  final read = readFile ?? _readFileOrNull;
  String? safeRead(String path) {
    try {
      return read(path);
    } catch (_) {
      return null;
    }
  }

  final json = safeRead('$sdkDir/bin/cache/flutter.version.json');
  if (json != null) {
    try {
      final decoded = jsonDecode(json);
      if (decoded is Map) {
        final value = decoded['frameworkVersion'];
        if (value is String && value.trim().isNotEmpty) return value.trim();
      }
    } on FormatException {
      // Fall through to the version file.
    }
  }

  final text = safeRead('$sdkDir/version')?.trim();
  if (text == null || text.isEmpty) return null;
  final first = text.split('\n').first.trim();
  return first.isEmpty ? null : first;
}

/// Whether [flutterRoot] is a Flutter SDK of exactly [version].
bool flutterRootMatches(
  String? flutterRoot,
  String version, {
  String? Function(String path)? readFile,
}) {
  if (flutterRoot == null || flutterRoot.isEmpty) return false;
  return sdkVersionAt(flutterRoot, readFile: readFile) == version;
}

/// Null if [sdkDir] is the Flutter SDK for [version], else what is wrong: it
/// is not an SDK (no `bin/flutter`, or `bin\flutter.bat` when [os] is
/// `windows`), it is another version, or its version cannot be determined.
String? checkSdkDir(
  String sdkDir,
  String version, {
  required String os,
  bool Function(String path)? fileExists,
  String? Function(String path)? readFile,
}) {
  final sdk = resolveSdk(
    version: version,
    sdkDir: sdkDir,
    env: const <String, String>{},
    os: os,
  );
  final exists = fileExists ?? (path) => File(path).existsSync();
  if (!exists(sdk.flutter)) {
    return '${sdk.sdkDir} is not a Flutter SDK (no ${sdk.flutter}).';
  }
  final actual = sdkVersionAt(sdk.sdkDir, readFile: readFile);
  if (actual == null) {
    return '${sdk.sdkDir} has no version information, so it cannot be '
        'matched to Flutter $version.';
  }
  if (actual != version) {
    return '${sdk.sdkDir} is Flutter $actual, not $version.';
  }
  return null;
}

/// The parsed command line of `tool/verify_templates.dart`.
class VerifyArgs {
  /// Creates arguments with an optional [sdkDir] and the [versions] to check.
  const VerifyArgs({this.sdkDir, required this.versions});

  /// The `--sdk` directory, if given (then [versions] has exactly one entry).
  final String? sdkDir;

  /// The Flutter versions to verify; empty means every installed SDK.
  final List<String> versions;
}

/// Bad command-line usage; the tool exits with [exitCode] (64).
class VerifyUsageError implements Exception {
  /// Creates an error with a [message].
  const VerifyUsageError(this.message);

  /// What is wrong with the arguments.
  final String message;

  /// The process exit code for bad usage.
  int get exitCode => 64;

  @override
  String toString() => message;
}

/// Parses `[--sdk <dir>] [<version>...]`. Throws [VerifyUsageError] for
/// `--sdk` without a directory, an unknown option, or `--sdk` without exactly
/// one version.
VerifyArgs parseVerifyArgs(List<String> args) {
  String? sdkDir;
  final versions = <String>[];
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--sdk') {
      if (i + 1 >= args.length || args[i + 1].startsWith('-')) {
        throw const VerifyUsageError('--sdk needs a directory');
      }
      sdkDir = args[++i];
    } else if (arg.startsWith('-')) {
      throw VerifyUsageError('unknown option $arg');
    } else {
      versions.add(arg);
    }
  }
  if (sdkDir != null && versions.length != 1) {
    throw const VerifyUsageError(
      '--sdk applies to exactly one <flutter-version>',
    );
  }
  return VerifyArgs(sdkDir: sdkDir, versions: versions);
}

/// One command of a check run.
class CheckStep {
  /// Creates a step that runs [executable] with [arguments] in
  /// [workingDirectory].
  const CheckStep({
    required this.package,
    required this.title,
    required this.executable,
    required this.arguments,
    required this.workingDirectory,
  });

  /// The package this step belongs to, relative to the repo root, for example
  /// `packages/perch_cli`.
  final String package;

  /// A human-readable step name, for example `dart format`.
  final String title;

  /// The program to run.
  final String executable;

  /// The program's arguments.
  final List<String> arguments;

  /// The directory to run in.
  final String workingDirectory;
}

/// The package that carries the embedded-template checks.
const String _cliPackage = 'packages/perch_cli';

/// Plans the checks for the packages in [isFlutterPackage] (keys are paths
/// relative to [root]; the value says whether it is a Flutter package), in
/// map order. Per package: `flutter pub get`; for `packages/perch_cli` only,
/// the two embedded-template checks; the format check (only if [checkFormat]);
/// analyze; tests.
///
/// Flutter packages use `flutter analyze --fatal-infos` and `flutter test`;
/// Dart packages use `dart analyze --fatal-infos` and `dart test`. A package's
/// tests are planned only if [hasTests] says it has some (missing keys mean
/// no tests).
List<CheckStep> planChecks({
  required String root,
  required SdkPaths sdk,
  required bool checkFormat,
  required Map<String, bool> isFlutterPackage,
  Map<String, bool> hasTests = const <String, bool>{},
}) {
  final base = _dropTrailingSeparator(root);
  final steps = <CheckStep>[];

  isFlutterPackage.forEach((package, isFlutter) {
    final dir = '$base/$package';
    void add(String title, String executable, List<String> arguments) {
      steps.add(CheckStep(
        package: package,
        title: title,
        executable: executable,
        arguments: arguments,
        workingDirectory: dir,
      ));
    }

    add('flutter pub get', sdk.flutter, const ['pub', 'get']);

    if (package == _cliPackage) {
      add('embedded shell template is up to date', sdk.dart,
          const ['run', 'tool/embed_shell.dart', '--check']);
      add('embedded loader template is up to date', sdk.dart,
          const ['run', 'tool/embed_loader.dart', '--check']);
    }

    if (checkFormat) {
      add('dart format', sdk.dart,
          const ['format', '--output=none', '--set-exit-if-changed', '.']);
    }

    if (isFlutter) {
      add('flutter analyze', sdk.flutter, const ['analyze', '--fatal-infos']);
      if (hasTests[package] ?? false) {
        add('flutter test', sdk.flutter, const ['test']);
      }
    } else {
      add('dart analyze', sdk.dart, const ['analyze', '--fatal-infos']);
      if (hasTests[package] ?? false) {
        add('dart test', sdk.dart, const ['test']);
      }
    }
  });
  return steps;
}

/// Runs one [CheckStep] and returns its exit code.
typedef StepRunner = Future<int> Function(CheckStep step);

/// Runs [steps] in order with [runner], calling [log] with a header before
/// each step, and stops at the first non-zero exit code.
///
/// Returns 0 if every step passed, else the failing step's exit code.
Future<int> runChecks({
  required List<CheckStep> steps,
  required StepRunner runner,
  void Function(String message)? log,
}) async {
  for (final step in steps) {
    log?.call('--- [${step.package}] ${step.title} ---');
    final code = await runner(step);
    if (code != 0) return code;
  }
  return 0;
}

String _normalizeLineEndings(String text) => text.replaceAll('\r\n', '\n');

/// Whether an SDK's generated `values/styles.xml` ([generated]) differs from
/// the copy embedded in our shell ([ours]). Only line endings are ignored.
bool stylesDrift(String generated, String ours) =>
    _normalizeLineEndings(generated) != _normalizeLineEndings(ours);

/// An error naming [sdkName], the file and the first differing line, or null
/// if [generated] and [ours] don't drift.
String? stylesDriftMessage({
  required String sdkName,
  required String generated,
  required String ours,
}) {
  if (!stylesDrift(generated, ours)) return null;
  final a = _normalizeLineEndings(generated).split('\n');
  final b = _normalizeLineEndings(ours).split('\n');
  var line = 0;
  while (line < a.length && line < b.length && a[line] == b[line]) {
    line++;
  }
  return 'values/styles.xml of $sdkName differs from the shell\'s copy at '
      'line ${line + 1}: generated '
      '${line < a.length ? '"${a[line]}"' : '(end of file)'}, ours '
      '${line < b.length ? '"${b[line]}"' : '(end of file)'}.';
}
