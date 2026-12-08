import 'dart:convert';
import 'dart:io';

import 'cache_lock.dart';
import 'jdk.dart';
import 'manifest.dart';
import 'patch.dart';
import 'paths.dart';
import 'plugins.dart';
import 'project_inputs.dart';
import 'project_shell.dart';
import 'pubspec_paths.dart';
import 'sdk.dart';
import 'source_mask.dart';
import 'shell_build.dart';
import 'template_hash.dart';

/// Where the Perch loader's Java files go in a project copy (the debug
/// source set only, so release builds of the copy never carry it).
const String kLoaderSourceDir = 'android/app/src/debug/java/dev/perch/loader';

/// Where the loader's copy of the generic shell's Wi-Fi client goes
/// (`shell/wifi/<name>` in the loader template).
const String kLoaderWifiSourceDir =
    'android/app/src/debug/java/dev/perch/shell/wifi';

/// Where the loader's resources (the dev menu) go.
const String kLoaderResDir = 'android/app/src/debug/res';

const String _wifiPrefix = 'shell/wifi/';

// `perch_` names only, so a resource can never clash with the app's own.
final RegExp _loaderResource =
    RegExp(r'^res/((values|drawable|layout|anim)/perch_[a-z0-9_]+\.xml)$');

bool _isPlainName(String name) =>
    name.isNotEmpty &&
    !name.contains('/') &&
    !name.contains(r'\') &&
    !name.startsWith('.');

/// Where loader file [name] goes in a project copy, relative to it: a plain
/// name into [kLoaderSourceDir], `shell/wifi/<name>` into
/// [kLoaderWifiSourceDir], `res/<type>/perch_<name>.xml` into
/// [kLoaderResDir]; null for any other name.
String? loaderFilePath(String name) {
  if (_isPlainName(name)) return '$kLoaderSourceDir/$name';
  final resource = _loaderResource.firstMatch(name);
  if (resource != null) return '$kLoaderResDir/${resource[1]}';
  if (name.startsWith(_wifiPrefix)) {
    final rest = name.substring(_wifiPrefix.length);
    if (_isPlainName(rest)) return '$kLoaderWifiSourceDir/$rest';
  }
  return null;
}

/// The files of [loader] a project gets: all of them for an app that
/// compiles Kotlin ([kotlin]), else only the Java ones (the adb loader; Wi-Fi
/// needs the Kotlin client).
Map<String, String> injectedLoaderFiles(
  Map<String, String> loader, {
  required bool kotlin,
}) =>
    <String, String>{
      for (final entry in loader.entries)
        if (kotlin || entry.key.endsWith('.java')) entry.key: entry.value,
    };

final RegExp _kotlinPlugin = RegExp(
  r'org.jetbrains.kotlin|kotlin-android|\bkotlin\s*\(|\bkotlin\s*\{',
);

/// Whether the project's app module compiles Kotlin: any `.kt` file under
/// `android/app/src`, or an app build file whose code (comments aside)
/// applies the Kotlin plugin or has a `kotlin {` block.
bool projectUsesKotlin(String projectDir) {
  try {
    final src = Directory('$projectDir/android/app/src');
    if (src.existsSync() &&
        src
            .listSync(recursive: true, followLinks: false)
            .any((e) => e is File && e.path.endsWith('.kt'))) {
      return true;
    }
    for (final name in <String>['build.gradle', 'build.gradle.kts']) {
      final file = File('$projectDir/android/app/$name');
      if (!file.existsSync()) continue;
      final code = maskSource(file.readAsStringSync(), maskStrings: false);
      if (_kotlinPlugin.hasMatch(code)) return true;
    }
  } on FileSystemException {
    // Unreadable: treat as Java (the adb loader still works).
  }
  return false;
}

const String _debugManifest = 'android/app/src/debug/AndroidManifest.xml';
const String _completeStamp = '.perch-complete';
const String _fingerprintFile = 'fingerprint.json';

/// How many builds of one project the cache keeps, the current one included.
const int _keepBuildsPerProject = 3;

/// A project shell build for one project, SDK and flavor: where it lives in
/// the cache and what it is called.
class ProjectShellPlan {
  /// Creates a plan.
  const ProjectShellPlan({
    required this.projectDir,
    required this.flavor,
    required this.fingerprint,
    required this.cacheRoot,
    required this.projectCacheDir,
    required this.keyDir,
    required this.buildName,
    this.kotlin = false,
  });

  /// Whether the app compiles Kotlin, so it gets the Wi-Fi loader
  /// ([projectUsesKotlin]).
  final bool kotlin;

  /// The (absolute) project dir; never written to.
  final String projectDir;

  /// The product flavor, or null.
  final String? flavor;

  /// The native fingerprint; its fp8 names [keyDir] and ends [buildName].
  final NativeFingerprint fingerprint;

  /// The shell cache root.
  final String cacheRoot;

  /// `<cacheRoot>/project-<projectId>`: all builds of this project.
  final String projectCacheDir;

  /// `<projectCacheDir>/<rev12>-<fp8>`: this build.
  final String keyDir;

  /// `<ver>-perch-<rev12>-p<fp8>`, the APK's versionName.
  final String buildName;

  /// The copy of the project the APK is built in.
  String get copyDir => '$keyDir/app';

  /// The debug APK Gradle writes in [copyDir].
  String get apk {
    final f = flavor;
    final name = f == null ? 'app-debug.apk' : 'app-$f-debug.apk';
    return '$copyDir/build/app/outputs/flutter-apk/$name';
  }

  /// The completion stamp; an APK without it isn't trusted.
  String get stamp => '$copyDir/$_completeStamp';
}

/// The version name of a project shell build; parsed back by
/// `parseProjectBuildId`.
String projectBuildName(FlutterSdkInfo sdk, NativeFingerprint fingerprint) =>
    '${sdk.version}-perch-${sdk.engineRev12}-p${fingerprint.fp8}';

/// Works out the project shell build of the project at [projectDir] (an
/// absolute path) for [sdk] and [flavor]. Reads only.
///
/// Returns null after a message on any problem: no `android/` dir, no cache
/// root, unreadable plugins or sources.
ProjectShellPlan? planProjectShell(
  ShellHost host,
  FlutterSdkInfo sdk, {
  required String projectDir,
  String? flavor,
}) {
  if (!Directory('$projectDir/android').existsSync()) {
    host.err.writeln(
      'The project in $projectDir has no android/ directory, so there is no '
      'Android app to build a project shell from. Add one with '
      '`flutter create --platforms=android .`, or use the generic shell '
      '(--shell generic).',
    );
    return null;
  }
  // Deferred components swap Flutter's loader set-up for their own, which
  // the Perch loader can't coexist with: refuse before any work.
  final deferred = findDeferredComponents(projectDir);
  if (deferred != null) {
    host.err
      ..writeln(
        'The project uses a custom Flutter loader set-up (deferred components '
        'or FlutterInjector.setInstance): ${deferred.symbol} in '
        '$projectDir/${deferred.path}.',
      )
      ..writeln(
        'That is not supported with the project shell, whose Perch loader '
        "needs Flutter's default loader set-up.",
      )
      ..writeln(
        'Use the generic shell instead (--shell generic) if the app runs '
        'without that set-up, or a normal `flutter run`.',
      );
    return null;
  }

  // A malformed main manifest would only fail deep inside Gradle.
  final manifest = readOptionalText('$projectDir/$kMainManifest', host.err);
  if (!manifest.ok) return null;
  final manifestText = manifest.text;
  if (manifestText != null) {
    try {
      manifestAdditions(manifestText);
    } on ManifestException catch (e) {
      host.err.writeln(
        'Could not read $projectDir/$kMainManifest: ${e.message}.',
      );
      return null;
    }
  }
  final cacheRoot = host.resolveCacheRoot();
  if (cacheRoot == null) return null;
  final plugins = readProjectPlugins(projectDir, host.err);
  if (plugins == null) return null;

  // The loader files the build injects are part of the fingerprint.
  final kotlin = projectUsesKotlin(projectDir);
  final Map<String, String> loader;
  try {
    loader = host.loaderTemplate;
  } on FormatException catch (e) {
    host.err.writeln(
      'The Perch loader bundled with perch is corrupt (${e.message}); '
      'reinstall perch.',
    );
    return null;
  }
  final badName = _badLoaderName(loader);
  if (badName != null) {
    host.err.writeln(badName);
    return null;
  }
  final loaderHash =
      shellTemplateHash(injectedLoaderFiles(loader, kotlin: kotlin));

  final NativeFingerprint fingerprint;
  try {
    fingerprint = computeNativeFingerprint(
      projectDir: projectDir,
      nativePlugins: plugins.pinned,
      engineRev12: sdk.engineRev12,
      recipeVersion: kShellRecipeVersion,
      flavor: flavor,
      loaderHash: loaderHash,
    );
  } on FileSystemException catch (e) {
    host.err.writeln(
      'Could not read the project\'s Android sources: ${e.message} '
      '(${e.path}).',
    );
    return null;
  }

  final projectCacheDir = '$cacheRoot/project-${projectId(projectDir)}';
  return ProjectShellPlan(
    projectDir: projectDir,
    flavor: flavor,
    fingerprint: fingerprint,
    cacheRoot: cacheRoot,
    projectCacheDir: projectCacheDir,
    keyDir: '$projectCacheDir/${sdk.engineRev12}-${fingerprint.fp8}',
    buildName: projectBuildName(sdk, fingerprint),
    kotlin: kotlin,
  );
}

/// The message about the first file name of [loader] that has no place in a
/// project copy, or null.
String? _badLoaderName(Map<String, String> loader) {
  for (final name in loader.keys) {
    if (loaderFilePath(name) == null) {
      return 'The Perch loader bundled with perch has a bad file name '
          '"$name"; reinstall perch.';
    }
  }
  return null;
}

/// Returns the cached project shell APK of [plan], building it first if
/// needed: the project is copied into the cache (without build outputs,
/// caches and other platforms), the copy gets the Perch loader, and
/// `flutter build apk --debug` runs in it. The project itself is never
/// written to.
///
/// Like [ensureShellApk]: a cache hit needs the APK and the completion
/// stamp, and touches the stamp; a build holds the cache lock, re-checks the
/// cache, and on success prunes the project's builds to the 3 most recently
/// used. [javaHome] (else `PERCH_JAVA_HOME`, else a detected JDK 17 when the
/// project's Gradle wrapper needs one) pins Gradle's JDK; [alreadyLocked]
/// is for builds inside a flutter command.
///
/// Returns null after writing a message on any failure.
Future<String?> ensureProjectShellApk(
  ShellHost host,
  FlutterSdkInfo sdk,
  ProjectShellPlan plan, {
  String? javaHome,
  bool alreadyLocked = false,
}) async {
  final stamp = File(plan.stamp);
  bool cached() => File(plan.apk).existsSync() && stamp.existsSync();
  if (cached()) return touchedCacheHit(stamp, plan.apk);

  if (!isStrictlyInside(plan.keyDir, plan.cacheRoot)) {
    host.err.writeln(
      'Refusing to build in ${plan.keyDir}: it is outside ${plan.cacheRoot}.',
    );
    return null;
  }

  final Map<String, String> loader;
  try {
    loader = host.loaderTemplate;
  } on FormatException catch (e) {
    host.err.writeln(
      'The Perch loader bundled with perch is corrupt (${e.message}); '
      'reinstall perch.',
    );
    return null;
  }

  final lock = await acquireCacheLock(
    cacheRoot: plan.cacheRoot,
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
    if (cached()) return touchedCacheHit(stamp, plan.apk);
    if (host.stopIfTerminated()) return null;
    final built = await _buildProjectShell(
      host,
      sdk,
      plan,
      loader: loader,
      javaHome: javaHome,
      alreadyLocked: alreadyLocked,
      lock: lock,
    );
    if (built != null) _pruneProjectBuilds(plan);
    return built;
  } finally {
    lock.release();
  }
}

Future<String?> _buildProjectShell(
  ShellHost host,
  FlutterSdkInfo sdk,
  ProjectShellPlan plan, {
  required Map<String, String> loader,
  required String? javaHome,
  required bool alreadyLocked,
  required CacheLock lock,
}) async {
  final previous = _previousFingerprint(plan);
  if (previous != null) {
    final changed = changedSources(previous, plan.fingerprint);
    if (changed.isNotEmpty) {
      host.out
          .writeln('Rebuilding project shell: changed ${changed.join(', ')}');
    }
  }

  // Anything already here is an interrupted build: start from scratch.
  try {
    final copy = Directory(plan.copyDir);
    if (copy.existsSync()) copy.deleteSync(recursive: true);
    final fingerprint = File('${plan.keyDir}/$_fingerprintFile');
    if (fingerprint.existsSync()) fingerprint.deleteSync();
    copy.createSync(recursive: true);
  } on FileSystemException catch (e) {
    host.err.writeln('Could not prepare ${plan.copyDir}: ${e.message}.');
    return null;
  }

  host.out.writeln(
    'Building the project shell for ${plan.projectDir} (Flutter '
    '${sdk.version}, engine ${sdk.engineRev12}). This takes a few minutes '
    'the first time...',
  );

  try {
    _copyProject(
      plan.projectDir,
      plan.copyDir,
      plan.cacheRoot,
      createLink: host.linkCreator ??
          (String path, String target) => Link(path).createSync(target),
      err: host.err,
    );
  } on FileSystemException catch (e) {
    host.err.writeln(
      'Could not copy the project into ${plan.copyDir}: ${e.message} '
      '(${e.path}).',
    );
    return null;
  }

  final problem = _prepareCopy(plan, loader);
  if (problem != null) {
    host.err.writeln(problem);
    return null;
  }
  if (host.stopIfTerminated()) return null;

  final java = await resolveJavaHome(
    host,
    javaHome,
    needsJdk17: gradleWrapperNeedsJdk17(_wrapperProperties(plan.projectDir)),
    what: "The project's Gradle wrapper",
  );
  if (java != null) {
    final properties = File('${plan.copyDir}/android/gradle.properties');
    try {
      final text = properties.existsSync() ? properties.readAsStringSync() : '';
      properties.writeAsStringSync(setGradleJavaHome(text, java));
    } on FileSystemException catch (e) {
      host.err.writeln('Could not set the JDK in ${properties.path}: '
          '${e.message}.');
      return null;
    }
  }

  final environment = alreadyLocked
      ? <String, String>{...host.environment, 'FLUTTER_ALREADY_LOCKED': 'true'}
      : host.environment;
  final flavor = plan.flavor;
  if (!await runBuildApk(
    host,
    sdk.root,
    <String>[
      'build',
      'apk',
      '--debug',
      '--build-name=${plan.buildName}',
      if (flavor != null) ...<String>['--flavor', flavor],
    ],
    workingDirectory: plan.copyDir,
    environment: environment,
  )) {
    return null;
  }

  if (!File(plan.apk).existsSync()) {
    host.err.writeln(
      'flutter build apk finished, but ${plan.apk} was not written.',
    );
    return null;
  }
  if (!lock.isOwned) {
    host.err
      ..writeln(
        'Lost the shell cache lock while building (another perch took it '
        'over or removed it); this build is not marked complete.',
      )
      ..writeln('Run the command again once the other build has finished.');
    return null;
  }
  try {
    File('${plan.keyDir}/$_fingerprintFile').writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(plan.fingerprint.sources)}'
      '\n',
    );
    File(plan.stamp).writeAsStringSync('${plan.buildName}\n');
  } on FileSystemException catch (e) {
    host.err.writeln(
      'Could not mark the project shell build complete: ${e.message}.',
    );
    return null;
  }
  return plan.apk;
}

