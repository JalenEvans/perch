import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'cache_lock.dart';
import 'common.dart';
import 'jdk.dart';
import 'patch.dart';
import 'sdk.dart';
import 'shell_version.dart';
import 'template_hash.dart';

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
    required this.hostPid,
    required this.clock,
    required this.lockPollInterval,
    required this.lockTimeout,
    required this.lockHeartbeatInterval,
    required this.lockStaleAfter,
  }) : _loadShellTemplate = loadShellTemplate;

  /// How often a held cache lock's `heartbeatAt` is refreshed.
  final Duration lockHeartbeatInterval;

  /// How old a lock's heartbeat (or an unparseable lock file) must be before
  /// it is taken over.
  final Duration lockStaleAfter;

  /// This perch's pid, recorded in the cache lock.
  final int hostPid;

  /// The time source for the cache lock's start time, staleness and wait.
  final DateTime Function() clock;

  /// How long to wait between attempts at a held cache lock.
  final Duration lockPollInterval;

  /// How long to wait for a held cache lock before giving up.
  final Duration lockTimeout;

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
String shellBuildDir(
  String cacheRoot,
  String engineRev12,
  String templateHash,
) =>
    '$cacheRoot/$engineRev12-$templateHash/perch_shell';

/// The debug APK a shell for [engineRev12] and [templateHash] is built to.
String shellApkPath(
  String cacheRoot,
  String engineRev12,
  String templateHash,
) =>
    '${shellBuildDir(cacheRoot, engineRev12, templateHash)}'
    '/build/app/outputs/flutter-apk/app-debug.apk';

/// The version name a shell is built with; parsed back by
/// `parseShellBuildId`.
String shellBuildName(FlutterSdkInfo sdk, String templateHash) =>
    '${sdk.version}-perch-${sdk.engineRev12}-t$templateHash';

/// Marks a build dir whose APK was fully built and verified. An APK without
/// it (e.g. a build killed while Gradle was writing it) isn't trusted.
const String _completeStamp = '.perch-complete';

/// A shell template and its build key.
class ShellTemplate {
  /// Creates a template from its [files], computing the build key.
  ShellTemplate(this.files) : hash = shellBuildKey(files);

  /// Relative path -> content.
  final Map<String, String> files;

  /// The 8-hex-digit `shellBuildKey` of [files] (template plus recipe
  /// version). It names the cache dir and ends the shell's versionName.
  final String hash;
}

/// The shell template, or null (with a message) if the embedded template is
/// corrupt.
ShellTemplate? loadShellTemplate(ShellHost host) {
  try {
    return ShellTemplate(host.shellTemplate);
  } on FormatException catch (e) {
    host.err.writeln(
      'The shell template bundled with perch is corrupt (${e.message}); '
      'reinstall perch.',
    );
    return null;
  }
}

/// Whether [child] is strictly inside [parent] once both are made absolute
/// and `.`/`..` segments are resolved. [parent] itself, siblings that merely
/// share a name prefix (`cache2` vs `cache`) and paths that `..` out of it
/// are not inside.
///
/// Guards deletes in the shell cache. Exported for tests only; not part of
/// the supported API.
bool isStrictlyInside(String child, String parent) {
  String normalized(String path) =>
      Uri.directory(Directory(path).absolute.path).normalizePath().path;
  final c = normalized(child);
  final p = normalized(parent);
  return c != p && c.startsWith(p);
}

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
  final FlutterSdkInfo sdk;
  try {
    sdk = readFlutterSdk(root);
    sdk.engineRev12; // validates the revision
  } on SdkDetectionException catch (e) {
    host.err.writeln(
      'Could not read the Flutter SDK at $root: ${e.file} ${e.message}.',
    );
    return null;
  }
  if (!isUsableFlutterVersion(sdk.version)) {
    host.err.writeln(
      'The Flutter SDK at $root reports version "${sdk.version}", which perch '
      'cannot use: it becomes part of the shell\'s version name, so it must '
      'look like 3.50.0 or 3.32.0-0.1.pre (letters, digits and dots after '
      'one dash).',
    );
    return null;
  }
  return sdk;
}

