import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// The Wi-Fi part of the project shell's loader.
///
/// - A Kotlin app (any `.kt` under `android/app/src`, or an app build file
///   whose code, comments aside, applies the Kotlin plugin or has a `kotlin {`
///   block) gets every loader file: plain names into
///   `src/debug/java/dev/perch/loader/`, `shell/wifi/<name>` into
///   `src/debug/java/dev/perch/shell/wifi/`; other paths are refused.
/// - A Java-only app gets only the `.java` files and the provider.
/// - `String addWifiLoaderEntries(String manifest)` (exported) edits the debug
///   manifest after `addLoaderProvider`.
/// - `computeNativeFingerprint(..., String? loaderHash)`: `sources['loader']`
///   is `shellTemplateHash` of the files injected.
const String debugManifest = 'android/app/src/debug/AndroidManifest.xml';
const String mainManifest = 'android/app/src/main/AndroidManifest.xml';
const String wifiDir = 'android/app/src/debug/java/dev/perch/shell/wifi';
const String ns = 'http://schemas.android.com/apk/res/android';

/// A Java app's build file: the word Kotlin only in a comment.
const String javaGradle = '''
plugins {
    id("com.android.application")
    // The Flutter Gradle Plugin must be applied after the Android and Kotlin Gradle plugins.
    id("dev.flutter.flutter-gradle-plugin")
}
android {
    namespace = "com.example.app"
    defaultConfig {
        applicationId = "com.example.app"
    }
}
''';

Directory javaProject() => makeProject(
      const ProjectSpec(
        javaMainActivity: true,
        extraFiles: <String, String>{
          'android/app/build.gradle.kts': javaGradle,
          'android/app/src/main/java/com/example/app/Helper.java':
              'package com.example.app;\n\nclass Helper {}\n',
        },
      ),
    );

const List<String> watched = <String>[
  debugManifest,
  mainManifest,
  '$loaderDir/PerchProvider.java',
  '$loaderDir/PerchFlutterActivity.java',
  '$loaderDir/PerchFlutterFragmentActivity.java',
  '$loaderDir/PerchConnectActivity.kt',
  '$wifiDir/Protocol.kt',
];

Future<(ShellRig, int)> build(
  Directory project, {
  Map<String, String> loader = testWifiLoader,
  ShellRig? into,
}) async {
  final rig = into ?? await ShellRig.create();
  rig.extraSnapshotPaths.addAll(watched);
  final code = await rig.goProject(
    <String>['shell', 'build', '--shell', 'project'],
    projectDir: project.path,
    loaderTemplate: loader,
  );
  return (rig, code);
}

List<String> names(String xml, String element) => XmlDocument.parse(xml)
    .findAllElements(element)
    .map((e) => e.getAttribute('name', namespace: ns) ?? '')
    .toList();

int count(String xml, String permission) =>
    names(xml, 'uses-permission').where((n) => n == permission).length;

const String internet = 'android.permission.INTERNET';
const String networkState = 'android.permission.ACCESS_NETWORK_STATE';
const String connect = 'dev.perch.loader.PerchConnectActivity';

