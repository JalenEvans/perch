import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// M6 A (the M5 nits).
///
/// - J1: the "Skipping <...>" warning is printed only when a build really
///   runs: a cache hit stays silent.
/// - J2: `@null` and `@empty` are not project references; `@+id/..` and
///   `?attr/..` are.
/// - J3: the deferred-components refusal reads "a custom Flutter loader
///   set-up (deferred components or FlutterInjector.setInstance)" and
///   suggests `--shell generic`.
const String ns = 'http://schemas.android.com/apk/res/android';

String meta(String value) =>
    '<meta-data android:name="my.key" android:value="$value"/>';

String manifestWith(String children) => '<manifest xmlns:android="$ns">\n'
    '<application>\n$children</application>\n</manifest>\n';

List<String?> metaNames(String manifest) => XmlDocument.parse(manifest)
    .findAllElements('meta-data')
    .map((e) => e.getAttribute('android:name'))
    .toList();

const String mapsResource = '<meta-data '
    'android:name="com.google.android.geo.API_KEY" '
    'android:value="@string/maps_key"/>';

void main() {
  group('J1: the skip warning follows the build', () {
    String key(Directory project) => shellBuildKey(
          shellTemplate,
          manifestAdditions: manifestAdditions(
            File('${project.path}/android/app/src/main/AndroidManifest.xml')
                .readAsStringSync(),
          ),
        );

    test('a cache hit is silent, the build that made it was not', () async {
      final project = makeProject(ProjectSpec(applicationExtras: mapsResource));
      final rig = await ShellRig.create();
      rig.buildKey = key(project);
      final args = <String>['shell', 'build', '--shell', 'generic'];

      expect(await rig.goProject(args, projectDir: project.path), 0);
      expect('Skipping'.allMatches(rig.err.toString()), hasLength(1));
      final builds = rig.builds.length;

      rig.err.clear();
      expect(await rig.goProject(args, projectDir: project.path), 0);
      expect(rig.builds, hasLength(builds), reason: 'second run is a hit');
      expect(rig.err.toString(), isNot(contains('Skipping')));
    });

    test('a pre-built cache is silent from the first run', () async {
      final project = makeProject(ProjectSpec(applicationExtras: mapsResource));
      final rig = await ShellRig.create();
      rig.buildKey = key(project);
      rig.putApk();

      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'generic'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds, isEmpty);
      expect(rig.err.toString(), isNot(contains('Skipping')));
    });

    test('a failed build still warned (the build ran)', () async {
      final project = makeProject(ProjectSpec(applicationExtras: mapsResource));
      final rig = await ShellRig.create();
      rig.buildKey = key(project);
      rig.buildExit = 1;

      await rig.goProject(
        <String>['shell', 'build', '--shell', 'generic'],
        projectDir: project.path,
      );
      expect(rig.err.toString(), contains('Skipping'));
    });
  });

  group('J2: @null and @empty are not project references', () {
    for (final value in <String>['@null', '@empty']) {
      test('$value: the generic shell is fine', () {
        final project =
            makeProject(ProjectSpec(applicationExtras: meta(value)));
        expect(chooseShell(project.path).kind, ShellKind.generic);
      });

      test('$value is merged, not skipped', () {
        final merged = mergeProjectManifest(
          shellManifest: fixtureText('manifests/shell.AndroidManifest.xml'),
          projectManifest: manifestWith(meta(value)),
        );
        expect(metaNames(merged), contains('my.key'));
        expect(manifestAdditions(manifestWith(meta(value))), isNotEmpty);
      });

      test('$value builds generic without a warning', () async {
        final project =
            makeProject(ProjectSpec(applicationExtras: meta(value)));
        final rig = await ShellRig.create();
        rig.buildKey = shellBuildKey(
          shellTemplate,
          manifestAdditions: manifestAdditions(
            File('${project.path}/android/app/src/main/AndroidManifest.xml')
                .readAsStringSync(),
          ),
        );
        expect(
          await rig.goProject(
            <String>['shell', 'build', '--shell', 'generic'],
            projectDir: project.path,
          ),
          0,
        );
        expect(rig.err.toString(), isNot(contains('Skipping')));
      });
    }

    for (final value in <String>[
      '@+id/thing',
      '?attr/colorPrimary',
      '@string/x',
      '@nullable',
    ]) {
      test('$value still needs the project shell', () {
        final project =
            makeProject(ProjectSpec(applicationExtras: meta(value)));
        final choice = chooseShell(project.path);
        expect(choice.kind, ShellKind.project);
        expect(choice.reasons, <ShellReason>[ShellReason.manifestResources]);
      });
    }

    for (final value in <String>['@+id/thing', '?attr/colorPrimary']) {
      test('$value is skipped by the merge', () {
        final merged = mergeProjectManifest(
          shellManifest: fixtureText('manifests/shell.AndroidManifest.xml'),
          projectManifest: manifestWith(meta(value)),
        );
        expect(metaNames(merged), isNot(contains('my.key')));
      });
    }
  });

  group('J3: the refusal message', () {
    const phrase = 'a custom Flutter loader set-up '
        '(deferred components or FlutterInjector.setInstance)';

    for (final symbol in <String>[
      'FlutterInjector.setInstance',
      'PlayStoreDeferredComponentManager',
    ]) {
      test('$symbol: the new wording and the generic hint', () async {
        final rig = await ShellRig.create();
        final project = makeProject(
          ProjectSpec(
            helper: true,
            extraFiles: <String, String>{
              'android/app/src/debug/kotlin/com/example/app/Dbg.kt':
                  'class Dbg { fun f() { $symbol(null) } }\n',
            },
          ),
        );
        expect(
          await rig.goProject(
            <String>['shell', 'build', '--shell', 'project'],
            projectDir: project.path,
          ),
          1,
        );
        final err = rig.err.toString();
        expect(err, contains(phrase));
        expect(err, contains('--shell generic'));
        expect(err, contains(symbol));
        expect(rig.builds, isEmpty);
      });
    }

    test('as the manifest application class too', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(
          helper: true,
          applicationName:
              'io.flutter.embedding.android.FlutterPlayStoreSplitApplication',
        ),
      );
      await rig.goProject(
        <String>['shell', 'build', '--shell', 'project'],
        projectDir: project.path,
      );
      expect(rig.err.toString(), contains(phrase));
      expect(rig.err.toString(), contains('--shell generic'));
    });
  });
}
