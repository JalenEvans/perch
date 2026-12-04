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

/// Reads the command line of `tool/release_check.dart`: the value of `--tag`
/// (passed on as given), or null when there is none.
///
/// Throws [VerifyUsageError] for `--tag` without a name (or followed by an
/// option), an unknown option, or a stray argument.
String? parseReleaseCheckArgs(List<String> args) {
  String? tag;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--tag') {
      if (i + 1 >= args.length || args[i + 1].startsWith('-')) {
        throw const VerifyUsageError('--tag needs a tag name');
      }
      tag = args[++i];
    } else if (arg.startsWith('-')) {
      throw VerifyUsageError('unknown option $arg');
    } else {
      throw VerifyUsageError('unexpected argument $arg');
    }
  }
  return tag;
}

final RegExp _topLevelVersion =
    RegExp(r'^version:[ \t]*(.*)$', multiLine: true);

/// The top-level `version:` of a pubspec, as written (`0.1.0+3` keeps its
/// build metadata) but without quotes, comment and padding. Null when there is
/// none or it is empty. An indented `version:` belongs to something else.
String? pubspecVersionOf(String pubspecText) {
  final match = _topLevelVersion.firstMatch(pubspecText);
  if (match == null) return null;
  var value = match[1]!.replaceFirst(RegExp(r'\s+#.*$'), '').trim();
  if (value.length >= 2 &&
      (value.startsWith('"') && value.endsWith('"') ||
          value.startsWith("'") && value.endsWith("'"))) {
    value = value.substring(1, value.length - 1).trim();
  }
  return value.isEmpty ? null : value;
}

final RegExp _perchVersionConst = RegExp(
  r'''^[ \t]*const\s+(?:String\s+)?perchVersion\s*=\s*(['"])([^'"\r\n]*)\1''',
  multiLine: true,
);

/// The string of the `const String perchVersion = '...';` declaration in
/// [dartSource] (not a commented-out one, and the name must be exact), or null.
String? perchVersionOf(String dartSource) {
  final value = _perchVersionConst.firstMatch(dartSource)?[2];
  return (value == null || value.isEmpty) ? null : value;
}

/// The parsed command line of `tool/release_assets.dart`.
class ReleaseAssetsArgs {
  /// Creates arguments for [command] (`notes` or `checksums`) and [version],
  /// with the [changelog] file (used by `notes`).
  const ReleaseAssetsArgs({
    required this.command,
    required this.version,
    this.changelog = 'CHANGELOG.md',
  });

  /// `notes` or `checksums`.
  final String command;

  /// The release version, without the `v`.
  final String version;

  /// The changelog `notes` reads; `CHANGELOG.md` by default.
  final String changelog;
}

/// Parses `notes <version> [--changelog <file>]` or `checksums <version>`.
/// Throws [VerifyUsageError] for bad usage.
ReleaseAssetsArgs parseReleaseAssetsArgs(List<String> args) {
  if (args.isEmpty) throw const VerifyUsageError('missing command');
  final command = args.first;
  if (command != 'notes' && command != 'checksums') {
    throw VerifyUsageError('unknown command $command');
  }
  String? version;
  var changelog = 'CHANGELOG.md';
  for (var i = 1; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--changelog') {
      if (command != 'notes') {
        throw const VerifyUsageError('--changelog belongs to notes only');
      }
      if (i + 1 >= args.length || args[i + 1].startsWith('-')) {
        throw const VerifyUsageError('--changelog needs a file');
      }
      changelog = args[++i];
    } else if (arg.startsWith('-')) {
      throw VerifyUsageError('unknown option $arg');
    } else if (version != null) {
      throw VerifyUsageError('unexpected argument $arg');
    } else {
      version = arg;
    }
  }
  if (version == null) {
    throw VerifyUsageError('$command needs a <version>');
  }
  return ReleaseAssetsArgs(
    command: command,
    version: version,
    changelog: changelog,
  );
}