/// The project's `gradle-wrapper.properties`, or null.
String? _wrapperProperties(String projectDir) {
  final file =
      File('$projectDir/android/gradle/wrapper/gradle-wrapper.properties');
  try {
    return file.existsSync() ? file.readAsStringSync() : null;
  } on FileSystemException {
    return null;
  }
}

/// Copies [from] into [to], leaving out what [isExcludedFromProjectCopy]
/// excludes, and the shell cache should it live inside the project (found
/// by resolved paths, so symlinked names on either side don't hide it).
///
/// Symlinks are recreated, not followed: a relative target that stays inside
/// the project stays relative (it resolves the same way in the copy); one
/// that leads out of it is written absolute, resolved against the original
/// link's directory, so the copy still reaches the same place.
void _copyProject(
  String from,
  String to,
  String cacheRoot, {
  required void Function(String path, String target) createLink,
  required StringSink err,
}) {
  final cache = Directory(cacheRoot).absolute.path;
  final cacheInside = _relativeInside(cacheRoot, from);
  void walk(Directory dir, String relative) {
    for (final entity in dir.listSync(followLinks: false)) {
      final name = entity.path.split(RegExp(r'[/\\]')).last;
      final path = relative.isEmpty ? name : '$relative/$name';
      if (isExcludedFromProjectCopy(path)) continue;
      final target = '$to/$path';
      if (entity is Link) {
        try {
          createLink(target, _copiedLinkTarget(entity, from));
        } on FileSystemException catch (e) {
          // No links here (Windows without Developer Mode, a file system
          // without them): copy what the link points to instead.
          _copyLinkTarget(entity, target, from, path, err, e);
        }
      } else if (entity is Directory) {
        if (samePath(entity.absolute.path, cache) || path == cacheInside) {
          continue;
        }
        Directory(target).createSync();
        walk(entity, path);
      } else if (entity is File) {
        entity.copySync(target);
      }
    }
  }

  walk(Directory(from), '');
}

