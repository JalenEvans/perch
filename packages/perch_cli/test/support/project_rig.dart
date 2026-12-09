import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'shell_rig.dart';

/// A tiny loader template to inject (`loaderTemplate:`): file name under
/// `android/app/src/debug/java/dev/perch/loader/` -> source.
const Map<String, String> testLoader = <String, String>{
  'PerchProvider.java': '// perch provider\npackage dev.perch.loader;\n',
  'PerchFlutterActivity.java': '// perch activity\npackage dev.perch.loader;\n',
  'PerchFlutterFragmentActivity.java':
      '// perch fragment activity\npackage dev.perch.loader;\n',
};

/// [testLoader] with the Wi-Fi part: a Kotlin loader class and a file of the
/// generic shell's Wi-Fi client (`shell/wifi/<name>` ->
/// `android/app/src/debug/java/dev/perch/shell/wifi/<name>`).
const Map<String, String> testWifiLoader = <String, String>{
  ...testLoader,
  'PerchConnectActivity.kt': '// perch connect\npackage dev.perch.loader\n',
  'shell/wifi/Protocol.kt': '// protocol\npackage dev.perch.shell.wifi\n',
};

const String loaderDir = 'android/app/src/debug/java/dev/perch/loader';

/// `run()` with the project-shell seams. Pinned on `run()`:
/// - `String? projectDir`: the project to read plugins, manifest and sources
///   from; defaults to `Directory.current.path`.
/// - `Map<String, String>? loaderTemplate`: the Java loader files to inject
///   into a project build (default: the embedded `kLoaderTemplate`).
extension ProjectRigGo on ShellRig {
  Future<int> goProject(
    List<String> args, {
    required String projectDir,
    Map<String, String>? loaderTemplate = testLoader,
    Map<String, String>? env,
    int hostPid = 777,
    String operatingSystem = 'macos',
    Duration? lockHeartbeatInterval,
    ProcessStarter? starter,
    Future<void>? terminate,
    Duration pidPollInterval = const Duration(milliseconds: 1),
    Duration pidTimeout = const Duration(seconds: 2),
  }) {
    return run(
      args,
      runner: runnerFn,
      buildRunner: buildRunnerFn,
      out: out,
      err: err,
      operatingSystem: operatingSystem,
      environment: env ?? environment(),
      cacheRoot: cacheRoot,
      shellTemplate: shellTemplate,
      hostPid: hostPid,
      projectDir: projectDir,
      loaderTemplate: loaderTemplate,
      lockHeartbeatInterval: lockHeartbeatInterval,
      listDir: noDirectories,
      fileExists: noFiles,
      lockPollInterval: Duration.zero,
      starter: starter,
      terminate: terminate,
      pidPollInterval: pidPollInterval,
      pidTimeout: pidTimeout,
    ).timeout(const Duration(seconds: 20));
  }
}

/// A logcat process that has nothing to say and ends at once.
class QuietProcess implements Process {
  @override
  Stream<List<int>> get stdout => const Stream<List<int>>.empty();

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Future<int> get exitCode async => 0;

  @override
  int get pid => 4242;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) => true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Which pieces a fake Flutter project is made of.
class ProjectSpec {
  const ProjectSpec({
    this.helper = false,
    this.plugins = false,
    this.pluginSet = 'hello-3.50.0',
    this.gradleWrapper = '9.5.0',
    this.flavors = false,
    this.application = 'com.example.app',
    this.javaMainActivity = false,
    this.manifestExtras = '',
    this.applicationExtras = '',
    this.applicationName,
    this.pubspecExtra = '',
    this.extraFiles = const <String, String>{},
  });

  /// An extra Kotlin source, so `chooseShell` picks the project shell.
  final bool helper;

  /// Real `.flutter-plugins-dependencies`, `pubspec.lock` and `pubspec.yaml`
  /// of the hello project (native Android plugins): `pluginSet` is
  /// `hello-3.50.0` or `hello-3.10.6` (the format differs between SDKs).
  final bool plugins;
  final String pluginSet;

  /// The Gradle version in gradle-wrapper.properties; null omits the file.
  final String? gradleWrapper;

  /// Adds `dev` and `prod` product flavors to the app's build.gradle.kts.
  final bool flavors;
  final String application;
  final bool javaMainActivity;

  /// Extra manifest children placed before `<application`.
  final String manifestExtras;

  /// Extra children of `<application>` (e.g. `<meta-data .../>`).
  final String applicationExtras;

  /// Replaces `android:name="${applicationName}"` on `<application>`.
  final String? applicationName;

