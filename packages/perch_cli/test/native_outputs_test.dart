import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// One shared set of native build outputs and tool caches that neither the
/// native fingerprint nor the project copy may see. Paths are relative to the
/// project root. Under android/: `.kotlin/`, `.cxx/`, `.gradle/` and `.idea/`
/// anywhere; `captures/`, `build/` and `app/build/` at their usual place;
/// `app/debug/`, `app/profile/` and `app/release/` (output dirs, not the
/// `src/<variant>` source sets); `*.iml` anywhere; and `local.properties` at
/// android/. A table drives both checks, so they cannot drift apart.
const List<String> outputs = <String>[
  'android/.kotlin/sessions/1.salive',
  'android/app/.kotlin/errors/x.log',
  'android/.cxx/Debug/abc/build.ninja',
  'android/app/.cxx/Debug/abc/build.ninja',
  'android/.gradle/8.5/checksums/checksums.lock',
  'android/app/.gradle/x',
  'android/captures/x.hprof',
  'android/build/reports/problems.html',
  'android/app/build/outputs/apk/debug/app-debug.apk',
  'android/app/debug/x86/libapp.so',
  'android/app/profile/arm64/libapp.so',
  'android/app/release/arm64/libapp.so',
  'android/x.iml',
  'android/app/app.iml',
  'android/local.properties',
];

const List<String> sources = <String>[
  'android/app/src/debug/AndroidManifest.xml',
  'android/app/src/profile/AndroidManifest.xml',
  'android/app/src/release/AndroidManifest.xml',
  'android/app/src/main/kotlin/com/example/build/Foo.kt',
  'android/app/src/main/kotlin/com/example/debug/Bar.kt',
  'android/app/src/main/kotlin/com/example/captures/Baz.kt',
  'android/app/local.properties',
  'android/app/debug.keystore',
  'android/app/release-notes.txt',
  'android/app/proguard-rules.pro',
  'android/gradle/wrapper/gradle-wrapper.properties',
  'android/key.properties',
];

void put(Directory dir, String path, String content) {
  File('${dir.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

NativeFingerprint fp(Directory project, ShellRig rig) =>
    fingerprintOf(project, rig);

void main() {
  group('one table, two consumers', () {
    for (final path in outputs) {
      test('$path: excluded from the copy and ignored by the fingerprint',
          () async {
        final rig = await ShellRig.create();
        final project = makeProject(const ProjectSpec(helper: true));
        expect(isExcludedFromProjectCopy(path), isTrue, reason: 'copy');

        final before = fp(project, rig);
        put(project, path, 'build output');
        expect(fp(project, rig).sources['android'], before.sources['android'],
            reason: 'fingerprint');
        expect(fp(project, rig).fp8, before.fp8);
      });
    }

    for (final path in sources) {
      test('$path: copied and part of the fingerprint', () async {
        final rig = await ShellRig.create();
        final project = makeProject(const ProjectSpec(helper: true));
        expect(isExcludedFromProjectCopy(path), isFalse, reason: 'copy');

        final before = fp(project, rig);
        put(project, path, 'a source');
        expect(
          fp(project, rig).sources['android'],
          isNot(before.sources['android']),
          reason: 'fingerprint',
        );
      });
    }

    test('*.iml is excluded anywhere in the project for the copy', () {
      for (final path in <String>[
        'perch_app.iml',
        'lib/x.iml',
        'android/perch_app_android.iml',
        'a/b/c/d.iml',
      ]) {
        expect(isExcludedFromProjectCopy(path), isTrue, reason: path);
      }
      expect(isExcludedFromProjectCopy('lib/x.imlx'), isFalse);
      expect(isExcludedFromProjectCopy('lib/iml'), isFalse);
      expect(isExcludedFromProjectCopy('lib/x.iml.dart'), isFalse);
    });

    test('the kotlin and cxx tool dirs are excluded at any depth', () {
      for (final path in <String>[
        '.kotlin/x',
        'android/.kotlin/x',
        'android/app/.cxx/y',
        'plugins/p/android/.cxx/z',
      ]) {
        expect(isExcludedFromProjectCopy(path), isTrue, reason: path);
      }
    });

    test('src/<variant> source sets are never mistaken for output dirs', () {
      for (final variant in <String>['debug', 'profile', 'release']) {
        expect(
          isExcludedFromProjectCopy('android/app/src/$variant/x'),
          isFalse,
          reason: variant,
        );
        expect(
          isExcludedFromProjectCopy('android/app/$variant/x'),
          isTrue,
          reason: variant,
        );
      }
    });
  });

  group('regression: junk written into the android tree', () {
    const junk = <String>[
      'android/.kotlin/sessions/1.salive',
      'android/app/.cxx/Debug/abc/build.ninja',
      'android/captures/x.hprof',
      'android/app/debug/x86/libapp.so',
      'x.iml',
      'android/x.iml',
    ];

    test('neither the fingerprint nor the copy changes', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final before = fp(project, rig);
      final firstDir = keyDirOf(rig, project);

      for (final path in junk) {
        put(project, path, 'junk');
      }
      final after = fp(project, rig);
      expect(after.fp8, before.fp8);
      expect(changedSources(before, after), isEmpty);
      expect(keyDirOf(rig, project), firstDir);

      late Map<String, Object> atBuild;
      rig.onProjectBuild = (cwd) => atBuild = snapshotTree(Directory(cwd));
      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
          loaderTemplate: testLoader,
        ),
        0,
      );
      for (final path in junk) {
        expect(atBuild.containsKey(path), isFalse, reason: path);
      }
      expect(atBuild.keys.where((p) => p.endsWith('.iml')), isEmpty);
      expect(atBuild.containsKey('android/.kotlin/'), isFalse);
      expect(atBuild.containsKey('android/captures/'), isFalse);
    });

    test('a build, then junk, then another build: still a cache hit', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      Future<int> build() => rig.goProject(
            <String>['shell', 'build', '--shell', 'project'],
            projectDir: project.path,
            loaderTemplate: testLoader,
          );

      expect(await build(), 0);
      final builds = rig.builds.length;
      for (final path in junk) {
        put(project, path, 'junk');
      }
      expect(await build(), 0);
      expect(rig.builds, hasLength(builds));
    });

    test('real sources next to the junk still count', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final before = fp(project, rig);
      for (final path in junk) {
        put(project, path, 'junk');
      }
      put(project, 'android/app/src/main/kotlin/com/example/app/New.kt', 'x');
      expect(
        changedSources(before, fp(project, rig)),
        <String>['android'],
      );
    });
  });
}