final RegExp _flutterVersion = RegExp(r'^\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?$');

/// Whether [version] can go into a shell's versionName: it must look like
/// `1.2.3` or `1.2.3-pre.1`, and parse back out of the full build name, so a
/// shell built for it is recognized as matching.
bool isUsableFlutterVersion(String version) {
  if (!_flutterVersion.hasMatch(version)) return false;
  final roundTrip = parseShellBuildId('$version-perch-000000000000-t00000000');
  return roundTrip?.flutterVersion == version;
}

/// Returns the cached shell APK for [sdk], building it first if needed.
///
/// The cache is keyed by engine revision and build key. Only a build dir
/// with both the APK and the completion stamp is a cache hit; anything else
/// there (an interrupted build) is deleted and rebuilt.
///
/// A build holds the cache lock (`<cacheRoot>/.lock`), so concurrent perch
/// processes don't build into the same dir; a cache hit needs no lock. The
/// cache is checked again once the lock is ours, in case the build we
/// waited for produced exactly this shell. After a successful build, older
/// builds of the same engine revision are pruned.
///
/// The JDK is [javaHome] if given, else `PERCH_JAVA_HOME`, else a detected
/// JDK 17 when the SDK's Gradle needs it (or when that can't be told).
///
/// Set [alreadyLocked] when perch runs inside a flutter command (e.g.
/// `android install` under `flutter run`): that command holds the SDK's
/// startup lock, and nested flutter commands would wait for it forever.
///
/// Returns null after writing a message to `err` on any failure.
Future<String?> ensureShellApk(
  ShellHost host,
  FlutterSdkInfo sdk, {
  String? javaHome,
  bool alreadyLocked = false,
}) async {
  final cacheRoot = host.resolveCacheRoot();
  if (cacheRoot == null) return null;
  final template = loadShellTemplate(host);
  if (template == null) return null;
  final rev12 = sdk.engineRev12;
  final dir = shellBuildDir(cacheRoot, rev12, template.hash);
  final apk = shellApkPath(cacheRoot, rev12, template.hash);
  final stamp = File('$dir/$_completeStamp');
  bool cached() => File(apk).existsSync() && stamp.existsSync();
  if (cached()) return apk;

  // engineRev12 is validated hex, but never delete anything that isn't
  // inside the cache, whatever produced the path.
  if (!isStrictlyInside(dir, cacheRoot)) {
    host.err.writeln('Refusing to build in $dir: it is outside $cacheRoot.');
    return null;
  }

  final lock = await acquireCacheLock(
    cacheRoot: cacheRoot,
    pid: host.hostPid,
    clock: host.clock,
    pollInterval: host.lockPollInterval,
    timeout: host.lockTimeout,
    heartbeatInterval: host.lockHeartbeatInterval,
    staleAfter: host.lockStaleAfter,
    err: host.err,
  );
  if (lock == null) return null;
  try {
    // The build we may have waited for could have produced this very shell.
    if (cached()) return apk;
    final built = await _buildShell(
      host,
      sdk,
      template,
      dir: dir,
      apk: apk,
      stamp: stamp,
      javaHome: await _resolveJavaHome(host, sdk, javaHome),
      alreadyLocked: alreadyLocked,
    );
    if (built != null) _pruneOldBuilds(cacheRoot, rev12, keep: dir);
    return built;
  } finally {
    lock.release();
  }
}

