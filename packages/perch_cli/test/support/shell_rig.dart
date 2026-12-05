import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// One real Flutter SDK whose version files and Android templates are
/// available as fixtures.
class TestSdk {
  const TestSdk(this.version, this.rev12, this.gradleName, this.kts);

  final String version;
  final String rev12;

  /// File name `flutter create` writes under `android/app/`.
  final String gradleName;
  final bool kts;

  String get buildName => '$version-perch-$rev12-t$buildKey8';

  /// The real `gradle.properties` the SDK's `flutter create` writes.
  String get propertiesFixture => 'templates/$version/gradle.properties.tmpl';

  /// What `gradle.properties` must look like once the build step has capped
  /// the JVM heap at 4G (a no-op for templates already at or below 4G).
  String get expectedProperties =>
      fixture(propertiesFixture).replaceFirst('-Xmx8G', '-Xmx4G');

  /// The root `android/build.gradle(.kts)` `flutter create` writes.
  String get rootGradleFixture =>
      'templates/$version/root.${kts ? 'build.gradle.kts' : 'build.gradle'}.tmpl';

  String get gradleFixture => kts
      ? 'templates/$version/build.gradle.kts.tmpl'
      : 'templates/$version/build.gradle.tmpl';
}

const TestSdk sdk3106 = TestSdk(
  '3.10.6',
  'cdbeda788a29',
  'build.gradle',
  false,
);
const TestSdk sdk3293 = TestSdk(
  '3.29.3',
  'cf56914b326e',
  'build.gradle.kts',
  true,
);
const TestSdk sdk3441 = TestSdk(
  '3.44.1',
  'c416acfeb812',
  'build.gradle.kts',
  true,
);
const TestSdk sdk3500 = TestSdk(
  '3.50.0',
  '371f77202a73',
  'build.gradle.kts',
  true,
);

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// `shellBuildKey(shellTemplate)`: the first 8 hex chars of FNV-1a 64 over
/// [shellTemplate] plus the synthetic `__recipe__` -> `4` entry (computed
/// offline with an independent implementation; see template_hash_test.dart
/// for the algorithm).
const String buildKey8 = '49e1d99b';

/// Files the (faked) shell template embeds, keyed by project-relative path.
const Map<String, String> shellTemplate = <String, String>{
  'lib/main.dart': '// perch shell main\nvoid main() {}\n',
  'pubspec.yaml': 'name: perch_shell\n# perch shell pubspec\n'
      'dependencies:\n  flutter:\n    sdk: flutter\n',
  'android/app/src/main/kotlin/dev/perch/shell/MainActivity.kt':
      'package dev.perch.shell\n\nclass MainActivity\n',
  'android/app/src/main/kotlin/dev/perch/shell/KernelSwap.kt':
      'package dev.perch.shell\n\nobject KernelSwap\n',
};

const String generatedMainActivity =
    'android/app/src/main/kotlin/dev/perch/perch_shell/MainActivity.kt';

class Call {
  Call(
    this.executable,
    this.arguments, {
    this.workingDirectory,
    this.environment,
  });

  final String executable;
  final List<String> arguments;
  final String? workingDirectory;
  final Map<String, String>? environment;

  @override
  String toString() => '$executable ${arguments.join(' ')}';
}

ProcessResult ok([String stdout = '']) => ProcessResult(0, 0, stdout, '');

ProcessResult failed([int code = 1, String stderr = 'boom']) =>
    ProcessResult(0, code, '', stderr);