/// Puts a copy of what [link] points to at [target], for a link that could
/// not be created ([why]). A dangling link, or one that points at the
/// project ([project]) or at a directory containing it (copying that would
/// never end), is skipped. Says which, naming the link by its path in the
/// project ([relative]).
void _copyLinkTarget(
  Link link,
  String target,
  String project,
  String relative,
  StringSink err,
  FileSystemException why,
) {
  final reason = why.osError?.message ?? why.message;
  String resolved;
  try {
    resolved = link.resolveSymbolicLinksSync();
  } on FileSystemException {
    err.writeln(
      'Skipped the link $relative in the project copy: it points at nothing '
      '(and links could not be made: $reason).',
    );
    return;
  }
  final type = FileSystemEntity.typeSync(resolved);
  if (type == FileSystemEntityType.directory) {
    String? realProject;
    try {
      realProject = Directory(project).resolveSymbolicLinksSync();
    } on FileSystemException {
      realProject = null;
    }
    if (realProject != null &&
        (samePath(resolved, realProject) ||
            relativePathInside(realProject, resolved) != null)) {
      err.writeln(
        'Skipped the link $relative in the project copy: it points at the '
        'project itself or a directory containing it (and links could not '
        'be made: $reason).',
      );
      return;
    }
    _copyDirectory(Directory(resolved), target);
  } else {
    File(resolved).copySync(target);
  }
  err.writeln(
    'Copied what the link $relative points to into the project copy: links '
    'could not be made ($reason).',
  );
}

