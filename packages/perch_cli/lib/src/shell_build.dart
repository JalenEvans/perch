import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'cache_lock.dart';
import 'common.dart';
import 'jdk.dart';
import 'manifest.dart';
import 'host_env.dart';
import 'patch.dart';
import 'paths.dart';
import 'plugins.dart';
import 'project_build.dart';
import 'project_inputs.dart';
import 'process_launch.dart';
import 'pubspec_paths.dart';
import 'sdk.dart';
import 'shell_choice.dart';
import 'shell_options.dart';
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

/// Starts a build tool (`flutter build apk`) whose output is streamed live,
/// for `perch prepare`. Injected into `run` so tests can fake it.
typedef BuildStarter = Future<Process> Function(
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
  ShellHost({
    this.buildStarter,
    this.terminate,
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
    required this.projectDir,
    required Map<String, String> Function() loadLoaderTemplate,
    this.adb = 'adb',
    this.readFile,
    this.fileExists,
    this.listDir,
    this.linkCreator,
    this.lockWriter,
    this.cancelGracePeriod = const Duration(seconds: 10),
    this.outputDrainTimeout = const Duration(seconds: 2),
  })  : _loadShellTemplate = loadShellTemplate,
        _loadLoaderTemplate = loadLoaderTemplate {
    final stop = terminate;
    if (stop != null) unawaited(stop.then((_) => _terminated = true));
  }

  /// Starts the streamed `flutter build apk` of `perch prepare`.
  final BuildStarter? buildStarter;

  /// Completes when perch is asked to stop (SIGINT/SIGTERM).
  final Future<void>? terminate;

  /// Whether `flutter build apk` streams its output live through
  /// [buildStarter] (and can be cancelled via [terminate]), as for
  /// `perch prepare`; otherwise it runs through [buildRunner].
  bool streamBuilds = false;

  /// Set when a build was cancelled by [terminate] (the command exits 130).
  bool cancelled = false;

  /// The adb every adb call runs (`resolveAdbExecutable`, resolved once).
  final String adb;

  /// Reads a file (null when missing); null means the real file system.
  /// Used to look for a JDK 17.
  final FileReader? readFile;

  /// Whether a path exists; null means the real file system. Used to look
  /// for a JDK 17.
  final bool Function(String path)? fileExists;

  /// The entry names of a directory; null means the real file system. Used
  /// to look for a JDK 17.
  final List<String> Function(String directory)? listDir;

  /// Creates a symbolic link in a project copy; null means
  /// `Link(path).createSync(target)`.
  final void Function(String path, String target)? linkCreator;

  /// Rewrites the cache lock for a heartbeat; null means a flushed write.
  final void Function(String path, String content)? lockWriter;

  /// How long a streamed build gets to stop after SIGINT before SIGKILL.
  final Duration cancelGracePeriod;

  /// How long a cancelled streamed build's output is still forwarded after
  /// it was stopped, before perch stops listening (the pipes may be held
  /// open by its children).
  final Duration outputDrainTimeout;

  bool _terminated = false;

  /// Whether [terminate] has completed.
  bool get terminated => _terminated;

  /// A cancellation point between build steps: when [terminate] has
  /// completed, marks the build [cancelled] (saying so once) and returns
  /// true, so the caller stops before running anything else.
  bool stopIfTerminated() {
    if (!_terminated) return false;
    if (!cancelled) {
      cancelled = true;
      err.writeln('Cancelled.');
    }
    return true;
  }

  /// The Flutter project perch works for (plugins, manifest, sources);
  /// `shell build --project` overrides it.
  final String projectDir;

  final Map<String, String> Function() _loadLoaderTemplate;

  /// The Perch loader's Java files (file name -> source) injected into a
  /// project shell build.
  ///
  /// Throws [FormatException] if the embedded loader is corrupt.
  Map<String, String> get loaderTemplate => _loadLoaderTemplate();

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
    final home = envValue(
      environment,
      _windows ? 'USERPROFILE' : 'HOME',
      operatingSystem: operatingSystem,
    );
    if (home == null) {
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
String shellBuildName(FlutterSdkInfo sdk, String buildKey) =>
    '${sdk.version}-perch-${sdk.engineRev12}-t$buildKey';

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

/// The generic shell as built for one project: the template plus the
/// project's native plugins and mirrored manifest entries.
class GenericShellPlan {
  /// Creates a plan.
  const GenericShellPlan({
    required this.template,
    required this.key,
    required this.plugins,
    required this.projectDir,
    this.projectManifest,
    this.projectLock,
    this.skippedManifestEntries = const <String>[],
  });

  /// The project's manifest entries left out of the shell's manifest
  /// (`projectOnlyManifestEntries`), warned about when a build runs.
  final List<String> skippedManifestEntries;

  /// The shell template.
  final ShellTemplate template;

  /// The 8-hex-digit `shellBuildKey` (template, recipe, plugins, manifest
  /// additions): names the cache dir and ends the versionName.
  final String key;

  /// The project's native plugins, pinned; empty without any.
  final List<PinnedPlugin> plugins;

  /// The project the plan is for.
  final String projectDir;

  /// The project's main manifest, merged into the shell's; null for none.
  final String? projectManifest;

  /// The project's `pubspec.lock`, paths made absolute; set with [plugins].
  final String? projectLock;
}

/// Works out the generic shell for the project at [projectDir] (the
/// template and the project's plugins and manifest). Reads only; nothing is
/// built.
///
/// Returns null after a message naming the bad file on any problem.
GenericShellPlan? planGenericShell(
  ShellHost host,
  FlutterSdkInfo sdk, {
  required String projectDir,
}) {
  final template = loadShellTemplate(host);
  if (template == null) return null;
  final plugins = readProjectPlugins(projectDir, host.err);
  if (plugins == null) return null;
  final manifest = readOptionalText('$projectDir/$kMainManifest', host.err);
  if (!manifest.ok) return null;
  final additions = projectManifestAdditions(
    manifest.text,
    stockShellManifest(sdk),
    projectDir,
    host.err,
  );
  if (additions == null) return null;
  // Entries only the project's own app can resolve are left out of the
  // shell's manifest; a build says which.
  final manifestText = manifest.text;
  final skipped = manifestText == null
      ? const <String>[]
      : projectOnlyManifestEntries(manifestText);

  String? lock;
  final projectLock = plugins.lock;
  if (plugins.pinned.isNotEmpty && projectLock != null) {
    try {
      lock = absolutizeLockPaths(projectLock, projectDir: projectDir);
    } on FormatException catch (e) {
      host.err
          .writeln('Could not read $projectDir/pubspec.lock: ${e.message}.');
      return null;
    }
  }

  return GenericShellPlan(
    template: template,
    key: shellBuildKey(
      template.files,
      pluginFingerprint: pluginFingerprint(plugins.pinned),
      manifestAdditions: additions,
    ),
    plugins: plugins.pinned,
    projectDir: projectDir,
    projectManifest: manifest.text,
    projectLock: lock,
    skippedManifestEntries: skipped,
  );
}

/// Whether [child] is strictly inside [parent], lexically (see
/// [relativePathInside]: `\` and `/` alike, drive-letter case ignored,
/// `.`/`..` resolved), relative paths made absolute against the cwd first.
/// [parent] itself, siblings that merely share a name prefix (`cache2` vs
/// `cache`) and paths that `..` out of it are not inside.
///
/// Guards deletes in the shell cache. Exported for tests only; not part of
/// the supported API.
bool isStrictlyInside(String child, String parent) {
  // Absolute paths (POSIX or Windows-style, whatever the host) are compared
  // lexically; relative ones are made absolute against the cwd first.
  String absolute(String path) =>
      isAbsolutePath(path) ? path : Directory(path).absolute.path;
  return relativePathInside(absolute(child), absolute(parent)) != null;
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
      'look like a Flutter version such as 3.50.0, 3.38.0-0.2.pre, '
      '3.39.0-1.0.pre-123 or 3.38.1+hotfix.2.pre-5.',
    );
    return null;
  }
  return sdk;
}