/// The `SHA256SUMS` text for the five archives of [version], from the output
/// of `sha256sum`. The output must hold exactly those five: a missing archive
/// or an unexpected file is a [ReleaseError] naming it (a stray file in the
/// release directory should stop the release, not be published unchecked).
String checksumsFromSha256sum(String sha256sumOutput, String version) {
  final digests = parseSha256sumOutput(sha256sumOutput);
  final expected = assetNames(version);
  final missing = expected.where((n) => !digests.containsKey(n)).toList();
  final extra = digests.keys.where((n) => !expected.contains(n)).toList();
  if (missing.isNotEmpty || extra.isNotEmpty) {
    throw ReleaseError(
      'The release assets are not the five archives of $version '
      '(missing: ${missing.isEmpty ? 'none' : missing.join(', ')}; '
      'unexpected: ${extra.isEmpty ? 'none' : extra.join(', ')}).',
    );
  }
  return checksumFile(digests);
}

/// The parsed command line of `tool/check.dart`.
class CheckArgs {
  /// Creates arguments with the Flutter [version], an optional [sdkDir] and
  /// whether to run the shell's Kotlin unit tests ([kotlin]).
  const CheckArgs({required this.version, this.sdkDir, this.kotlin = false});

  /// The Flutter version to check against.
  final String version;

  /// The `--sdk` directory, if given.
  final String? sdkDir;

  /// Whether `--kotlin` was given.
  final bool kotlin;
}

/// Parses `<flutter-version> [--sdk <dir>] [--kotlin]`, in any order. Throws
/// [VerifyUsageError] for no version, a second version, `--sdk` without a
/// directory (or followed by an option), or an unknown option.
CheckArgs parseCheckArgs(List<String> args) {
  String? version;
  String? sdkDir;
  var kotlin = false;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--sdk') {
      if (i + 1 >= args.length || args[i + 1].startsWith('-')) {
        throw const VerifyUsageError('--sdk needs a directory');
      }
      sdkDir = args[++i];
    } else if (arg == '--kotlin') {
      kotlin = true;
    } else if (arg.startsWith('-')) {
      throw VerifyUsageError('unknown option $arg');
    } else if (version != null) {
      throw VerifyUsageError('unexpected argument $arg');
    } else {
      version = arg;
    }
  }
  if (version == null) {
    throw const VerifyUsageError('missing <flutter-version>');
  }
  return CheckArgs(version: version, sdkDir: sdkDir, kotlin: kotlin);
}

final RegExp _flutterSdkDependency = RegExp(
  r'^[ \t]+sdk:[ \t]*flutter(?:[ \t]|\r?$)',
  multiLine: true,
);

/// Whether a pubspec depends on Flutter: some indented `sdk: flutter` line.
/// (`sdk: flutter_test`, an SDK constraint, a `flutter:` section and comments
/// don't count.)
bool pubspecUsesFlutter(String pubspecText) =>
    _flutterSdkDependency.hasMatch(pubspecText);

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
///
/// With [kotlinTests], the shell's JVM unit tests (`apps/perch_shell`'s
/// `:app:testDebugUnitTest`) follow its other steps: first
/// `flutter build apk --debug --config-only` (it generates the Gradle wrapper),
/// then the wrapper ([windows] picks `gradlew.bat`). They need JDK 17+ and
/// the Android SDK, and work only on Flutter 3.50 and newer.
List<CheckStep> planChecks({
  required String root,
  required SdkPaths sdk,
  required bool checkFormat,
  required Map<String, bool> isFlutterPackage,
  Map<String, bool> hasTests = const <String, bool>{},
  bool kotlinTests = false,
  bool windows = false,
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

    if (kotlinTests && package == _shellPackage) {
      add('flutter build apk --config-only (generates the Gradle wrapper)',
          sdk.flutter, const ['build', 'apk', '--debug', '--config-only']);
      steps.add(CheckStep(
        package: package,
        title: 'Kotlin unit tests',
        executable: '$dir/android/${windows ? 'gradlew.bat' : 'gradlew'}',
        arguments: const [':app:testDebugUnitTest'],
        workingDirectory: '$dir/android',
      ));
    }
  });
  return steps;
}