/// Creates a fake SDK root under [parent] from the real version fixtures.
String makeSdkRoot(Directory parent, TestSdk sdk) {
  final root = Directory('${parent.path}/flutter-${sdk.version}')
    ..createSync(recursive: true);
  Directory('${root.path}/bin/cache').createSync(recursive: true);
  Directory('${root.path}/bin/internal').createSync(recursive: true);
  void copy(String fixturePath, String to) {
    final source = File('test/fixtures/$fixturePath');
    if (source.existsSync()) {
      File('${root.path}/$to').writeAsStringSync(source.readAsStringSync());
    }
  }

  copy('sdk/${sdk.version}/version', 'version');
  copy(
    'sdk/${sdk.version}/flutter.version.json',
    'bin/cache/flutter.version.json',
  );
  copy('sdk/${sdk.version}/engine.version', 'bin/internal/engine.version');
  // The real `templateDefaultGradleVersion` line(s), which decide whether the
  // template's Gradle needs JDK 17.
  Directory('${root.path}/packages/flutter_tools/lib/src/android')
      .createSync(recursive: true);
  copy(
    'gradle_utils/${sdk.version}.dart',
    'packages/flutter_tools/lib/src/android/gradle_utils.dart',
  );
  // The SDK's own app manifest template: the build reads it, before
  // `flutter create` runs, to tell whether a project's manifest adds anything
  // to the generic shell. 3.10.6 keeps it under `app_shared`.
  final templateDir = sdk.version == '3.10.6' ? 'app_shared' : 'app';
  Directory(
    '${root.path}/packages/flutter_tools/templates/$templateDir/android.tmpl/'
    'app/src/main',
  ).createSync(recursive: true);
  copy(
    'templates/${sdk.version}/AndroidManifest.xml.tmpl',
    'packages/flutter_tools/templates/$templateDir/android.tmpl/app/src/main/'
        'AndroidManifest.xml.tmpl',
  );
  return root.path;
}

/// A hand-written harness for `perch shell build` and `perch android install`.
///
/// `flutter create` and `flutter build apk` go through [buildRunner] (the
/// seam that carries a working directory and environment); `adb` and
/// `which` go through the plain runner.
/// Hermetic defaults for the `listDir` and `fileExists` seams of `run()`: no
/// directories and no files, so nothing of the machine the tests run on
/// (`/usr/lib/jvm`, a JDK under Program Files, Android Studio, an Android SDK
/// with its adb) can show up in a test. Every rig passes them.
List<String> noDirectories(String directory) => const <String>[];

/// A file system with no files, for the `fileExists` seam.
bool noFiles(String path) => false;

class ShellRig {
  ShellRig._(this.tmp, this.sdk, this.sdkRoot, this.handler);

  static Future<ShellRig> create({
    TestSdk sdk = sdk3500,
    ProcessResult? Function(Call call)? handler,
  }) async {
    final tmp = await Directory.systemTemp.createTemp('perch_shell_test_');
    addTearDown(() => tmp.delete(recursive: true));
    return ShellRig._(tmp, sdk, makeSdkRoot(tmp, sdk), handler);
  }

  final Directory tmp;
  final TestSdk sdk;
  final String sdkRoot;
  final ProcessResult? Function(Call call)? handler;

  // Knobs for the faked flutter tool.
  int createExit = 0;
  int buildExit = 0;
  bool createThrows = false;
  bool writeApk = true;
  bool omitGradle = false;
  String? gradleOverride;

  /// Replaces the generated `android/gradle.properties` / root build file.
  String? propertiesOverride;
  String? rootGradleOverride;

  /// Runner calls (adb, which).
  final List<Call> calls = <Call>[];

  /// Build-runner calls (flutter create / flutter build).
  final List<Call> builds = <Call>[];

  /// Files as they were when `flutter build` started (null = missing).
  final Map<String, String?> atBuild = <String, String?>{};

  /// Files as they were when `flutter pub get` ran (null = missing).
  final Map<String, String?> atPubGet = <String, String?>{};

  /// More paths (relative to the build's working directory) to snapshot when
  /// `flutter build` / `flutter pub get` start, e.g. for project builds.
  final List<String> extraSnapshotPaths = <String>[];

  /// Called when a project build (`flutter build` outside the generic shell's
  /// build dir) starts, with its working directory.
  void Function(String workingDirectory)? onProjectBuild;

