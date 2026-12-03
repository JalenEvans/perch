/// Logic behind the repo's cross-platform check runner (`tool/check.dart`) and
/// template verifier (`tool/verify_templates.dart`).
library perch_tool;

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