final RegExp _flutterVersion = RegExp('^$flutterVersionPattern\$');

/// Whether [version] can go into a shell's versionName: it must look like
/// `1.2.3` or `1.2.3-pre.1`, and parse back out of the full build name, so a
/// shell built for it is recognized as matching.
bool isUsableFlutterVersion(String version) {
  if (!_flutterVersion.hasMatch(version)) return false;
  final roundTrip = parseShellBuildId('$version-perch-000000000000-t00000000');
  return roundTrip?.flutterVersion == version;
}

/// Returns the cached shell APK for [sdk] and [plan], building it first if
/// needed.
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
  FlutterSdkInfo sdk,
  GenericShellPlan plan, {
  String? javaHome,
  bool alreadyLocked = false,
}) async {
  final cacheRoot = host.resolveCacheRoot();
  if (cacheRoot == null) return null;
  final rev12 = sdk.engineRev12;
  final dir = shellBuildDir(cacheRoot, rev12, plan.key);
  final apk = shellApkPath(cacheRoot, rev12, plan.key);
  final stamp = File('$dir/$_completeStamp');
  bool cached() => File(apk).existsSync() && stamp.existsSync();
  if (cached()) return _touched(stamp, apk);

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
    cancelled: host.stopIfTerminated,
    writer: host.lockWriter,
  );
  if (lock == null) return null;
  try {
    // The build we may have waited for could have produced this very shell.
    if (cached()) return _touched(stamp, apk);
    if (host.stopIfTerminated()) return null;
    final built = await _buildShell(
      host,
      sdk,
      plan,
      dir: dir,
      apk: apk,
      stamp: stamp,
      javaHome: await _resolveJavaHome(
        host,
        javaHome,
        needsJdk17: _sdkTemplateNeedsJdk17(sdk),
        what: "Flutter ${sdk.version}'s Android template",
      ),
      alreadyLocked: alreadyLocked,
      lock: lock,
    );
    if (built != null) _pruneOldBuilds(cacheRoot, rev12, keep: dir);
    return built;
  } finally {
    lock.release();
  }
}