/// Copies [source] into [target], recursively. Links inside it are copied as
/// what they point to when that is a file, and skipped otherwise (so a
/// looping link can't make the copy endless).
void _copyDirectory(Directory source, String target) {
  Directory(target).createSync(recursive: true);
  for (final entity in source.listSync(followLinks: false)) {
    final name = entity.path.split(RegExp(r'[/\\]')).last;
    final to = '$target/$name';
    if (entity is Directory) {
      _copyDirectory(entity, to);
    } else if (entity is File) {
      entity.copySync(to);
    } else if (entity is Link) {
      try {
        final resolved = entity.resolveSymbolicLinksSync();
        if (FileSystemEntity.isFileSync(resolved)) {
          File(resolved).copySync(to);
        }
      } on FileSystemException {
        // Dangling: nothing to copy.
      }
    }
  }
}

/// [path] relative to [root] (`/`-separated) when it is strictly inside it,
/// after both went through [resolve] (default: resolving symbolic links on
/// disk), by the rules of `relativePathInside` (`\` and `/` alike, the case
/// of a drive letter ignored). Null when it isn't inside, or when [resolve]
/// throws a [FileSystemException] for either path.
String? relativeInsideResolved(
  String path,
  String root, {
  String Function(String path)? resolve,
}) {
  final real = resolve ?? (String p) => Directory(p).resolveSymbolicLinksSync();
  try {
    return relativePathInside(real(path), real(root));
  } on FileSystemException {
    return null;
  }
}