  /// Exit code of the faked `flutter pub get`, and whether it throws.
  int pubGetExit = 0;
  bool pubGetThrows = false;
  bool? staleExistedAtCreate;
  bool? atBuildStamp;

  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  /// Tests may move the cache (e.g. inside a project).
  String? cacheRootOverride;

  String get cacheRoot => cacheRootOverride ?? '${tmp.path}/cache';
  String get home => '${tmp.path}/home';

  /// The shell build key (`shellBuildKey`) the generic shell is cached under.
  /// Defaults to the key of the plain template; plugin/manifest tests set it.
  String buildKey = buildKey8;

  String get buildDir => '$cacheRoot/${sdk.rev12}-$buildKey/perch_shell';
  String get apkPath => '$buildDir/build/app/outputs/flutter-apk/app-debug.apk';
  String get stampPath => '$buildDir/.perch-complete';
  String get gradlePath => 'android/app/${sdk.gradleName}';
  String get manifestPath => 'android/app/src/main/AndroidManifest.xml';
  String get propertiesPath => 'android/gradle.properties';
  String get rootGradlePath => 'android/${sdk.gradleName}';

  File file(String relative) => File('$buildDir/$relative');

  /// Replaces the fake SDK's gradle_utils.dart; null deletes it.
  void setGradleUtils(String? content) {
    final f = File(
      '$sdkRoot/packages/flutter_tools/lib/src/android/gradle_utils.dart',
    );
    if (content == null) {
      if (f.existsSync()) f.deleteSync();
    } else {
      f.createSync(recursive: true);
      f.writeAsStringSync(content);
    }
  }

  /// The runner and build runner, for helpers in other support libraries that
  /// call `run` with extra parameters.
  ProcessRunner get runnerFn => _runner;
  BuildRunner get buildRunnerFn => _build;

  String get lockPath => '$cacheRoot/.lock';

  /// The cache-root lock file as it was when `flutter create`/`build` ran.
  String? lockAtCreate;
  String? lockAtBuildStart;
  String? lockAtBuildEnd;

  /// Runs inside the faked `flutter build`, to simulate a long build (advance
  /// an injected clock, await real time, ...). Awaited before the build ends.
  Future<void> Function()? whileBuilding;