/// Marks a cache hit as just used (the stamp's mtime orders the keep-3
/// prune) and returns [apk]. A failed touch is ignored: it only makes the
/// build look older to a later prune.
String touchedCacheHit(File stamp, String apk) => _touched(stamp, apk);

String _touched(File stamp, String apk) {
  try {
    stamp.setLastModifiedSync(DateTime.now());
  } on FileSystemException {
    // Not ours to touch, or gone: keep going.
  }
  return apk;
}

/// How many builds of one engine revision the cache keeps, the current one
/// included.
const int _keepBuildsPerEngine = 3;

/// Whether the SDK's Android template needs JDK 17 (null: can't tell).
bool? _sdkTemplateNeedsJdk17(FlutterSdkInfo sdk) {
  String? gradleUtils;
  try {
    final file = File(
      '${sdk.root}/packages/flutter_tools/lib/src/android/gradle_utils.dart',
    );
    if (file.existsSync()) gradleUtils = file.readAsStringSync();
  } on FileSystemException {
    gradleUtils = null;
  }
  return templateNeedsJdk17(gradleUtils);
}

/// Picks the JDK for Gradle: [flag], else a non-empty `PERCH_JAVA_HOME`,
/// else a detected JDK 17 when [needsJdk17] (what [what] uses needs it) or
/// when that can't be told (null). Returns null to leave Gradle's default,
/// warning when a JDK 17 was (maybe) needed but none was found.
Future<String?> resolveJavaHome(
  ShellHost host,
  String? flag, {
  required bool? needsJdk17,
  required String what,
}) =>
    _resolveJavaHome(host, flag, needsJdk17: needsJdk17, what: what);