/// Picks the JDK for Gradle: [flag], else a non-empty `PERCH_JAVA_HOME`,
/// else a detected JDK 17 when the SDK's template needs it or when that
/// can't be told. Returns null to leave Gradle's default, warning when a
/// JDK 17 was (maybe) needed but none was found.
Future<String?> _resolveJavaHome(
  ShellHost host,
  FlutterSdkInfo sdk,
  String? flag,
) async {
  if (flag != null) return flag;
  final fromEnv = host.environment['PERCH_JAVA_HOME'];
  if (fromEnv != null && fromEnv.isNotEmpty) return fromEnv;

  String? gradleUtils;
  try {
    final file = File(
      '${sdk.root}/packages/flutter_tools/lib/src/android/gradle_utils.dart',
    );
    if (file.existsSync()) gradleUtils = file.readAsStringSync();
  } on FileSystemException {
    gradleUtils = null;
  }
  final needs = templateNeedsJdk17(gradleUtils);
  if (needs == false) return null;

  final found = await findJdk17(
    env: host.environment,
    runner: host.runner,
    operatingSystem: host.operatingSystem,
  );
  if (found != null) return found;

  host.err
    ..writeln(
      needs == true
          ? 'Flutter ${sdk.version}\'s Android template uses a Gradle that '
              'needs JDK 17, but no JDK 17 was found.'
          : 'Could not tell whether Flutter ${sdk.version}\'s Android '
              'template needs JDK 17, and no JDK 17 was found.',
    )
    ..writeln(
      'Building with Gradle\'s default JDK, which may fail. Set '
      'PERCH_JAVA_HOME (or pass --java-home) to a JDK 17 home to fix that.',
    );
  return null;
}

/// Deletes the other `<rev12>-<8 hex>` build dirs of [rev12] under
/// [cacheRoot] (shells for the same engine from older templates or
/// recipes), keeping [keep]. Best effort and silent: a dir that can't be
/// deleted is skipped.
void _pruneOldBuilds(String cacheRoot, String rev12, {required String keep}) {
  final sibling = RegExp('^${RegExp.escape(rev12)}-[0-9a-f]{8}\$');
  final keepDir = Directory(keep).parent.path;
  List<FileSystemEntity> entries;
  try {
    entries = Directory(cacheRoot).listSync(followLinks: false);
  } on FileSystemException {
    return;
  }
  for (final entry in entries) {
    // Real directories only: never follow or delete through a symlink.
    if (entry is! Directory) continue;
    final name = entry.path.split(RegExp(r'[/\\]')).last;
    if (!sibling.hasMatch(name)) continue;
    if (entry.path == keepDir || !isStrictlyInside(entry.path, cacheRoot)) {
      continue;
    }
    try {
      entry.deleteSync(recursive: true);
    } on FileSystemException {
      // Skipped; it is retried after the next build.
    }
  }
}

/// Builds the shell into [dir] (deleting whatever is there first). Returns
/// the APK path, or null after writing a message to `err`.
Future<String?> _buildShell(
  ShellHost host,
  FlutterSdkInfo sdk,
  ShellTemplate template, {
  required String dir,
  required String apk,
  required File stamp,
  required String? javaHome,
  required bool alreadyLocked,
}) async {
  final rev12 = sdk.engineRev12;
  final flutter = host.flutterExecutable(sdk.root);
  final env = alreadyLocked
      ? <String, String>{...host.environment, 'FLUTTER_ALREADY_LOCKED': 'true'}
      : host.environment;

  try {
    final stale = Directory(dir);
    if (stale.existsSync()) stale.deleteSync(recursive: true);
    stale.parent.createSync(recursive: true);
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

  final problem = _prepareProject(dir, template.files, javaHome);
  if (problem != null) {
    host.err.writeln(problem);
    return null;
  }

  final buildName = shellBuildName(sdk, template.hash);
  if (!await _flutter(
    host,
    flutter,
    <String>['build', 'apk', '--debug', '--build-name=$buildName'],
    workingDirectory: dir,
    environment: env,
  )) {
    return null;
  }

  if (!File(apk).existsSync()) {
    host.err.writeln('flutter build apk finished, but $apk was not written.');
    return null;
  }
  // Only now is the build trustworthy as a cache entry.
  try {
    stamp.writeAsStringSync('$buildName\n');
  } on FileSystemException catch (e) {
    host.err.writeln('Could not mark the shell build complete: ${e.message}.');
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

    // Cap the Gradle heap (newer templates ask for 8G), then pin the JDK if
    // asked to.
    final properties = File('$dir/android/gradle.properties');
    final original =
        properties.existsSync() ? properties.readAsStringSync() : '';
    var text = capGradleJvmArgs(original);
    if (javaHome != null) text = setGradleJavaHome(text, javaHome);
    if (text != original) properties.writeAsStringSync(text);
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