  String? _readLock() {
    final f = File(lockPath);
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  String? read(String relative) {
    final f = file(relative);
    return f.existsSync() ? f.readAsStringSync() : null;
  }

  /// Pre-creates a finished build: the APK, plus the completion stamp unless
  /// [stamp] is false.
  void putApk({bool stamp = true}) {
    File(apkPath)
      ..createSync(recursive: true)
      ..writeAsStringSync('apk');
    if (stamp) {
      File(stampPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('');
    }
  }

  bool get stampExists => File(stampPath).existsSync();

  Map<String, String> environment({bool withRoot = true}) => <String, String>{
        'HOME': home,
        if (withRoot) 'FLUTTER_ROOT': sdkRoot,
      };

  Future<ProcessResult> _runner(
      String executable, List<String> arguments) async {
    final call = Call(executable, arguments);
    calls.add(call);
    final h = handler;
    final custom = h == null ? null : h(call);
    if (custom != null) return custom;
    // `perch setup` deletes old entries until Flutter says there are none.
    if (arguments.length > 1 &&
        arguments[0] == 'custom-devices' &&
        arguments[1] == 'delete') {
      return ProcessResult(
        0,
        1,
        '',
        'Couldn\'t find device with id "perch" in config at '
            '"/home/dev/.config/custom_devices.json"',
      );
    }
    return ok();
  }

  /// Run inside the faked `flutter create` / `pub get` once they succeed, so a
  /// test can request termination "between steps".
  void Function()? onCreateStart;
  void Function()? onPubGetStart;
  void Function()? afterCreate;
  void Function()? afterPubGet;

  Future<ProcessResult> _build(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
  }) async {
    builds.add(
      Call(
        executable,
        arguments,
        workingDirectory: workingDirectory,
        environment: environment,
      ),
    );
    if (arguments.first == 'create') {
      onCreateStart?.call();
      staleExistedAtCreate = File('$buildDir/stale.txt').existsSync();
      lockAtCreate = _readLock();
      if (createThrows) {
        throw ProcessException(executable, arguments, 'cannot run', 2);
      }
      if (createExit != 0) return failed(createExit);
      _writeGeneratedProject();
      afterCreate?.call();
      return ok();
    }
    if (arguments.first == 'pub') {
      onPubGetStart?.call();
      if (pubGetThrows) {
        throw ProcessException(executable, arguments, 'cannot run', 2);
      }
      final cwd = workingDirectory ?? buildDir;
      for (final path in _snapshotPaths) {
        final f = File('$cwd/$path');
        atPubGet[path] = f.existsSync() ? f.readAsStringSync() : null;
      }
      if (pubGetExit != 0) return failed(pubGetExit);
      afterPubGet?.call();
      return ok();
    }
    if (arguments.first == 'build') {
      final cwd = workingDirectory ?? buildDir;
      atBuildStamp = stampExists;
      lockAtBuildStart = _readLock();
      onProjectBuild?.call(cwd);
      for (final path in _snapshotPaths) {
        final f = File('$cwd/$path');
        atBuild[path] = f.existsSync() ? f.readAsStringSync() : null;
      }
      final hook = whileBuilding;
      if (hook != null) await hook();
      lockAtBuildEnd = _readLock();
      if (buildExit != 0) return failed(buildExit);
      if (writeApk) {
        final flavorAt = arguments.indexOf('--flavor');
        final flavor = flavorAt == -1 ? null : arguments[flavorAt + 1];
        final name = flavor == null ? 'app-debug.apk' : 'app-$flavor-debug.apk';
        File('$cwd/build/app/outputs/flutter-apk/$name')
          ..createSync(recursive: true)
          ..writeAsStringSync('apk');
      }
      return ok();
    }
    fail('unexpected flutter command: $executable ${arguments.join(' ')}');
  }

  List<String> get _snapshotPaths => <String>[
        ...shellTemplate.keys,
        generatedMainActivity,
        gradlePath,
        manifestPath,
        propertiesPath,
        rootGradlePath,
        'pubspec.yaml',
        'pubspec.lock',
        ...extraSnapshotPaths,
      ];

  void _writeGeneratedProject() {
    void write(String relative, String content) {
      file(relative)
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    }

    if (!omitGradle) {
      write(
        gradlePath,
        gradleOverride ??
            fixture(sdk.gradleFixture)
                .replaceAll('{{androidIdentifier}}', 'dev.perch.perch_shell'),
      );
    }
    write(
      manifestPath,
      fixture('templates/${sdk.version}/AndroidManifest.xml.tmpl')
          .replaceAll('{{projectName}}', 'perch_shell'),
    );
    write(propertiesPath, propertiesOverride ?? fixture(sdk.propertiesFixture));
    write(rootGradlePath, rootGradleOverride ?? fixture(sdk.rootGradleFixture));
    write(
      generatedMainActivity,
      'package dev.perch.perch_shell\n\nclass MainActivity\n',
    );
    write('lib/main.dart', '// generated main\nvoid main() {}\n');
    write('pubspec.yaml', 'name: perch_shell\n# generated pubspec\n');
  }

  Future<int> go(
    List<String> args, {
    Map<String, String>? env,
    bool useCacheRoot = true,
    int hostPid = 777,
  }) {
    final BuildRunner buildRunner = _build;
    return run(
      args,
      runner: _runner,
      buildRunner: buildRunner,
      out: out,
      err: err,
      operatingSystem: 'macos',
      listDir: noDirectories,
      fileExists: noFiles,
      environment: env ?? environment(),
      cacheRoot: useCacheRoot ? cacheRoot : null,
      shellTemplate: shellTemplate,
      hostPid: hostPid,
    ).timeout(const Duration(seconds: 10));
  }

  List<String> get outLines => out
      .toString()
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();

  List<List<String>> get runnerArgs => calls.map((c) => c.arguments).toList();
}