Future<String?> _resolveJavaHome(
  ShellHost host,
  String? flag, {
  required bool? needsJdk17,
  required String what,
}) async {
  if (flag != null) return flag;
  final fromEnv = envValue(
    host.environment,
    'PERCH_JAVA_HOME',
    operatingSystem: host.operatingSystem,
  );
  if (fromEnv != null) return fromEnv;

  final needs = needsJdk17;
  if (needs == false) return null;

  final found = await findJdk17(
    env: host.environment,
    runner: host.runner,
    operatingSystem: host.operatingSystem,
    read: host.readFile,
    listDir: host.listDir,
    fileExists: host.fileExists,
  );
  if (found != null) return found;

  host.err
    ..writeln(
      needs == true
          ? '$what uses a Gradle that needs JDK 17, but no JDK 17 was found.'
          : 'Could not tell whether $what needs JDK 17, and no JDK 17 was '
              'found.',
    )
    ..writeln(
      'Building with Gradle\'s default JDK, which may fail. Set '
      'PERCH_JAVA_HOME (or pass --java-home) to a JDK 17 home to fix that.',
    );
  return null;
}

/// Keeps at most [_keepBuildsPerEngine] builds of [rev12] under [cacheRoot]:
/// the just-built [keep] and the most recently used other
/// `<rev12>-<8 hex>` dirs, by the mtime of their `perch_shell/.perch-complete`
/// stamp (touched on every cache hit). Unstamped dirs (interrupted builds)
/// never count and are deleted. Other revisions, other names, plain files
/// and symlinks are left alone. Best effort and silent: a dir that can't be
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

  final stamped = <MapEntry<Directory, DateTime>>[];
  final doomed = <Directory>[];
  for (final entry in entries) {
    // Real directories only: never follow or delete through a symlink.
    if (entry is! Directory) continue;
    final name = entry.path.split(RegExp(r'[/\\]')).last;
    if (!sibling.hasMatch(name)) continue;
    if (samePath(entry.path, keepDir) ||
        !isStrictlyInside(entry.path, cacheRoot)) {
      continue;
    }
    final stamp = File('${entry.path}/perch_shell/$_completeStamp');
    DateTime? used;
    try {
      if (stamp.existsSync()) used = stamp.lastModifiedSync();
    } on FileSystemException {
      used = null;
    }
    if (used == null) {
      doomed.add(entry);
    } else {
      stamped.add(MapEntry(entry, used));
    }
  }

  // Newest use first; the current build takes one of the kept places.
  stamped.sort((a, b) => b.value.compareTo(a.value));
  doomed.addAll(stamped.skip(_keepBuildsPerEngine - 1).map((e) => e.key));

  for (final dir in doomed) {
    try {
      dir.deleteSync(recursive: true);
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
  GenericShellPlan plan, {
  required String dir,
  required String apk,
  required File stamp,
  required String? javaHome,
  required bool alreadyLocked,
  required CacheLock lock,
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
  for (final entry in plan.skippedManifestEntries) {
    host.err.writeln(
      'Skipping $entry: references a project resource/placeholder',
    );
  }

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
  if (host.stopIfTerminated()) return null;

  final problem = _prepareProject(dir, plan, javaHome);
  if (problem != null) {
    host.err.writeln(problem);
    return null;
  }

  // The plugins' native code comes in through the shell's own pubspec, so
  // it must be resolved before Gradle runs.
  if (plan.plugins.isNotEmpty &&
      !await _flutter(
        host,
        flutter,
        <String>['pub', 'get'],
        workingDirectory: dir,
        environment: env,
      )) {
    return null;
  }
  if (host.stopIfTerminated()) return null;

  final buildName = shellBuildName(sdk, plan.key);
  if (!await runBuildApk(
    host,
    sdk.root,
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
  // Last check right before the stamp: if another perch took the cache lock
  // over (e.g. it judged ours stale), it may be building into this same dir,
  // so this build can't be trusted as complete. The heartbeat notices too,
  // but only once per interval.
  if (!lock.isOwned) {
    host.err
      ..writeln(
        'Lost the shell cache lock while building (another perch took it '
        'over or removed it); this build is not marked complete.',
      )
      ..writeln('Run the command again once the other build has finished.');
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

/// Runs `flutter build apk <arguments...>` (the [arguments] include `build
/// apk`) for the SDK at [sdkRoot]: streamed live when the host
/// [ShellHost.streamBuilds], else captured through the build runner.
/// Returns false after a message on failure (or cancellation).
Future<bool> runBuildApk(
  ShellHost host,
  String sdkRoot,
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
}) {
  final starter = host.buildStarter;
  if (host.streamBuilds && starter != null) {
    return _streamFlutter(
      host,
      starter,
      sdkRoot,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
  }
  return _flutter(
    host,
    host.flutterExecutable(sdkRoot),
    arguments,
    workingDirectory: workingDirectory,
    environment: environment,
  );
}

/// Starts [sdkRoot]'s own `flutter` (`bin/flutter`, `bin\flutter.bat` on
/// Windows, as the captured build uses) with [arguments] through [starter],
/// forwarding its stdout to `out` and its stderr to `err` line by line
/// while it runs.
///
/// When [ShellHost.terminate] completes first, the build is stopped: on
/// Windows its whole process tree at once ([killProcessTree]); elsewhere
/// with SIGINT, then SIGKILL if it is still running after
/// [ShellHost.cancelGracePeriod]. The host is marked [ShellHost.cancelled]
/// and false is returned.
Future<bool> _streamFlutter(
  ShellHost host,
  BuildStarter starter,
  String sdkRoot,
  List<String> arguments, {
  required String workingDirectory,
  required Map<String, String> environment,
}) async {
  final flutter = host.flutterExecutable(sdkRoot);
  final command = 'flutter ${arguments.take(2).join(' ')}';

  final Process process;
  try {
    process = await starter(
      flutter,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
  } on ProcessException catch (e) {
    host.err.writeln('Could not run $flutter: ${e.message}.');
    return false;
  }

  final subscriptions = <StreamSubscription<String>>[];
  Future<void> forward(Stream<List<int>> stream, StringSink sink) {
    final subscription = stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .listen(sink.writeln);
    subscriptions.add(subscription);
    return subscription.asFuture<void>().catchError((Object _) {});
  }

  final forwarded = Future.wait<void>(<Future<void>>[
    forward(process.stdout, host.out),
    forward(process.stderr, host.err),
  ]);

  final stop = host.terminate;
  final code = await Future.any<int?>(<Future<int?>>[
    process.exitCode.then<int?>((c) => c),
    if (stop != null) stop.then<int?>((_) => null),
  ]);
  if (code == null) {
    host.cancelled = true;
    if (host.operatingSystem == 'windows') {
      // No SIGINT on Windows, and killing flutter.bat's cmd.exe alone would
      // leave Gradle running: take the whole tree down at once.
      await killProcessTree(
        process,
        operatingSystem: host.operatingSystem,
        runner: host.runner,
      );
      await process.exitCode;
    } else {
      // Like Ctrl-C in a terminal first, so Gradle can stop cleanly; then
      // SIGKILL if it hasn't exited within the grace period.
      process.kill(ProcessSignal.sigint);
      var exited = false;
      await Future.any<void>(<Future<void>>[
        process.exitCode.then((_) => exited = true),
        Future<void>.delayed(host.cancelGracePeriod),
      ]);
      if (!exited) {
        process.kill(ProcessSignal.sigkill);
        await process.exitCode;
      }
    }
    // A grandchild (a Gradle daemon, say) can keep the pipes open after the
    // kill: forward what arrives for a little while, then stop listening.
    await forwarded.timeout(
      host.outputDrainTimeout,
      onTimeout: () async {
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
        return <void>[];
      },
    );
    host.err.writeln('Cancelled: `$command` was stopped.');
    return false;
  }
  await forwarded;
  if (code != 0) {
    host.err.writeln('`$command` failed with exit code $code.');
    return false;
  }
  return true;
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
    // Stopped on purpose (Ctrl-C reaches the whole process group): report
    // the cancellation, not a failure.
    if (host.stopIfTerminated()) return false;
    host.err.writeln('Could not run $flutter: ${e.message}.');
    return false;
  }
  if (result.exitCode != 0) {
    if (host.stopIfTerminated()) return false;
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
  GenericShellPlan plan,
  String? javaHome,
) {
  final template = plan.template.files;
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
    var manifestText = patchManifestLabel(manifest.readAsStringSync());
    final projectManifest = plan.projectManifest;
    if (projectManifest != null) {
      try {
        manifestText = mergeProjectManifest(
          shellManifest: manifestText,
          projectManifest: projectManifest,
        );
      } on ManifestException catch (e) {
        return 'Could not merge ${plan.projectDir}/$kMainManifest into the '
            'shell manifest: ${e.message}.';
      }
    }
    // Last: `perch://connect` links open this (generic) shell, also when it
    // already runs. The project shell is the project's own app: untouched.
    try {
      manifestText = patchLauncherIntent(manifestText);
    } on PatchException catch (e) {
      return 'Could not add the perch://connect link to ${manifest.path}: '
          '${e.message}.';
    }
    // The shell follows the network (ConnectivityManager) before it talks to
    // perch serve, which needs ACCESS_NETWORK_STATE.
    try {
      manifestText = patchNetworkStatePermission(manifestText);
    } on PatchException catch (e) {
      return 'Could not add ACCESS_NETWORK_STATE to ${manifest.path}: '
          '${e.message}.';
    }
    manifest.writeAsStringSync(manifestText);

    // The project's native plugins, pinned to what it resolved.
    if (plan.plugins.isNotEmpty) {
      final pubspec = File('$dir/pubspec.yaml');
      try {
        pubspec.writeAsStringSync(
          generateShellPubspec(pubspec.readAsStringSync(), plan.plugins),
        );
      } on FormatException catch (e) {
        return 'Could not add the project\'s plugins to the shell pubspec: '
            '${e.message}.';
      }
      final lock = plan.projectLock;
      if (lock != null) File('$dir/pubspec.lock').writeAsStringSync(lock);
    }

    // Cap the Gradle heap (newer templates ask for 8G), then pin the JDK if
    // asked to.
    final properties = File('$dir/android/gradle.properties');
    final original =
        properties.existsSync() ? properties.readAsStringSync() : '';
    var text = capGradleJvmArgs(original);
    if (javaHome != null) text = setGradleJavaHome(text, javaHome);
    if (text != original) properties.writeAsStringSync(text);

    // AGP 9 with built-in Kotlin off (Flutter 3.44+ templates): give every
    // Android library the Kotlin plugin, or plugins such as jni that apply it
    // only for AGP < 9 fail on `kotlin { }`.
    if (builtInKotlinDisabled(text)) {
      final kts = File('$dir/android/build.gradle.kts');
      final groovy = File('$dir/android/build.gradle');
      final root =
          kts.existsSync() ? kts : (groovy.existsSync() ? groovy : null);
      if (root != null) {
        final before = root.readAsStringSync();
        final after = patchApplyKotlinToLibraries(before,
            kotlinDsl: identical(root, kts));
        if (after != before) root.writeAsStringSync(after);
      }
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
ArgParser buildShellParser() =>
    ArgParser()..addCommand('build', buildShellBuildParser());

/// The options of `perch shell build` (and `perch prepare`).
ArgParser buildShellBuildParser() {
  final build = ArgParser()
    ..addOption(
      'flutter-root',
      help: 'Flutter SDK to build for (default: FLUTTER_ROOT, then PATH).',
    )
    ..addOption(
      'java-home',
      help: 'JDK for Gradle (sets org.gradle.java.home).',
    )
    ..addOption(
      'project',
      help: 'The Flutter project to build the shell for (default: the '
          'current directory).',
    );
  addShellOptions(build);
  return build;
}

/// Usage text for `perch prepare`.
String prepareUsage(ArgParser parser) => '''
Usage: perch prepare [--flutter-root <dir>] [--java-home <dir>]
                     [--project <dir>] [--shell generic|project|auto]
                     [--flavor <name>]

Like `perch shell build`, with the Gradle build's output shown live: builds
(or reuses) the shell APK for the project ahead of `flutter run`, and prints
its path last. Ctrl-C stops the build (exit 130).

Options:
${parser.usage}''';

/// Runs `perch prepare` with already-parsed [results].
///
/// Throws [UsageException] for bad usage before doing anything.
Future<int> runPrepare(
  ArgResults results, {
  required ArgParser parser,
  required ShellHost host,
}) async {
  final usage = prepareUsage(parser);
  if (results.rest.isNotEmpty) {
    throw UsageException(
      'prepare takes no arguments, got "${results.rest.join(' ')}".',
      usage,
    );
  }
  host.streamBuilds = true;
  return _buildForProject(results, usage: usage, host: host);
}

/// Usage text for `perch shell`.
String shellUsage(ArgParser parser) => '''
Usage: perch shell build [--flutter-root <dir>] [--java-home <dir>]
                         [--project <dir>] [--shell generic|project|auto]
                         [--flavor <name>]

Builds (or reuses) the shell APK for a Flutter SDK and project and prints its
path: the generic Perch shell (with the project's plugins), or the project's
own debug app with the Perch loader.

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
  // A cancellable build (one that is told when to stop) is streamed, so it
  // can be stopped mid-build like `prepare`'s.
  host.streamBuilds = host.terminate != null;
  return _buildForProject(command, usage: usage, host: host);
}

/// The shared body of `shell build` and `prepare`: picks the shell for the
/// project and builds (or reuses) it, printing the APK path last.
Future<int> _buildForProject(
  ArgResults command, {
  required String usage,
  required ShellHost host,
}) async {
  final flavor = flavorOption(command, usage);
  final preference = shellOption(command);
  final projectDir = trimTrailingSeparators(
    Directory((command['project'] as String?) ?? host.projectDir).absolute.path,
  );
  if (!Directory(projectDir).existsSync()) {
    host.err.writeln('The project directory $projectDir does not exist.');
    return exitProblem;
  }
  if (isPubWorkspaceMember(projectDir)) {
    reportPubWorkspace(projectDir, host.err);
    return exitProblem;
  }

  final sdk = await resolveFlutterSdk(
    host,
    flutterRoot: command['flutter-root'] as String?,
  );
  if (sdk == null) return exitProblem;
  final javaHome = command['java-home'] as String?;

  final choice = chooseShell(
    projectDir,
    preference: preference,
    pluginNames: nativePluginNames(projectDir),
  );
  final String? apk;
  if (choice.kind == ShellKind.project) {
    final plan = planProjectShell(
      host,
      sdk,
      projectDir: projectDir,
      flavor: flavor,
    );
    if (plan == null) return exitProblem;
    apk = await ensureProjectShellApk(host, sdk, plan, javaHome: javaHome);
  } else {
    final plan = planGenericShell(host, sdk, projectDir: projectDir);
    if (plan == null) return exitProblem;
    apk = await ensureShellApk(host, sdk, plan, javaHome: javaHome);
  }
  if (apk == null) return host.cancelled ? exitCancelled : exitProblem;
  host.out.writeln(apk);
  return exitOk;
}
