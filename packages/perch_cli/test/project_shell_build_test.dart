import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// `perch shell build --shell project`: the project's own debug APK with the
/// Perch loader injected, built in a copy of the project.
///
/// - cache: `<cacheRoot>/project-<projectId>/<rev12>-<fp8>/` holds the copy in
///   `app/`, the completion stamp at `app/.perch-complete` and
///   `fingerprint.json` (the sources of the native fingerprint, as JSON);
/// - the original project is never touched;
/// - one build call: `flutter build apk --debug --build-name=<ver>-perch-
///   <rev12>-p<fp8> [--flavor X]`, cwd = the copy, no create, no pub get;
/// - a rebuild prints `Rebuilding project shell: changed <sources>` (sorted,
///   `, `-joined) against the most recently used previous build of the same
///   project.
Future<ShellRig> rig({TestSdk sdk = sdk3500}) => ShellRig.create(sdk: sdk);

Future<int> build(
  ShellRig rig,
  Directory project, {
  List<String> extra = const <String>[],
  Map<String, String>? env,
  Map<String, String>? loader = testLoader,
}) {
  return rig.goProject(
    <String>['shell', 'build', '--shell', 'project', ...extra],
    projectDir: project.path,
    env: env,
    loaderTemplate: loader,
  );
}

const List<String> watched = <String>[
  'android/gradle.properties',
  'android/app/src/debug/AndroidManifest.xml',
  'android/app/src/main/kotlin/com/example/app/MainActivity.kt',
  'android/app/src/main/kotlin/com/example/app/Helper.kt',
  'android/app/src/main/java/com/example/app/MainActivity.java',
  'android/app/src/debug/kotlin/com/example/app/DebugOnly.kt',
  '$loaderDir/PerchProvider.java',
  '$loaderDir/PerchFlutterActivity.java',
  '$loaderDir/PerchFlutterFragmentActivity.java',
  'pubspec.yaml',
  'pubspec.lock',
  'pubspec_overrides.yaml',
  'lib/main.dart',
];

String text(String path) => File(path).readAsStringSync();