  /// Text appended to pubspec.yaml (e.g. `resolution: workspace`).
  final String pubspecExtra;

  /// Written last: project-relative path -> content.
  final Map<String, String> extraFiles;
}

String fixtureText(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// Writes a project dir like `flutter create` (3.50.0, kotlin, kts) made it.
/// Junk that must not be copied (build outputs, other platforms, caches) is
/// included on purpose.
Directory makeProject([ProjectSpec spec = const ProjectSpec()]) {
  final dir = Directory.systemTemp.createTempSync('perch_proj_');
  addTearDown(() => dir.deleteSync(recursive: true));
  void put(String path, String content) {
    File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  final t = 'templates/3.50.0';
  if (spec.plugins) {
    final set = 'projects/${spec.pluginSet}';
    put('pubspec.yaml', fixtureText('$set/pubspec.yaml'));
    put('pubspec.lock', fixtureText('$set/pubspec.lock'));
    put(
      '.flutter-plugins-dependencies',
      fixtureText('$set/.flutter-plugins-dependencies'),
    );
  } else {
    put(
      'pubspec.yaml',
      'name: app\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n'
          'dependencies:\n  flutter:\n    sdk: flutter\n',
    );
  }
  put('lib/main.dart', 'void main() {}\n');
  put('lib/build/generated.dart', '// a source dir named build\n');
  put('assets/a.png', 'png');
  put(
    'android/app/src/main/AndroidManifest.xml',
    fixtureText('$t/AndroidManifest.xml.tmpl')
        .replaceAll('{{projectName}}', 'app')
        .replaceFirst('<application', '${spec.manifestExtras}<application')
        .replaceFirst(
          '</application>',
          spec.applicationExtras.isEmpty
              ? '</application>'
              : '    ${spec.applicationExtras}\n    </application>',
        )
        .replaceFirst(
          r'android:name="${applicationName}"',
          spec.applicationName == null
              ? r'android:name="${applicationName}"'
              : 'android:name="${spec.applicationName}"',
        ),
  );
  put(
    'android/app/src/debug/AndroidManifest.xml',
    fixtureText('$t/debug.AndroidManifest.xml.tmpl'),
  );
  final activity = spec.javaMainActivity
      ? fixtureText('$t/MainActivity.java.tmpl')
      : fixtureText('$t/MainActivity.kt.tmpl');
  put(
    spec.javaMainActivity
        ? 'android/app/src/main/java/com/example/app/MainActivity.java'
        : 'android/app/src/main/kotlin/com/example/app/MainActivity.kt',
    activity.replaceAll('{{androidIdentifier}}', 'com.example.app'),
  );
  if (spec.helper) {
    put(
      'android/app/src/main/kotlin/com/example/app/Helper.kt',
      'package com.example.app\n\nclass Helper\n',
    );
  }
  var gradle = fixtureText('$t/build.gradle.kts.tmpl')
      .replaceAll('{{androidIdentifier}}', spec.application);
  if (spec.flavors) {
    gradle += '\nandroid {\n  flavorDimensions += "env"\n'
        '  productFlavors {\n'
        '    create("dev") { dimension = "env"\n'
        '      applicationIdSuffix = ".dev" }\n'
        '    create("prod") { dimension = "env" }\n'
        '  }\n}\n';
  }
  put('android/app/build.gradle.kts', gradle);
  put('android/settings.gradle.kts', 'include(":app")\n');
  put(
    'android/gradle.properties',
    fixtureText('$t/gradle.properties.tmpl'),
  );
  final wrapper = spec.gradleWrapper;
  if (wrapper != null) {
    put(
      'android/gradle/wrapper/gradle-wrapper.properties',
      fixtureText('$t/gradle-wrapper.properties.tmpl')
          .replaceAll('{{gradleVersion}}', wrapper),
    );
  }
  if (spec.pubspecExtra.isNotEmpty) {
    final file = File('${dir.path}/pubspec.yaml');
    file.writeAsStringSync('${file.readAsStringSync()}${spec.pubspecExtra}');
  }
  spec.extraFiles.forEach(put);
  // Things that must not be copied.
  put('build/outputs/x.txt', 'build output');
  put('.dart_tool/package_config.json', '{}');
  put('ios/Runner/AppDelegate.swift', '// ios');
  put('web/index.html', '<html/>');
  put('android/.gradle/8.5/x.lock', 'lock');
  put('android/local.properties', 'sdk.dir=/x\n');
  put('android/app/build/outputs/apk/x.apk', 'apk');
  put('android/build/reports/r.html', 'report');
  put('.idea/workspace.xml', '<x/>');
  return dir;
}

/// Every file under [dir] (relative path -> bytes) plus every directory, to
/// assert that a project was left byte-identical.
Map<String, Object> snapshotTree(Directory dir) {
  final out = <String, Object>{};
  final root = dir.path;
  for (final entity in dir.listSync(recursive: true, followLinks: false)) {
    // `/` keys on every host: tests look files up as `lib/main.dart`.
    final relative =
        entity.path.substring(root.length + 1).replaceAll(r'\', '/');
    if (entity is File) {
      out[relative] = entity.readAsBytesSync();
    } else if (entity is Directory) {
      out['$relative/'] = const <int>[];
    }
  }
  return out;
}

void expectSameTree(Map<String, Object> before, Map<String, Object> after) {
  expect(after.keys.toSet(), before.keys.toSet(),
      reason: 'the set of files and directories must not change');
  before.forEach((path, bytes) {
    expect(after[path], bytes, reason: path);
  });
}

/// The native fingerprint of [project] as the project shell build computes it.
NativeFingerprint fingerprintOf(
  Directory project,
  ShellRig rig, {
  String? flavor,
  Map<String, String> loader = testLoader,
}) {
  final pluginsFile = File('${project.path}/.flutter-plugins-dependencies');
  final lockFile = File('${project.path}/pubspec.lock');
  final plugins = pluginsFile.existsSync() && lockFile.existsSync()
      ? pinPlugins(
          parseAndroidPlugins(pluginsFile.readAsStringSync()),
          parsePubspecLock(lockFile.readAsStringSync()),
          projectDir: project.path,
        )
      : <PinnedPlugin>[];
  final named = <Symbol, Object?>{
    #projectDir: project.path,
    #nativePlugins: plugins,
    #engineRev12: rig.sdk.rev12,
    #recipeVersion: kShellRecipeVersion,
    #flavor: flavor,
  };
  NativeFingerprint compute(Map<Symbol, Object?> arguments) =>
      Function.apply(computeNativeFingerprint, <Object?>[], arguments)
          as NativeFingerprint;
  // The files that get injected are part of the fingerprint. A build that
  // predates `loaderHash` is computed without it, so the other tests run.
  try {
    return compute(<Symbol, Object?>{
      ...named,
      #loaderHash: shellTemplateHash(loader),
    });
  } on NoSuchMethodError {
    return compute(named);
  }
}

/// `<cacheRoot>/project-<projectId>`
String projectCache(ShellRig rig, Directory project) =>
    '${rig.cacheRoot}/project-${projectId(project.path)}';

/// `<cacheRoot>/project-<id>/<rev12>-<fp8>`
String keyDirOf(ShellRig rig, Directory project, {String? flavor}) {
  final fp = fingerprintOf(project, rig, flavor: flavor);
  return '${projectCache(rig, project)}/${rig.sdk.rev12}-${fp.fp8}';
}

/// The copy of the project the shell is built in: `<keyDir>/app`.
String copyDirOf(ShellRig rig, Directory project, {String? flavor}) =>
    '${keyDirOf(rig, project, flavor: flavor)}/app';

String projectApkOf(ShellRig rig, Directory project, {String? flavor}) {
  final name = flavor == null ? 'app-debug.apk' : 'app-$flavor-debug.apk';
  return '${copyDirOf(rig, project, flavor: flavor)}/build/app/outputs/'
      'flutter-apk/$name';
}

/// The version name of a project shell build.
String projectBuildName(ShellRig rig, Directory project, {String? flavor}) {
  final fp = fingerprintOf(project, rig, flavor: flavor);
  return '${rig.sdk.version}-perch-${rig.sdk.rev12}-p${fp.fp8}';
}

/// A finished project build (apk + stamp) in the cache, as if built before.
void putProjectBuild(
  ShellRig rig,
  Directory project, {
  String? flavor,
  bool stamp = true,
}) {
  final apk = File(projectApkOf(rig, project, flavor: flavor))
    ..createSync(recursive: true)
    ..writeAsStringSync('apk');
  expect(apk.existsSync(), isTrue);
  if (stamp) {
    File('${copyDirOf(rig, project, flavor: flavor)}/.perch-complete')
      ..createSync(recursive: true)
      ..writeAsStringSync('');
  }
}

bool projectStampExists(ShellRig rig, Directory project, {String? flavor}) =>
    File('${copyDirOf(rig, project, flavor: flavor)}/.perch-complete')
        .existsSync();