void main() {
  group('a Kotlin app', () {
    test('gets the Java classes, the Kotlin loader and the Wi-Fi client',
        () async {
      final (rig, code) =
          await build(makeProject(const ProjectSpec(helper: true)));
      expect(code, 0, reason: rig.err.toString());
      testWifiLoader.forEach((name, source) {
        final path = name.startsWith('shell/wifi/')
            ? '$wifiDir/${name.split('/').last}'
            : '$loaderDir/$name';
        expect(rig.atBuild[path], source, reason: name);
      });
    });

    test('gets the activity and the permissions in the debug manifest only',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final main = File('${project.path}/$mainManifest').readAsStringSync();
      final debug = File('${project.path}/$debugManifest').readAsStringSync();
      final (rig, _) = await build(project);
      final out = rig.atBuild[debugManifest]!;
      expect(out, addWifiLoaderEntries(addLoaderProvider(debug)));
      expect(names(out, 'activity'), contains(connect));
      expect(
          rig.atBuild[mainManifest], isNot(contains('PerchConnectActivity')));
      expect(File('${project.path}/$mainManifest').readAsStringSync(), main);
      expect(File('${project.path}/$debugManifest').readAsStringSync(), debug);
    });

    for (final bad in <String>[
      '../Evil.kt',
      'shell/wifi/../../Evil.kt',
      'shell/Evil.kt',
      'other/wifi/Evil.kt',
      r'shell\wifi\Evil.kt',
      '.hidden.kt',
    ]) {
      test('refuses the loader file name $bad', () async {
        final (_, code) = await build(
          makeProject(const ProjectSpec(helper: true)),
          loader: <String, String>{...testWifiLoader, bad: 'x'},
        );
        expect(code, 1);
      });
    }
  });

  group('a Java-only app', () {
    test('gets only the three Java classes and the provider', () async {
      final project = javaProject();
      final debug = File('${project.path}/$debugManifest').readAsStringSync();
      final (rig, code) = await build(project);
      expect(code, 0, reason: rig.err.toString());
      for (final name in testLoader.keys) {
        expect(rig.atBuild['$loaderDir/$name'], testLoader[name]);
      }
      expect(rig.atBuild['$loaderDir/PerchConnectActivity.kt'], isNull);
      expect(rig.atBuild['$wifiDir/Protocol.kt'], isNull);
      expect(rig.atBuild[debugManifest], addLoaderProvider(debug));
    });
  });

  group('addWifiLoaderEntries', () {
    String base([String? from]) => addLoaderProvider(from);

    test('an exported connect activity for perch://connect links', () {
      final out = addWifiLoaderEntries(base());
      final activity = XmlDocument.parse(out)
          .findAllElements('activity')
          .singleWhere((a) => a.getAttribute('name', namespace: ns) == connect);
      expect(activity.getAttribute('exported', namespace: ns), 'true');
      expect(activity.parentElement!.name.local, 'application');
      final filter = activity.findElements('intent-filter').single;
      List<String?> inFilter(String element) => filter
          .findElements(element)
          .map((e) => e.getAttribute('name', namespace: ns))
          .toList();
      expect(inFilter('action'), <String>['android.intent.action.VIEW']);
      expect(inFilter('category'), <String>[
        'android.intent.category.DEFAULT',
        'android.intent.category.BROWSABLE',
      ]);
      final data = XmlDocument.parse(out).findAllElements('data').single;
      expect(data.getAttribute('scheme', namespace: ns), 'perch');
      expect(data.getAttribute('host', namespace: ns), 'connect');
    });

    test('both permissions, once, and it is idempotent', () {
      final out = addWifiLoaderEntries(base());
      expect(count(out, internet), 1);
      expect(count(out, networkState), 1);
      expect(addWifiLoaderEntries(out), out);
    });

    test('a permission already declared is not repeated', () {
      final out = addWifiLoaderEntries(
        base('<manifest xmlns:android="$ns">\n'
            '    <uses-permission android:name="$internet"/>\n'
            '</manifest>\n'),
      );
      expect(count(out, internet), 1);
      expect(count(out, networkState), 1);
    });

    test('a permission only in a comment is not declared', () {
      final out = addWifiLoaderEntries(
        base('<manifest xmlns:android="$ns">\n'
            '    <!-- <uses-permission android:name="$internet"/> -->\n'
            '</manifest>\n'),
      );
      expect(count(out, internet), 1);
    });
  });

  group('the loader is part of the fingerprint', () {
    test('computeNativeFingerprint records its hash', () {
      final project = makeProject(const ProjectSpec(helper: true));
      NativeFingerprint of(String? hash) => computeNativeFingerprint(
            projectDir: project.path,
            nativePlugins: const <PinnedPlugin>[],
            engineRev12: '371f77202a73',
            recipeVersion: kShellRecipeVersion,
            loaderHash: hash,
          );
      expect(of('abc').sources['loader'], 'abc');
      expect(of('abc').fp8, isNot(of('abd').fp8));
    });

    test('a changed loader file is another build, and says so', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final (rig, _) = await build(project);
      final first = rig.builds.last.arguments
          .singleWhere((a) => a.startsWith('--build-name='));
      await build(
        project,
        into: rig,
        loader: <String, String>{
          ...testWifiLoader,
          'shell/wifi/Protocol.kt': 'package dev.perch.shell.wifi\n// 2\n',
        },
      );
      final second = rig.builds.last.arguments
          .singleWhere((a) => a.startsWith('--build-name='));
      expect(second, isNot(first));
      expect(rig.out.toString(),
          contains('Rebuilding project shell: changed loader'));
    });

    test('a Kotlin-only loader change does not rebuild a Java app', () async {
      final project = javaProject();
      final (rig, _) = await build(project);
      final builds = rig.builds.length;
      await build(
        project,
        into: rig,
        loader: <String, String>{
          ...testWifiLoader,
          'shell/wifi/Protocol.kt': 'package dev.perch.shell.wifi\n// 2\n',
        },
      );
      expect(rig.builds.length, builds);
    });
  });
}
