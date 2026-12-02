import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'common.dart';
import 'patch.dart';
import 'sdk.dart';

/// Runs a build tool (`flutter create`, `flutter build`) to completion.
///
/// Like [ProcessRunner], plus a working directory and an environment, which
/// the shell build needs. Injected into `run` so tests can fake it.
typedef BuildRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
});

/// Everything the shell build and the install version check need from the
/// host. Internal; built once per `run`.
class ShellHost {
  /// Creates the host context.
  ///
  /// [loadShellTemplate] is only called when a shell is actually built.
  const ShellHost({
    required this.runner,
    required this.buildRunner,
    required this.environment,
    required this.cacheRoot,
    required this.operatingSystem,
    required Map<String, String> Function() loadShellTemplate,
    required this.out,
    required this.err,
  }) : _loadShellTemplate = loadShellTemplate;

  /// Runs short commands (adb, which).
  final ProcessRunner runner;

  /// Runs flutter create / flutter build.
  final BuildRunner buildRunner;

  /// The process environment (FLUTTER_ROOT, HOME, ...).
  final Map<String, String> environment;

  /// Where built shells are cached; null means `<home>/.perch/shells`.
  final String? cacheRoot;

  /// `Platform.operatingSystem` of the host.
  final String operatingSystem;

  final Map<String, String> Function() _loadShellTemplate;

  /// Shell template files (relative path -> content) overlaid after create.
  ///
  /// Throws [FormatException] if the embedded template is corrupt.
  Map<String, String> get shellTemplate => _loadShellTemplate();

  /// Standard output.
  final StringSink out;

  /// Standard error.
  final StringSink err;

  bool get _windows => operatingSystem == 'windows';

  /// The shell cache root, or null (with a message) if there's no home dir.
  String? resolveCacheRoot() {
    final explicit = cacheRoot;
    if (explicit != null) return explicit;
    final home = environment[_windows ? 'USERPROFILE' : 'HOME'];
    if (home == null || home.isEmpty) {
      err.writeln(
        'Could not find your home directory '
        '(${_windows ? 'USERPROFILE' : 'HOME'} is not set) to cache the '
        'Perch shell in.',
      );
      return null;
    }
    return '$home/.perch/shells';
  }

  /// The `flutter` executable inside the SDK at [root].
  String flutterExecutable(String root) =>
      _windows ? '$root\\bin\\flutter.bat' : '$root/bin/flutter';
}

/// The project directory a shell for [engineRev12] is built in.
String shellBuildDir(String cacheRoot, String engineRev12) =>
    '$cacheRoot/$engineRev12/perch_shell';

/// The debug APK a shell for [engineRev12] is built to.
String shellApkPath(String cacheRoot, String engineRev12) =>
    '${shellBuildDir(cacheRoot, engineRev12)}'
    '/build/app/outputs/flutter-apk/app-debug.apk';

/// Finds and reads the Flutter SDK: [flutterRoot] if given, else
/// `FLUTTER_ROOT`, else `which flutter`. Returns null after writing a
/// message to `err` if there is none or it can't be read.
Future<FlutterSdkInfo?> resolveFlutterSdk(
  ShellHost host, {
  String? flutterRoot,
}) async {
  final root = flutterRoot ??
      await locateFlutterRoot(
        env: host.environment,
        runner: host.runner,
        operatingSystem: host.operatingSystem,
      );
  if (root == null) {
    host.err.writeln(
      'Could not find a Flutter SDK. Put flutter on your PATH or set '
      'FLUTTER_ROOT.',
    );
    return null;
  }
  try {
    final sdk = readFlutterSdk(root);
    sdk.engineRev12; // validates the revision length
    return sdk;
  } on SdkDetectionException catch (e) {
    host.err.writeln(
      'Could not read the Flutter SDK at $root: ${e.file} ${e.message}.',
    );
    return null;
  }
}

/// Returns the cached shell APK for [sdk], building it first if needed.
///
/// A build dir without an APK (an interrupted build) is deleted and rebuilt.
/// Returns null after writing a message to `err` on any failure.
Future<String?> ensureShellApk(
  ShellHost host,
  FlutterSdkInfo sdk, {
  String? javaHome,
}) async {
  final cacheRoot = host.resolveCacheRoot();
  if (cacheRoot == null) return null;
  final rev12 = sdk.engineRev12;
  final dir = shellBuildDir(cacheRoot, rev12);
  final apk = shellApkPath(cacheRoot, rev12);
  if (File(apk).existsSync()) return apk;

  final flutter = host.flutterExecutable(sdk.root);
  // perch usually runs inside `flutter run`, which holds the SDK's startup
  // lock; nested flutter commands would wait for it forever.
  final env = <String, String>{
    ...host.environment,
    'FLUTTER_ALREADY_LOCKED': 'true',
  };

  try {
    final stale = Directory(dir);
    if (stale.existsSync()) stale.deleteSync(recursive: true);
    Directory('$cacheRoot/$rev12').createSync(recursive: true);
  } on FileSystemException catch (e) {
    host.err.writeln('Could not prepare $dir: ${e.message}.');
    return null;
  }

  host.out.writeln(
    'Building the Perch shell for Flutter ${sdk.version} (engine $rev12). '
    'This takes a few minutes the first time...',
  );

  if (!await _flutter(
    host,
    flutter,
    <String>[
      'create',
      '--platforms=android',
      '--org',
      'dev.perch',
      '--project-name',
      'perch_shell',
      dir,
    ],
    environment: env,
  )) {
    return null;
  }

  final Map<String, String> template;
  try {
    template = host.shellTemplate;
  } on FormatException catch (e) {
    host.err.writeln(
      'The shell template bundled with perch is corrupt (${e.message}); '
      'reinstall perch.',
    );
    return null;
  }
  final problem = _prepareProject(dir, template, javaHome);
  if (problem != null) {
    host.err.writeln(problem);
    return null;
  }

  if (!await _flutter(
    host,
    flutter,
    <String>[
      'build',
      'apk',
      '--debug',
      '--build-name=${sdk.version}-perch-$rev12',
    ],
    workingDirectory: dir,
    environment: env,
  )) {
    return null;
  }

  if (!File(apk).existsSync()) {
    host.err.writeln('flutter build apk finished, but $apk was not written.');
    return null;
  }
  return apk;
}