void main() {
  group('the build call', () {
    test('one flutter build apk --debug in the copy, nothing else', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));

      expect(await build(r, project), 0);
      expect(r.builds, hasLength(1));
      final call = r.builds.single;
      expect(call.executable, '${r.sdkRoot}/bin/flutter');
      expect(call.arguments, <String>[
        'build',
        'apk',
        '--debug',
        '--build-name=${projectBuildName(r, project)}',
      ]);
      expect(call.workingDirectory, copyDirOf(r, project));
      expect(call.environment?['FLUTTER_ALREADY_LOCKED'], isNot('true'));
    });

    test('the build name is <ver>-perch-<rev12>-p<fp8>', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      final fp = fingerprintOf(project, r);
      expect(
        r.builds.single.arguments,
        contains('--build-name=3.50.0-perch-371f77202a73-p${fp.fp8}'),
      );
    });

    test('the cache dir is project-<id>/<rev12>-<fp8>/app', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      final fp = fingerprintOf(project, r);
      expect(
        copyDirOf(r, project),
        '${r.cacheRoot}/project-${projectId(project.path)}/'
        '371f77202a73-${fp.fp8}/app',
      );
      expect(Directory(copyDirOf(r, project)).existsSync(), isTrue);
    });

    test('a flavor adds --flavor <name> and names the apk after it', () async {
      final r = await rig();
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );

      expect(await build(r, project, extra: <String>['--flavor', 'dev']), 0);
      final args = r.builds.single.arguments;
      expect(args.sublist(args.length - 2), <String>['--flavor', 'dev']);
      expect(
        args,
        contains(
          '--build-name=${projectBuildName(r, project, flavor: 'dev')}',
        ),
      );
      expect(r.builds.single.workingDirectory,
          copyDirOf(r, project, flavor: 'dev'));
      expect(r.outLines, contains(projectApkOf(r, project, flavor: 'dev')));
      expect(projectApkOf(r, project, flavor: 'dev'),
          endsWith('/app-dev-debug.apk'));
    });

    test('flavors are separate builds (the flavor is in the fingerprint)',
        () async {
      final r = await rig();
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );
      expect(
        keyDirOf(r, project, flavor: 'dev'),
        isNot(keyDirOf(r, project, flavor: 'prod')),
      );
      expect(keyDirOf(r, project), isNot(keyDirOf(r, project, flavor: 'dev')));
    });

    test('prints the apk path and exits 0', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      expect(await build(r, project), 0);
      expect(r.outLines, contains(projectApkOf(r, project)));
      expect(File(projectApkOf(r, project)).existsSync(), isTrue);
    });
  });

  group('the copy', () {
    test('has the sources and none of the excluded things', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      late Map<String, Object> atBuild;
      r.onProjectBuild = (cwd) => atBuild = snapshotTree(Directory(cwd));

      expect(await build(r, project), 0);
      for (final present in <String>[
        'pubspec.yaml',
        'lib/main.dart',
        'lib/build/generated.dart',
        'assets/a.png',
        'android/app/build.gradle.kts',
        'android/app/src/main/AndroidManifest.xml',
        'android/gradle.properties',
        'android/settings.gradle.kts',
      ]) {
        expect(atBuild.containsKey(present), isTrue, reason: present);
      }
      for (final path in atBuild.keys) {
        expect(isExcludedFromProjectCopy(path), isFalse, reason: path);
      }
      for (final absent in <String>[
        'build/outputs/x.txt',
        '.dart_tool/package_config.json',
        'ios/Runner/AppDelegate.swift',
        'web/index.html',
        'android/.gradle/8.5/x.lock',
        'android/local.properties',
        'android/app/build/outputs/apk/x.apk',
        'android/build/reports/r.html',
        '.idea/workspace.xml',
      ]) {
        expect(atBuild.containsKey(absent), isFalse, reason: absent);
      }
    });

    test('the original project is byte-identical afterwards', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      final before = snapshotTree(project);

      expect(await build(r, project), 0);
      expectSameTree(before, snapshotTree(project));
    });

    test('the original is untouched when the build fails too', () async {
      final r = await rig();
      r.buildExit = 1;
      final project = makeProject(const ProjectSpec(helper: true));
      final before = snapshotTree(project);

      expect(await build(r, project), 1);
      expectSameTree(before, snapshotTree(project));
    });

    test('and with a JDK, a flavor and plugins in play', () async {
      final r = await rig();
      final project = makeProject(
        const ProjectSpec(helper: true, plugins: true, flavors: true),
      );
      final before = snapshotTree(project);

      expect(
        await build(
          r,
          project,
          extra: <String>['--flavor', 'dev', '--java-home', '/jdk17/home'],
        ),
        0,
      );
      expectSameTree(before, snapshotTree(project));
    });

    test('path dependencies are made absolute against the ORIGINAL project',
        () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      final pubspec = fixtureText('projects/perch_cli/pubspec.yaml');
      final lock = fixtureText('projects/perch_cli/pubspec.lock');
      const overrides = 'dependency_overrides:\n  other:\n'
          '    path: ../other_pkg\n';
      File('${project.path}/pubspec.yaml').writeAsStringSync(pubspec);
      File('${project.path}/pubspec.lock').writeAsStringSync(lock);
      File('${project.path}/pubspec_overrides.yaml')
          .writeAsStringSync(overrides);
      r.extraSnapshotPaths.addAll(watched);

      expect(await build(r, project), 0);
      expect(
        r.atBuild['pubspec.yaml'],
        absolutizePubspecPaths(pubspec, projectDir: project.path),
      );
      expect(
        r.atBuild['pubspec.lock'],
        absolutizeLockPaths(lock, projectDir: project.path),
      );
      expect(
        r.atBuild['pubspec_overrides.yaml'],
        absolutizePubspecPaths(overrides, projectDir: project.path),
      );
      expect(r.atBuild['pubspec.yaml'], isNot(contains('path: ../')));
      expect(
        text('${project.path}/pubspec.yaml'),
        pubspec,
        reason: 'the original keeps its relative paths',
      );
    });

    test('a project without path dependencies keeps its pubspec files',
        () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      expect(r.atBuild['pubspec.yaml'], text('${project.path}/pubspec.yaml'));
    });

    test('a partial earlier copy is wiped and re-copied from scratch',
        () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      final copy = copyDirOf(r, project);
      // Simulate an interrupted build: no stamp, a stale file, and a source
      // that has since been removed from the project.
      File('$copy/.perch-complete').deleteSync();
      File('$copy/stale.txt').writeAsStringSync('left over');
      File('${project.path}/assets/a.png').deleteSync();

      expect(await build(r, project), 0);
      expect(File('$copy/stale.txt').existsSync(), isFalse);
      expect(File('$copy/assets/a.png').existsSync(), isFalse);
      expect(File('$copy/lib/main.dart').existsSync(), isTrue);
    });
  });

  group('loader injection', () {
    test('the loader files are written to the debug source set', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      r.extraSnapshotPaths.addAll(watched);

      expect(await build(r, project), 0);
      testLoader.forEach((name, source) {
        expect(r.atBuild['$loaderDir/$name'], source, reason: name);
      });
    });

    test('an injected loader template is what gets written', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      r.extraSnapshotPaths.addAll(watched);

      await build(
        r,
        project,
        loader: <String, String>{'PerchProvider.java': '// only this one\n'},
      );
      expect(r.atBuild['$loaderDir/PerchProvider.java'], '// only this one\n');
      expect(r.atBuild['$loaderDir/PerchFlutterActivity.java'], isNull);
    });

    test('the embedded kLoaderTemplate holds the three Perch loader classes',
        () {
      expect(
          kLoaderTemplate.keys,
          containsAll(<String>[
            'PerchProvider.java',
            'PerchFlutterActivity.java',
            'PerchFlutterFragmentActivity.java',
          ]));
      // The package follows the path.
      kLoaderTemplate.forEach((name, source) {
        if (name.startsWith('res/')) return; // XML: no package
        final package = name.startsWith('shell/wifi/')
            ? 'dev.perch.shell.wifi'
            : 'dev.perch.loader';
        expect(
            source,
            matches(RegExp('^package ${RegExp.escape(package)};?\\s*\$',
                multiLine: true)),
            reason: name);
      });
    });

    test(
        'it holds the Wi-Fi loader: the connect activity and every file of '
        'the shell\'s Wi-Fi client, as they are', () {
      expect(kLoaderTemplate.keys, contains('PerchConnectActivity.kt'));
      final wifi = Directory(
        '../../apps/perch_shell/android/app/src/main/kotlin/dev/perch/shell/wifi',
      );
      final files = wifi.listSync().whereType<File>().toList();
      expect(files.length, greaterThan(10));
      for (final file in files) {
        final name = file.uri.pathSegments.last;
        expect(
          kLoaderTemplate['shell/wifi/$name'],
          file.readAsStringSync().replaceAll('\r\n', '\n'),
          reason: name,
        );
      }
    });

    test('the debug manifest gets the provider (addLoaderProvider)', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      r.extraSnapshotPaths.addAll(watched);
      final original = text(
        '${project.path}/android/app/src/debug/AndroidManifest.xml',
      );

      expect(await build(r, project), 0);
      expect(
        r.atBuild['android/app/src/debug/AndroidManifest.xml'],
        addLoaderProvider(original),
      );
      expect(
        r.atBuild['android/app/src/debug/AndroidManifest.xml'],
        contains('dev.perch.loader.PerchProvider'),
      );
    });

    test('a project without a debug manifest gets a new one', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/debug/AndroidManifest.xml')
          .deleteSync();
      r.extraSnapshotPaths.addAll(watched);

      expect(await build(r, project), 0);
      expect(
        r.atBuild['android/app/src/debug/AndroidManifest.xml'],
        addLoaderProvider(null),
      );
    });

    test('a malformed debug manifest: exit 1, no build', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/debug/AndroidManifest.xml')
          .writeAsStringSync('<manifest');

      expect(await build(r, project), 1);
      expect(r.err.toString(), contains('AndroidManifest.xml'));
      expect(r.builds, isEmpty);
      expect(projectStampExists(r, project), isFalse);
    });
  });

  group('superclass rewrite', () {
    test('Kotlin MainActivity is pointed at the loader activity', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      r.extraSnapshotPaths.addAll(watched);
      final original = text(
        '${project.path}/android/app/src/main/kotlin/com/example/app/'
        'MainActivity.kt',
      );

      expect(await build(r, project), 0);
      expect(
        r.atBuild['android/app/src/main/kotlin/com/example/app/'
            'MainActivity.kt'],
        rewriteActivitySuperclass(
          'android/app/src/main/kotlin/com/example/app/MainActivity.kt',
          original,
        ).source,
      );
      expect(
        r.atBuild['android/app/src/main/kotlin/com/example/app/'
            'MainActivity.kt'],
        contains('dev.perch.loader.PerchFlutterActivity()'),
      );
    });

    test('files without a Flutter activity are left as they are', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      r.extraSnapshotPaths.addAll(watched);

      await build(r, project);
      expect(
        r.atBuild['android/app/src/main/kotlin/com/example/app/Helper.kt'],
        text('${project.path}/android/app/src/main/kotlin/com/example/app/'
            'Helper.kt'),
      );
    });

    test('a Java MainActivity works too', () async {
      final r = await rig();
      final project = makeProject(
        const ProjectSpec(helper: true, javaMainActivity: true),
      );
      r.extraSnapshotPaths.addAll(watched);

      expect(await build(r, project), 0);
      expect(
        r.atBuild[
            'android/app/src/main/java/com/example/app/MainActivity.java'],
        contains('extends dev.perch.loader.PerchFlutterActivity'),
      );
    });

    test('only src/main is rewritten, not other source sets', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/debug/kotlin/com/example/app/'
          'DebugOnly.kt')
        ..createSync(recursive: true)
        ..writeAsStringSync('class DebugOnly : FlutterActivity()\n');
      r.extraSnapshotPaths.addAll(watched);

      expect(await build(r, project), 0);
      expect(
        r.atBuild['android/app/src/debug/kotlin/com/example/app/DebugOnly.kt'],
        'class DebugOnly : FlutterActivity()\n',
      );
    });

    test('several activities across files all count', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/main/kotlin/com/example/app/'
          'Second.kt')
        ..createSync(recursive: true)
        ..writeAsStringSync('class Second : FlutterFragmentActivity()\n');
      final copy = copyDirOf(r, project);

      expect(await build(r, project), 0);
      expect(
        text('$copy/android/app/src/main/kotlin/com/example/app/Second.kt'),
        'class Second : dev.perch.loader.PerchFlutterFragmentActivity()\n',
      );
    });

    test('no FlutterActivity at all: exit 1, no build, no stamp', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/main/kotlin/com/example/app/'
              'MainActivity.kt')
          .writeAsStringSync('package com.example.app\nclass MainActivity\n');
      final before = snapshotTree(project);

      expect(await build(r, project), 1);
      expect(r.err.toString(), contains('FlutterActivity'));
      expect(r.builds, isEmpty);
      expect(projectStampExists(r, project), isFalse);
      expect(File(r.lockPath).existsSync(), isFalse);
      expectSameTree(before, snapshotTree(project));
    });

    test('a FlutterActivity only in a comment does not count', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/main/kotlin/com/example/app/'
              'MainActivity.kt')
          .writeAsStringSync('// class MainActivity : FlutterActivity()\n'
              'class MainActivity\n');

      expect(await build(r, project), 1);
      expect(r.err.toString(), contains('FlutterActivity'));
      expect(r.builds, isEmpty);
    });
  });

  group('JDK selection', () {
    String? javaHomeLine(ShellRig r) {
      final props = r.atBuild['android/gradle.properties']!;
      final lines =
          props.split('\n').where((l) => l.startsWith('org.gradle.java.home'));
      expect(lines.length, lessThanOrEqualTo(1));
      return lines.isEmpty ? null : lines.single;
    }

    Directory fakeJdk() {
      final dir = Directory.systemTemp.createTempSync('perch_proj_jdk_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/release').writeAsStringSync('JAVA_VERSION="17.0.9"\n');
      return dir;
    }

    ProcessResult? Function(Call) detects(String home) => (call) =>
        call.executable == '/usr/libexec/java_home' ? ok('$home\n') : null;

    bool asked(ShellRig r) =>
        r.calls.any((c) => c.executable == '/usr/libexec/java_home');

    test('--java-home wins', () async {
      final jdk = fakeJdk();
      final r = await ShellRig.create(handler: detects(jdk.path));
      r.extraSnapshotPaths.add('android/gradle.properties');
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: '7.6.3'),
      );

      expect(
        await build(
          r,
          project,
          extra: <String>['--java-home', '/flag/jdk'],
          env: <String, String>{
            ...r.environment(),
            'PERCH_JAVA_HOME': '/env/jdk',
          },
        ),
        0,
      );
      expect(javaHomeLine(r), 'org.gradle.java.home=/flag/jdk');
      expect(asked(r), isFalse);
    });

    test('PERCH_JAVA_HOME is next', () async {
      final jdk = fakeJdk();
      final r = await ShellRig.create(handler: detects(jdk.path));
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: '7.6.3'),
      );

      expect(
        await build(
          r,
          project,
          env: <String, String>{
            ...r.environment(),
            'PERCH_JAVA_HOME': '/env/jdk',
          },
        ),
        0,
      );
      expect(javaHomeLine(r), 'org.gradle.java.home=/env/jdk');
      expect(asked(r), isFalse);
    });

    test("Gradle 7.6.3 in the project's wrapper: detect a JDK 17", () async {
      final jdk = fakeJdk();
      final r = await ShellRig.create(handler: detects(jdk.path));
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: '7.6.3'),
      );

      expect(await build(r, project), 0);
      expect(javaHomeLine(r), 'org.gradle.java.home=${posix(jdk.path)}');
      expect(r.err.toString(), isEmpty);
    });

    test('Gradle 9.5.0 in the wrapper: no JDK business at all', () async {
      final jdk = fakeJdk();
      final r = await ShellRig.create(handler: detects(jdk.path));
      final project = makeProject(const ProjectSpec(helper: true));

      expect(await build(r, project), 0);
      expect(javaHomeLine(r), isNull);
      expect(asked(r), isFalse);
      expect(r.err.toString(), isEmpty);
    });

    test("the project's wrapper decides, not the SDK's template", () async {
      // The 3.10.6 SDK's own template wants JDK 17, but this project pins
      // Gradle 8.10.2 in its wrapper.
      final jdk = fakeJdk();
      final r = await ShellRig.create(
        sdk: sdk3106,
        handler: detects(jdk.path),
      );
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: '8.10.2'),
      );

      expect(await build(r, project), 0);
      expect(javaHomeLine(r), isNull);
      expect(asked(r), isFalse);
    });

    test('Gradle 7 needed but no JDK 17 found: warns and builds anyway',
        () async {
      final r = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: '7.6.3'),
      );

      expect(await build(r, project), 0);
      expect(javaHomeLine(r), isNull);
      expect(r.err.toString(), contains('JDK 17'));
      expect(r.err.toString(), contains('PERCH_JAVA_HOME'));
    });

    test('no gradle-wrapper.properties: tries detection, warns if none',
        () async {
      final r = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: null),
      );

      expect(await build(r, project), 0);
      expect(asked(r), isTrue);
      expect(r.err.toString(), contains('PERCH_JAVA_HOME'));
    });

    test("the project's other gradle.properties lines are kept", () async {
      final r = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(helper: true, gradleWrapper: '7.6.3'),
      );
      final props = File('${project.path}/android/gradle.properties');
      props.writeAsStringSync('${props.readAsStringSync()}my.own=flag\n');

      expect(
        await build(r, project, extra: <String>['--java-home', '/flag/jdk']),
        0,
      );
      final lines = r.atBuild['android/gradle.properties']!.split('\n');
      expect(lines, contains('my.own=flag'));
      expect(lines, contains('org.gradle.java.home=/flag/jdk'));
    });

    test('an existing java.home line is replaced, not duplicated', () async {
      final r = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final props = File('${project.path}/android/gradle.properties');
      props.writeAsStringSync(
        '${props.readAsStringSync()}org.gradle.java.home=/old/jdk\n',
      );
      final before = props.readAsStringSync();

      expect(
        await build(r, project, extra: <String>['--java-home', '/flag/jdk']),
        0,
      );
      expect(javaHomeLine(r), 'org.gradle.java.home=/flag/jdk');
      expect(props.readAsStringSync(), before, reason: 'only the copy changes');
    });

    test('a project without gradle.properties gets one in the copy', () async {
      final r = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/gradle.properties').deleteSync();

      expect(
        await build(r, project, extra: <String>['--java-home', '/flag/jdk']),
        0,
      );
      expect(javaHomeLine(r), 'org.gradle.java.home=/flag/jdk');
      expect(
        File('${project.path}/android/gradle.properties').existsSync(),
        isFalse,
      );
    });
  });

  group('completion, fingerprint and rebuild messages', () {
    test('the stamp is written after the build, not before', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      late bool stampDuringBuild;
      r.onProjectBuild =
          (cwd) => stampDuringBuild = File('$cwd/.perch-complete').existsSync();

      expect(await build(r, project), 0);
      expect(stampDuringBuild, isFalse);
      expect(projectStampExists(r, project), isTrue);
    });

    test('fingerprint.json holds the fingerprint sources', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);

      final file = File('${keyDirOf(r, project)}/fingerprint.json');
      expect(file.existsSync(), isTrue);
      final stored =
          (jsonDecode(file.readAsStringSync()) as Map).cast<String, String>();
      expect(stored, fingerprintOf(project, r).sources);
    });

    test('the first build prints no rebuild message', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      expect(r.out.toString(), isNot(contains('Rebuilding project shell')));
    });

    test('a native change prints what changed and builds in a new dir',
        () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      final first = fingerprintOf(project, r);
      final firstDir = keyDirOf(r, project);

      File('${project.path}/android/app/src/main/kotlin/com/example/app/'
              'Helper.kt')
          .writeAsStringSync('package com.example.app\nclass Helper2\n');
      final second = fingerprintOf(project, r);
      expect(changedSources(first, second), <String>['android']);

      expect(await build(r, project), 0);
      expect(r.outLines, contains('Rebuilding project shell: changed android'));
      expect(keyDirOf(r, project), isNot(firstDir));
      expect(Directory(firstDir).existsSync(), isTrue);
    });

    test('several changed sources are listed sorted, comma separated',
        () async {
      final r = await rig();
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );
      await build(r, project);
      final first = fingerprintOf(project, r);

      File('${project.path}/android/app/src/main/kotlin/com/example/app/'
              'Helper.kt')
          .writeAsStringSync('class Helper2\n');
      final second = fingerprintOf(project, r, flavor: 'dev');
      expect(changedSources(first, second), <String>['android', 'flavor']);

      expect(await build(r, project, extra: <String>['--flavor', 'dev']), 0);
      expect(
        r.outLines,
        contains('Rebuilding project shell: changed android, flavor'),
      );
    });

    test('a Dart-only edit is a cache hit: no build, no message', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      File('${project.path}/lib/main.dart').writeAsStringSync('// edited\n');
      final builds = r.builds.length;
      r.out.clear();

      expect(await build(r, project), 0);
      expect(r.builds, hasLength(builds));
      expect(r.outLines, <String>[projectApkOf(r, project)]);
    });

    test('a cache hit touches the stamp', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      putProjectBuild(r, project);
      final stamp = File('${copyDirOf(r, project)}/.perch-complete')
        ..setLastModifiedSync(DateTime.utc(2001, 1, 1));

      expect(await build(r, project), 0);
      expect(r.builds, isEmpty);
      expect(
        DateTime.now().difference(stamp.lastModifiedSync()).inSeconds.abs(),
        lessThan(30),
      );
    });

    test('plugins are part of the fingerprint and change the dir', () async {
      final r = await rig();
      final plain = makeProject(const ProjectSpec(helper: true));
      final withPlugins = makeProject(
        const ProjectSpec(helper: true, plugins: true),
      );
      expect(
        fingerprintOf(withPlugins, r).sources['plugins'],
        isNot(fingerprintOf(plain, r).sources['plugins']),
      );
      expect(await build(r, withPlugins), 0);
      expect(
        Directory(copyDirOf(r, withPlugins)).existsSync(),
        isTrue,
      );
    });
  });

  group('failures', () {
    test('flutter build exits non-zero: exit 1, no stamp, no apk path',
        () async {
      final r = await rig();
      r.buildExit = 1;
      final project = makeProject(const ProjectSpec(helper: true));

      expect(await build(r, project), 1);
      expect(projectStampExists(r, project), isFalse);
      expect(r.out.toString(), isNot(contains('app-debug.apk')));
      expect(r.err.toString(), isNotEmpty);
      expect(File(r.lockPath).existsSync(), isFalse);
    });

    test('no apk is produced: exit 1, no stamp', () async {
      final r = await rig();
      r.writeApk = false;
      final project = makeProject(const ProjectSpec(helper: true));

      expect(await build(r, project), 1);
      expect(projectStampExists(r, project), isFalse);
      expect(r.out.toString(), isNot(contains('app-debug.apk')));
    });

    test('a failed build is not a cache hit next time', () async {
      final r = await rig();
      r.buildExit = 1;
      final project = makeProject(const ProjectSpec(helper: true));
      await build(r, project);
      r.buildExit = 0;

      expect(await build(r, project), 0);
      expect(r.builds, hasLength(2), reason: 'built again');
    });

    test('an invalid Flutter version is refused before any copy', () async {
      final r = await rig(sdk: sdk3106);
      File('${r.sdkRoot}/version').writeAsStringSync('3.10.6+local');
      final project = makeProject(const ProjectSpec(helper: true));

      expect(await build(r, project), 1);
      expect(r.err.toString(), contains('3.10.6+local'));
      expect(r.builds, isEmpty);
      expect(Directory(r.cacheRoot).existsSync(), isFalse);
    });
  });

  group('lock and prune', () {
    test('the cache lock is held while flutter builds, then released',
        () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));

      expect(await build(r, project), 0);
      expect(r.lockAtBuildStart, isNotNull);
      expect(File(r.lockPath).existsSync(), isFalse);
    });

    test('a lock lost mid-build fails the build before the stamp', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      r.whileBuilding = () async {
        File(r.lockPath).writeAsStringSync(
          jsonEncode(<String, Object?>{
            'pid': 999999,
            'startedAt': DateTime.now().toUtc().toIso8601String(),
            'heartbeatAt': DateTime.now().toUtc().toIso8601String(),
          }),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
      };

      final code = await r.goProject(
        <String>['shell', 'build', '--shell', 'project'],
        projectDir: project.path,
        loaderTemplate: testLoader,
        lockHeartbeatInterval: const Duration(milliseconds: 10),
      );
      expect(code, 1);
      expect(projectStampExists(r, project), isFalse);
      expect(r.err.toString().toLowerCase(), contains('lock'));
    });

    Directory stampedBuild(
        ShellRig r, Directory project, String name, DateTime used) {
      final dir = Directory('${projectCache(r, project)}/$name');
      File('${dir.path}/app/.perch-complete')
        ..createSync(recursive: true)
        ..writeAsStringSync('')
        ..setLastModifiedSync(used);
      File('${dir.path}/app/build/app.apk')
        ..createSync(recursive: true)
        ..writeAsStringSync('apk');
      return dir;
    }

    final base = DateTime.now().toUtc().subtract(const Duration(days: 30));
    DateTime day(int n) => base.add(Duration(days: n));

    test('keeps 3 builds per project dir, by stamp mtime, any engine rev',
        () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      final oldest = stampedBuild(r, project, 'cf56914b326e-00000001', day(1));
      final old = stampedBuild(r, project, 'cdbeda788a29-00000002', day(2));
      final newer = stampedBuild(r, project, '371f77202a73-00000003', day(3));
      final newest = stampedBuild(r, project, 'cf56914b326e-00000004', day(4));

      expect(await build(r, project), 0);
      expect(oldest.existsSync(), isFalse);
      expect(old.existsSync(), isFalse);
      expect(newer.existsSync(), isTrue);
      expect(newest.existsSync(), isTrue);
      expect(Directory(keyDirOf(r, project)).existsSync(), isTrue);
    });

    test('other projects and the generic shell cache are untouched', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      final other = makeProject(const ProjectSpec(helper: true));
      final others = <Directory>[
        for (var i = 1; i <= 5; i++)
          stampedBuild(r, other, '371f77202a73-0000000$i', day(i)),
      ];
      final generic = Directory('${r.cacheRoot}/371f77202a73-deadbeef')
        ..createSync(recursive: true);
      File('${generic.path}/perch_shell/.perch-complete')
        ..createSync(recursive: true)
        ..writeAsStringSync('')
        ..setLastModifiedSync(day(1));

      expect(await build(r, project), 0);
      for (final dir in others) {
        expect(dir.existsSync(), isTrue, reason: dir.path);
      }
      expect(generic.existsSync(), isTrue);
    });

    test('unstamped builds of the project are deleted', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      final partial = Directory(
        '${projectCache(r, project)}/371f77202a73-0000000f/app/build',
      )..createSync(recursive: true);

      expect(await build(r, project), 0);
      expect(partial.existsSync(), isFalse);
    });

    test('a cache hit and a failed build prune nothing', () async {
      final r = await rig();
      final project = makeProject(const ProjectSpec(helper: true));
      final dirs = <Directory>[
        for (var i = 1; i <= 5; i++)
          stampedBuild(r, project, '371f77202a73-0000000$i', day(i)),
      ];
      putProjectBuild(r, project);
      expect(await build(r, project), 0);
      for (final dir in dirs) {
        expect(dir.existsSync(), isTrue, reason: 'cache hit: ${dir.path}');
      }

      final failing = await rig();
      failing.buildExit = 1;
      final project2 = makeProject(const ProjectSpec(helper: true));
      final dirs2 = <Directory>[
        for (var i = 1; i <= 5; i++)
          stampedBuild(failing, project2, '371f77202a73-0000000$i', day(i)),
      ];
      expect(await build(failing, project2), 1);
      for (final dir in dirs2) {
        expect(dir.existsSync(), isTrue, reason: 'failure: ${dir.path}');
      }
    });
  });
}