String? _relativeInside(String path, String root) =>
    relativeInsideResolved(path, root);

/// The target for the copy of [link] (inside the project at [project]).
String _copiedLinkTarget(Link link, String project) {
  final target = link.targetSync();
  if (isAbsolutePath(target)) return target;
  final resolved = normalizePath('${link.parent.path}/$target');
  return isStrictlyInside(resolved, project) ? target : resolved;
}

/// Turns the copy into the project shell: absolute pubspec paths, the
/// loader sources, the loader's provider and the Perch activities. Returns
/// an error message, or null.
String? _prepareCopy(ProjectShellPlan plan, Map<String, String> loader) {
  final copy = plan.copyDir;
  final project = plan.projectDir;
  try {
    // The copy lives elsewhere: relative path dependencies must still point
    // at the original project's neighbors.
    for (final name in <String>['pubspec.yaml', 'pubspec_overrides.yaml']) {
      final file = File('$copy/$name');
      if (!file.existsSync()) continue;
      final text = file.readAsStringSync();
      final String out;
      try {
        out = absolutizePubspecPaths(text, projectDir: project);
      } on FormatException catch (e) {
        return 'Could not read $project/$name: ${e.message}.';
      }
      if (out != text) file.writeAsStringSync(out);
    }
    final lock = File('$copy/pubspec.lock');
    if (lock.existsSync()) {
      final text = lock.readAsStringSync();
      final String out;
      try {
        out = absolutizeLockPaths(text, projectDir: project);
      } on FormatException catch (e) {
        return 'Could not read $project/pubspec.lock: ${e.message}.';
      }
      if (out != text) lock.writeAsStringSync(out);
    }

    final badName = _badLoaderName(loader);
    if (badName != null) return badName;
    final injected = injectedLoaderFiles(loader, kotlin: plan.kotlin);
    for (final entry in injected.entries) {
      File('$copy/${loaderFilePath(entry.key)!}')
        ..createSync(recursive: true)
        ..writeAsStringSync(entry.value);
    }

    final debugManifest = File('$copy/$_debugManifest');
    final original =
        debugManifest.existsSync() ? debugManifest.readAsStringSync() : null;
    try {
      debugManifest
        ..createSync(recursive: true)
        ..writeAsStringSync(
          // The Wi-Fi entries come with the Kotlin loader files only.
          injected.keys.any((k) => k.endsWith('.kt'))
              ? addWifiLoaderEntries(addLoaderProvider(original))
              : addLoaderProvider(original),
        );
    } on ManifestException catch (e) {
      return 'Could not add the Perch loader to $project/$_debugManifest: '
          '${e.message}.';
    }

    var activities = 0;
    for (final lang in <String>['kotlin', 'java']) {
      final root = Directory('$copy/android/app/src/main/$lang');
      if (!root.existsSync()) continue;
      for (final entity in root.listSync(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        final path = entity.path;
        if (!path.endsWith('.kt') && !path.endsWith('.java')) continue;
        final source = entity.readAsStringSync();
        final rewrite = rewriteActivitySuperclass(path, source);
        activities += rewrite.hits;
        if (rewrite.source != source) entity.writeAsStringSync(rewrite.source);
      }
    }
    if (activities == 0) {
      return 'No activity in $project/android/app/src/main extends '
          'FlutterActivity or FlutterFragmentActivity, so the Perch loader has '
          'nothing to hook into. The project shell needs the app to run '
          'Flutter in one of those, named directly (`: FlutterActivity()` / '
          '`extends FlutterActivity`); an import alias (`import ... as X`) or '
          'a typealias for it is not recognized. Name the class directly, or '
          'use --shell generic.';
    }
  } on FileSystemException catch (e) {
    return 'Could not prepare the project shell in $copy: ${e.message} '
        '(${e.path}).';
  }
  return null;
}

final RegExp _buildDirName = RegExp(r'^[0-9a-f]{12}-[0-9a-f]{8}$');

/// The completed builds of the project other than [plan]'s, with their
/// stamp mtimes.
List<MapEntry<Directory, DateTime>> _otherBuilds(
  ProjectShellPlan plan, {
  List<Directory>? unstamped,
}) {
  final out = <MapEntry<Directory, DateTime>>[];
  List<FileSystemEntity> entries;
  try {
    entries = Directory(plan.projectCacheDir).listSync(followLinks: false);
  } on FileSystemException {
    return out;
  }
  for (final entry in entries) {
    if (entry is! Directory) continue;
    final name = entry.path.split(RegExp(r'[/\\]')).last;
    if (!_buildDirName.hasMatch(name) || samePath(entry.path, plan.keyDir)) {
      continue;
    }
    if (!isStrictlyInside(entry.path, plan.projectCacheDir)) continue;
    DateTime? used;
    try {
      final stamp = File('${entry.path}/app/$_completeStamp');
      if (stamp.existsSync()) used = stamp.lastModifiedSync();
    } on FileSystemException {
      used = null;
    }
    if (used == null) {
      unstamped?.add(entry);
    } else {
      out.add(MapEntry(entry, used));
    }
  }
  // Most recently used first.
  out.sort((a, b) => b.value.compareTo(a.value));
  return out;
}

/// The fingerprint of the most recently used other build of the project,
/// or null if there is none (or it can't be read).
NativeFingerprint? _previousFingerprint(ProjectShellPlan plan) {
  for (final build in _otherBuilds(plan)) {
    final file = File('${build.key.path}/$_fingerprintFile');
    try {
      if (!file.existsSync()) continue;
      final json = jsonDecode(file.readAsStringSync());
      if (json is! Map) continue;
      return NativeFingerprint(<String, String>{
        for (final e in json.entries)
          if (e.key is String && e.value is String)
            e.key as String: e.value as String,
      });
    } on FormatException {
      continue;
    } on FileSystemException {
      continue;
    }
  }
  return null;
}

/// Keeps [plan]'s build and the 2 most recently used other completed builds
/// of the project (any engine revision); deletes the rest and any
/// unfinished ones. Other projects and the generic shells are untouched.
/// Best effort and silent.
void _pruneProjectBuilds(ProjectShellPlan plan) {
  final unstamped = <Directory>[];
  final stamped = _otherBuilds(plan, unstamped: unstamped);
  final doomed = <Directory>[
    ...unstamped,
    ...stamped.skip(_keepBuildsPerProject - 1).map((e) => e.key),
  ];
  for (final dir in doomed) {
    try {
      dir.deleteSync(recursive: true);
    } on FileSystemException {
      // Retried after the next build.
    }
  }
}