Future<bool> _flutter(
  ShellHost host,
  String flutter,
  List<String> arguments, {
  String? workingDirectory,
  required Map<String, String> environment,
}) async {
  final command = 'flutter ${arguments.take(2).join(' ')}';
  final ProcessResult result;
  try {
    result = await host.buildRunner(
      flutter,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
  } on ProcessException catch (e) {
    host.err.writeln('Could not run $flutter: ${e.message}.');
    return false;
  }
  if (result.exitCode != 0) {
    host.err.writeln('`$command` failed with exit code ${result.exitCode}.');
    for (final stream in <Object?>[result.stdout, result.stderr]) {
      final text = '$stream'.trim();
      if (text.isNotEmpty) host.err.writeln(text);
    }
    return false;
  }
  return true;
}

/// Turns the freshly created project in [dir] into the Perch shell.
///
/// Returns an error message, or null on success.
String? _prepareProject(
  String dir,
  Map<String, String> template,
  String? javaHome,
) {
  try {
    // `flutter create --org dev.perch --project-name perch_shell` puts its
    // MainActivity in the dev.perch.perch_shell package; the template ships
    // the real one under dev/perch/shell.
    for (final lang in <String>['kotlin', 'java']) {
      final generated =
          Directory('$dir/android/app/src/main/$lang/dev/perch/perch_shell');
      if (generated.existsSync()) generated.deleteSync(recursive: true);
    }

    template.forEach((path, content) {
      File('$dir/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    });

    final gradle = <File>[
      File('$dir/android/app/build.gradle.kts'),
      File('$dir/android/app/build.gradle'),
    ].where((f) => f.existsSync()).toList();
    if (gradle.isEmpty) {
      return 'flutter create did not generate android/app/build.gradle(.kts) '
          'in $dir.';
    }
    final gradleFile = gradle.first;
    gradleFile.writeAsStringSync(
      patchMinSdk(
        patchNamespace(patchApplicationId(gradleFile.readAsStringSync())),
      ),
    );

    final manifest = File('$dir/android/app/src/main/AndroidManifest.xml');
    if (!manifest.existsSync()) {
      return 'flutter create did not generate ${manifest.path}.';
    }
    manifest.writeAsStringSync(patchManifestLabel(manifest.readAsStringSync()));

    if (javaHome != null) {
      final properties = File('$dir/android/gradle.properties');
      final text = properties.existsSync() ? properties.readAsStringSync() : '';
      properties.writeAsStringSync(setGradleJavaHome(text, javaHome));
    }
  } on PatchException catch (e) {
    return 'Could not patch the generated shell project (${e.patch}): '
        '${e.message}.';
  } on FileSystemException catch (e) {
    return 'Could not prepare the shell project in $dir: ${e.message} '
        '(${e.path}).';
  }
  return null;
}

/// Builds the parser for `perch shell ...`.
ArgParser buildShellParser() {
  return ArgParser()
    ..addCommand(
      'build',
      ArgParser()
        ..addOption(
          'flutter-root',
          help: 'Flutter SDK to build for (default: FLUTTER_ROOT, then PATH).',
        )
        ..addOption(
          'java-home',
          help: 'JDK for Gradle (sets org.gradle.java.home).',
        ),
    );
}

/// Usage text for `perch shell`.
String shellUsage(ArgParser parser) => '''
Usage: perch shell build [--flutter-root <dir>] [--java-home <dir>]

Builds (or reuses) the Perch shell APK for a Flutter SDK and prints its path.

Options for build:
${parser.commands['build']!.usage}''';

/// Runs `perch shell` with already-parsed [results].
///
/// Throws [UsageException] for bad usage before doing anything.
Future<int> runShell(
  ArgResults results, {
  required ArgParser parser,
  required ShellHost host,
}) async {
  final usage = shellUsage(parser);
  final command = results.command;
  if (command == null) {
    throw UsageException(
      results.rest.isEmpty
          ? 'Missing shell subcommand.'
          : 'Unknown shell subcommand "${results.rest.first}".',
      usage,
    );
  }
  if (command.rest.isNotEmpty) {
    throw UsageException(
      'shell build takes no arguments, got "${command.rest.join(' ')}".',
      usage,
    );
  }

  final sdk = await resolveFlutterSdk(
    host,
    flutterRoot: command['flutter-root'] as String?,
  );
  if (sdk == null) return exitProblem;

  final apk = await ensureShellApk(
    host,
    sdk,
    javaHome: command['java-home'] as String?,
  );
  if (apk == null) return exitProblem;
  host.out.writeln(apk);
  return exitOk;
}