/// The package whose Kotlin unit tests `planChecks` can add.
const String _shellPackage = 'apps/perch_shell';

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

/// Something that cannot be released (a bad tag, a missing changelog entry,
/// a bad checksum).
class ReleaseError implements Exception {
  /// Creates an error with a [message].
  const ReleaseError(this.message);

  /// What cannot be released, and why.
  final String message;

  @override
  String toString() => 'ReleaseError: $message';
}

/// A release tag, read by [versionFromTag].
class ReleaseTag {
  /// Creates a tag with its [version] (no `v`) and whether it is a
  /// [prerelease].
  const ReleaseTag({required this.version, required this.prerelease});

  /// The version, without the leading `v`.
  final String version;

  /// Whether the tag has a `-<prerelease>` part.
  final bool prerelease;
}

final RegExp _releaseTag = RegExp(
  r'^v((?:0|[1-9]\d*)\.(?:0|[1-9]\d*)\.(?:0|[1-9]\d*)'
  r'(-[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?)$',
);

/// Reads [tag], a bare tag name such as `github.ref_name`:
/// `v<major>.<minor>.<patch>` with an optional `-<prerelease>`.
///
/// Throws [ReleaseError] naming [tag] if it is not a release tag.
ReleaseTag versionFromTag(String tag) {
  final match = _releaseTag.firstMatch(tag);
  if (match == null) {
    throw ReleaseError(
      'Not a release tag: "$tag" (expected v<major>.<minor>.<patch> with an '
      'optional -<prerelease>, for example v0.1.0 or v0.2.0-rc.1).',
    );
  }
  return ReleaseTag(version: match[1]!, prerelease: match[2] != null);
}

/// Null if [tag] is the release of [pubspecVersion] (its `+build` metadata is
/// ignored); otherwise a message naming both. A [tag] that is not a release
/// tag gives a message naming the tag.
String? checkTagMatchesPubspec(String tag, String pubspecVersion) {
  final ReleaseTag parsed;
  try {
    parsed = versionFromTag(tag);
  } on ReleaseError catch (e) {
    return e.message;
  }
  final plus = pubspecVersion.indexOf('+');
  final version =
      plus == -1 ? pubspecVersion : pubspecVersion.substring(0, plus);
  if (parsed.version != version) {
    return 'The tag $tag is version ${parsed.version}, but the pubspec says '
        '$version.';
  }
  return null;
}

final RegExp _changelogHeading = RegExp(r'^## \[?([^\]\s]+)\]?(?:\s.*)?$');

/// The text of the `## <version>` section of [changelog]: from after its
/// heading to the next `## ` heading or the end of the file, without
/// surrounding blank lines, with LF line endings. The version must match
/// exactly. Throws [ReleaseError] if it is missing or its body is empty.
String releaseNotes(String changelog, String version) {
  final lines = changelog.replaceAll('\r\n', '\n').split('\n');
  final start = lines.indexWhere((line) {
    final match = _changelogHeading.firstMatch(line);
    return match != null && match[1] == version;
  });
  if (start == -1) {
    throw ReleaseError('The changelog has no "## $version" section.');
  }
  var end = start + 1;
  while (end < lines.length && !lines[end].startsWith('## ')) {
    end++;
  }
  final body = lines.sublist(start + 1, end);
  while (body.isNotEmpty && body.first.trim().isEmpty) {
    body.removeAt(0);
  }
  while (body.isNotEmpty && body.last.trim().isEmpty) {
    body.removeLast();
  }
  if (body.isEmpty) {
    throw ReleaseError('The changelog section "## $version" is empty.');
  }
  return body.join('\n');
}

/// The name of the checksums file of a release.
const String checksumsFileName = 'SHA256SUMS';

final RegExp _sha256 = RegExp(r'^[0-9a-fA-F]{64}$');

/// The text of a `SHA256SUMS` file that `sha256sum -c` reads: one
/// `<64 lowercase hex>  <name>` line per entry, sorted by name, LF endings, a
/// final newline. An empty map gives ''.
///
/// Throws [ReleaseError] for a digest that is not 64 hex digits, or a name
/// that is empty or has whitespace or a path separator.
String checksumFile(Map<String, String> sha256ByName) {
  for (final entry in sha256ByName.entries) {
    if (!_sha256.hasMatch(entry.value)) {
      throw ReleaseError(
        'Not a SHA-256 digest for "${entry.key}": "${entry.value}".',
      );
    }
    if (entry.key.isEmpty || RegExp(r'[\s/\\]').hasMatch(entry.key)) {
      throw ReleaseError(
        'Not a file name for a checksum line: "${entry.key}".',
      );
    }
  }
  final names = sha256ByName.keys.toList()..sort();
  final out = StringBuffer();
  for (final name in names) {
    out.write('${sha256ByName[name]!.toLowerCase()}  $name\n');
  }
  return out.toString();
}

final RegExp _sha256sumLine = RegExp(r'^([0-9a-fA-F]{64}) [ *](\S+)$');

/// Reads the output of `sha256sum <files>` (`<digest>  <name>`, or
/// `<digest> *<name>` in binary mode; a leading `./` on a name is dropped)
/// into a map from name to digest. Blank lines are skipped.
///
/// Throws [ReleaseError] for a line of any other shape, or a name that
/// appears twice.
Map<String, String> parseSha256sumOutput(String text) {
  final out = <String, String>{};
  for (final raw in text.replaceAll('\r\n', '\n').split('\n')) {
    final line = raw.trimRight();
    if (line.isEmpty) continue;
    final match = _sha256sumLine.firstMatch(line);
    if (match == null) {
      throw ReleaseError('Not a sha256sum line: "$line".');
    }
    var name = match[2]!;
    if (name.startsWith('./')) name = name.substring(2);
    if (out.containsKey(name)) {
      throw ReleaseError('"$name" appears twice in the sha256sum output.');
    }
    out[name] = match[1]!;
  }
  return out;
}

/// The five archives of release [version], in order: macOS (arm64, x64),
/// Linux (x64, arm64) as `.tar.gz`, Windows (x64) as `.zip`.
List<String> assetNames(String version) {
  if (version.isEmpty) {
    throw ArgumentError.value(version, 'version', 'must not be empty');
  }
  return <String>[
    'perch-$version-macos-arm64.tar.gz',
    'perch-$version-macos-x64.tar.gz',
    'perch-$version-linux-x64.tar.gz',
    'perch-$version-linux-arm64.tar.gz',
    'perch-$version-windows-x64.zip',
  ];
}

/// What is inconsistent about a release, as messages; empty when consistent.
///
/// Checks that `perchVersion` ([cliVersion]) is the pubspec's version (without
/// `+build`), that the package's copies of the changelog and LICENSE equal the
/// repo-root ones (line endings aside), that the changelog has a non-empty
/// section for the version, and, if [tag] is given, that it is that version's
/// tag.
List<String> releaseProblems({
  required String pubspecVersion,
  required String cliVersion,
  required String rootChangelog,
  required String packageChangelog,
  required String rootLicense,
  required String packageLicense,
  String? tag,
}) {
  String lf(String text) => text.replaceAll('\r\n', '\n');
  final plus = pubspecVersion.indexOf('+');
  final version =
      plus == -1 ? pubspecVersion : pubspecVersion.substring(0, plus);

  final problems = <String>[];
  if (cliVersion != version) {
    problems.add(
      'perchVersion is $cliVersion but the pubspec version is $version.',
    );
  }
  if (lf(rootChangelog) != lf(packageChangelog)) {
    problems.add(
      'packages/perch_cli/CHANGELOG.md differs from the root CHANGELOG.md.',
    );
  }
  if (lf(rootLicense) != lf(packageLicense)) {
    problems.add('packages/perch_cli/LICENSE differs from the root LICENSE.');
  }
  try {
    releaseNotes(rootChangelog, version);
  } on ReleaseError catch (e) {
    problems.add(e.message);
  }
  if (tag != null) {
    final message = checkTagMatchesPubspec(tag, pubspecVersion);
    if (message != null) problems.add(message);
  }
  return problems;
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
