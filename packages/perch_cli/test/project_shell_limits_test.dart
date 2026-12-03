import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// What the project shell cannot do, and how it says so.
///
/// - S1: Play Store deferred components (`FlutterInjector.setInstance`,
///   `FlutterPlayStoreSplitApplication`, `PlayStoreDeferredComponentManager`)
///   conflict with the Perch loader. Seen in android/app/src/** sources
///   (comments and strings masked) or as the manifest application class, the
///   project shell exits 1 BEFORE any copy or build with a message containing
///   "not supported with the project shell" and the matched symbol. Auto still
///   chooses the project shell (it is native code) and then fails clearly.
/// - A project with `resolution: workspace` in pubspec.yaml: exit 1 "pub
///   workspaces aren't supported yet", for both shells, before any work.
/// - Zero activity hits: the error mentions import aliases and typealiases.
const String unsupported = 'not supported with the project shell';

const List<String> symbols = <String>[
  'FlutterInjector.setInstance',
  'FlutterPlayStoreSplitApplication',
  'PlayStoreDeferredComponentManager',
];

Future<int> buildProject(
  ShellRig rig,
  Directory project, {
  List<String> extra = const <String>['--shell', 'project'],
}) {
  return rig.goProject(
    <String>['shell', 'build', ...extra],
    projectDir: project.path,
  );
}

String kt(String name) => 'android/app/src/main/kotlin/com/example/app/$name';

void main() {
  group('Play Store deferred components', () {
    final sources = <String, String Function(String symbol)>{
      'a Kotlin Application': (symbol) =>
          'package com.example.app\n\nimport io.flutter.FlutterInjector\n\n'
          'class App : Application() {\n  override fun onCreate() {\n'
          '    super.onCreate()\n    $symbol(null)\n  }\n}\n',
      'a Java class': (symbol) =>
          'package com.example.app;\nclass Boot { void go() { $symbol(); } }\n',
    };

    for (final symbol in symbols) {
      sources.forEach((label, make) {
        test('$symbol in $label: exit 1 before any copy or build', () async {
          final rig = await ShellRig.create();
          final project = makeProject(
            ProjectSpec(
              helper: true,
              extraFiles: <String, String>{
                if (label.contains('Kotlin'))
                  kt('App.kt'): make(symbol)
                else
                  'android/app/src/main/java/com/example/app/Boot.java':
                      make(symbol),
              },
            ),
          );
          final before = snapshotTree(project);

          final code = await buildProject(rig, project);
          expect(code, 1);
          final message = rig.err.toString();
          expect(message, contains(unsupported));
          expect(message, contains(symbol));
          expect(rig.builds, isEmpty);
          expect(Directory(projectCache(rig, project)).existsSync(), isFalse,
              reason: 'nothing was copied');
          expect(Directory(rig.cacheRoot).existsSync(), isFalse);
          expectSameTree(before, snapshotTree(project));
        });
      });
    }

    test('in another source set (debug) it still counts', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        ProjectSpec(
          helper: true,
          extraFiles: <String, String>{
            'android/app/src/debug/kotlin/com/example/app/Dbg.kt':
                'class Dbg { fun f() { FlutterInjector.setInstance(null) } }\n',
          },
        ),
      );

      expect(await buildProject(rig, project), 1);
      expect(rig.err.toString(), contains(unsupported));
      expect(rig.err.toString(), contains('FlutterInjector.setInstance'));
    });

    test('as the manifest application class', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(
          helper: true,
          applicationName:
              'io.flutter.embedding.android.FlutterPlayStoreSplitApplication',
        ),
      );

      expect(await buildProject(rig, project), 1);
      expect(rig.err.toString(), contains(unsupported));
      expect(rig.err.toString(), contains('FlutterPlayStoreSplitApplication'));
      expect(rig.builds, isEmpty);
    });

    test('auto chooses the project shell for it, then fails clearly', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        ProjectSpec(
          helper: true,
          extraFiles: <String, String>{
            kt('App.kt'): 'class App { fun f() { '
                'FlutterInjector.setInstance(null) } }\n',
          },
        ),
      );
      expect(chooseShell(project.path).kind, ShellKind.project);

      final code = await buildProject(rig, project, extra: const <String>[]);
      expect(code, 1);
      expect(rig.err.toString(), contains(unsupported));
      expect(rig.builds, isEmpty);
      expect(
        rig.builds.any((c) => c.arguments.first == 'create'),
        isFalse,
        reason: 'it did not quietly fall back to the generic shell',
      );
    });

    test('a manifest class chosen by auto also fails clearly', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(
          applicationName:
              'io.flutter.embedding.android.FlutterPlayStoreSplitApplication',
        ),
      );
      expect(chooseShell(project.path).kind, ShellKind.project);

      expect(await buildProject(rig, project, extra: const <String>[]), 1);
      expect(rig.err.toString(), contains(unsupported));
    });

    test('--shell generic is not affected', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        ProjectSpec(
          helper: true,
          extraFiles: <String, String>{
            kt('App.kt'): 'class App { fun f() { '
                'FlutterInjector.setInstance(null) } }\n',
          },
        ),
      );

      expect(
        await buildProject(rig, project,
            extra: const <String>['--shell', 'generic']),
        0,
      );
    });

    group('masked sources: comments and strings never count', () {
      final decoys = <String, String>{
        'line comment': '// FlutterInjector.setInstance(x)\nclass A\n',
        'block comment': '/* FlutterPlayStoreSplitApplication */\nclass A\n',
        'doc comment':
            '/** uses PlayStoreDeferredComponentManager */\nclass A\n',
        'string literal': 'val s = "FlutterInjector.setInstance"\n',
        'raw string': 'val s = """\nPlayStoreDeferredComponentManager\n"""\n',
        'trailing comment': 'class A // FlutterPlayStoreSplitApplication\n',
      };
      decoys.forEach((label, source) {
        test(label, () async {
          final rig = await ShellRig.create();
          final project = makeProject(
            ProjectSpec(
              helper: true,
              extraFiles: <String, String>{kt('Decoy.kt'): source},
            ),
          );

          expect(await buildProject(rig, project), 0);
        });
      });

      test('an XML comment in the manifest does not count', () async {
        final rig = await ShellRig.create();
        final project = makeProject(
          const ProjectSpec(
            helper: true,
            manifestExtras:
                '<!-- io.flutter.embedding.android.FlutterPlayStoreSplitApplication -->\n    ',
          ),
        );

        expect(await buildProject(rig, project), 0);
      });

      test('Dart sources and similar names do not count', () async {
        final rig = await ShellRig.create();
        final project = makeProject(
          ProjectSpec(
            helper: true,
            extraFiles: <String, String>{
              'lib/notes.dart': '// FlutterInjector.setInstance\n',
              kt('Other.kt'): 'class Other { fun f() { '
                  'FlutterInjector.instance() } }\n',
            },
          ),
        );

        expect(await buildProject(rig, project), 0);
      });
    });

    test('chooseShell flags the symbols as native sources (project)', () {
      final project = makeProject(
        ProjectSpec(
          extraFiles: <String, String>{
            kt('App.kt'):
                'class App { fun f() { PlayStoreDeferredComponentManager() } }\n',
          },
        ),
      );
      expect(chooseShell(project.path).kind, ShellKind.project);
    });
  });

  group('pub workspaces', () {
    const message = "pub workspaces aren't supported yet";

    for (final shell in <String>['generic', 'project', 'auto']) {
      test('shell build --shell $shell: exit 1 before any work', () async {
        final rig = await ShellRig.create();
        final project = makeProject(
          const ProjectSpec(pubspecExtra: 'resolution: workspace\n'),
        );
        final before = snapshotTree(project);

        final code = await rig.goProject(
          <String>['shell', 'build', '--shell', shell],
          projectDir: project.path,
        );
        expect(code, 1);
        expect(rig.err.toString(), contains(message));
        expect(rig.builds, isEmpty);
        expect(rig.calls, isEmpty);
        expect(Directory(rig.cacheRoot).existsSync(), isFalse);
        expectSameTree(before, snapshotTree(project));
      });
    }

    test('android install, either shell: exit 1, no adb call', () async {
      for (final shell in <String>['generic', 'project']) {
        final rig = await ShellRig.create();
        final project = makeProject(
          const ProjectSpec(
            helper: true,
            pubspecExtra: 'resolution: workspace\n',
          ),
        );
        final bundle = Directory.systemTemp.createTempSync('perch_ws_');
        addTearDown(() => bundle.deleteSync(recursive: true));
        File('${bundle.path}/kernel_blob.bin').writeAsStringSync('k');

        final code = await rig.goProject(
          <String>['android', '--shell', shell, 'install', bundle.path],
          projectDir: project.path,
        );
        expect(code, 1, reason: shell);
        expect(rig.err.toString(), contains(message), reason: shell);
        expect(rig.calls, isEmpty, reason: shell);
      }
    });

    for (final line in <String>[
      'resolution: workspace',
      'resolution:   workspace',
      'resolution: "workspace"',
      "resolution: 'workspace'",
      'resolution: workspace # member of the root',
    ]) {
      test('"$line" is detected', () async {
        final rig = await ShellRig.create();
        final project = makeProject(ProjectSpec(pubspecExtra: '$line\n'));
        expect(
          await rig.goProject(
            <String>['shell', 'build'],
            projectDir: project.path,
          ),
          1,
        );
        expect(rig.err.toString(), contains(message));
      });
    }

    for (final line in <String>[
      '# resolution: workspace',
      'description: "resolution: workspace"',
      'resolution: external',
      'workspace:\n  - packages/a',
    ]) {
      test('"${line.replaceAll('\n', r'\n')}" is not a workspace member',
          () async {
        final rig = await ShellRig.create();
        final project = makeProject(ProjectSpec(pubspecExtra: '$line\n'));
        final code = await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        );
        expect(rig.err.toString(), isNot(contains(message)));
        expect(code, 0);
      });
    }
  });

  group('the zero-hit rewrite error', () {
    test('mentions import aliases and typealiases', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/${kt('MainActivity.kt')}').writeAsStringSync(
        'package com.example.app\n'
        'import io.flutter.embedding.android.FlutterActivity as FA\n'
        'typealias Base = FA\n'
        'class MainActivity : Base()\n',
      );

      expect(await buildProject(rig, project), 1);
      final message = rig.err.toString();
      expect(message, contains('FlutterActivity'));
      expect(message.toLowerCase(), contains('import alias'));
      expect(message.toLowerCase(), contains('typealias'));
      expect(rig.builds, isEmpty);
    });
  });

  group('project copy: symbolic links', () {
    test('a relative link inside the project stays relative', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      Link('${project.path}/lib/alias.dart').createSync('main.dart');
      final copy = copyDirOf(rig, project);

      expect(await buildProject(rig, project), 0);
      final link = Link('$copy/lib/alias.dart');
      expect(link.existsSync(), isTrue);
      expect(link.targetSync(), 'main.dart');
    });

    test(
        'a relative link out of the project is written absolute, resolved '
        'against the original', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final outside = Directory.systemTemp.createTempSync('perch_shared_');
      addTearDown(() => outside.deleteSync(recursive: true));
      File('${outside.path}/data.txt').writeAsStringSync('shared');
      // <project>/assets/shared -> ../../<outside name>
      Link('${project.path}/assets/shared')
          .createSync('../../${outside.path.split('/').last}');
      final copy = copyDirOf(rig, project);

      expect(await buildProject(rig, project), 0);
      final target = Link('$copy/assets/shared').targetSync();
      expect(target.startsWith('/'), isTrue, reason: 'absolute: $target');
      expect(
        Directory(target).resolveSymbolicLinksSync(),
        outside.resolveSymbolicLinksSync(),
      );
      expect(File('$copy/assets/shared/data.txt').readAsStringSync(), 'shared');
    });

    test('an absolute link is kept as it is', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final outside = Directory.systemTemp.createTempSync('perch_abs_');
      addTearDown(() => outside.deleteSync(recursive: true));
      Link('${project.path}/assets/abs').createSync(outside.path);
      final copy = copyDirOf(rig, project);

      expect(await buildProject(rig, project), 0);
      expect(Link('$copy/assets/abs').targetSync(), outside.path);
    });

    test('a dangling relative link inside the project is copied as a link',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      Link('${project.path}/lib/missing.dart').createSync('not_there.dart');
      final copy = copyDirOf(rig, project);

      expect(await buildProject(rig, project), 0);
      expect(Link('$copy/lib/missing.dart').targetSync(), 'not_there.dart');
    });

    test('a link to a directory inside the project is a link, not a copy',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      Link('${project.path}/lib_alias').createSync('lib');
      final copy = copyDirOf(rig, project);

      expect(await buildProject(rig, project), 0);
      expect(FileSystemEntity.isLinkSync('$copy/lib_alias'), isTrue);
      expect(Link('$copy/lib_alias').targetSync(), 'lib');
    });

    test('the original project is untouched', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      Link('${project.path}/lib/alias.dart').createSync('main.dart');
      final before = snapshotTree(project);

      expect(await buildProject(rig, project), 0);
      expectSameTree(before, snapshotTree(project));
    });
  }, skip: symlinkSkip);

  group('project copy: the cache inside the project', () {
    test('a cache root inside the project is not copied into itself', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      rig.cacheRootOverride = '${project.path}/.perch_cache';
      late Map<String, Object> atBuild;
      rig.onProjectBuild = (cwd) => atBuild = snapshotTree(Directory(cwd));

      expect(await buildProject(rig, project), 0);
      expect(
        atBuild.keys.where((p) => p.contains('perch_cache')),
        isEmpty,
        reason: 'no recursion into the cache',
      );
      expect(atBuild.containsKey('lib/main.dart'), isTrue);
    });

    test('a second build with the cache inside the project is a cache hit',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      rig.cacheRootOverride = '${project.path}/.perch_cache';

      expect(await buildProject(rig, project), 0);
      final builds = rig.builds.length;
      expect(await buildProject(rig, project), 0);
      expect(rig.builds, hasLength(builds));
    });

    test('compared by resolved paths: the project reached through a symlink',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final alias = '${rig.tmp.path}/project_alias';
      Link(alias).createSync(project.path);
      // The cache is named through the real path, the project through the
      // alias: only resolved paths show that one is inside the other.
      rig.cacheRootOverride = '${project.path}/.perch_cache';
      late Map<String, Object> atBuild;
      rig.onProjectBuild = (cwd) => atBuild = snapshotTree(Directory(cwd));

      final code = await rig.goProject(
        <String>['shell', 'build', '--shell', 'project'],
        projectDir: alias,
      );
      expect(code, 0);
      expect(atBuild.keys.where((p) => p.contains('perch_cache')), isEmpty);
    });

    test('and the other way round: the cache named through a symlink',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final alias = '${rig.tmp.path}/project_alias';
      Link(alias).createSync(project.path);
      rig.cacheRootOverride = '$alias/.perch_cache';
      late Map<String, Object> atBuild;
      rig.onProjectBuild = (cwd) => atBuild = snapshotTree(Directory(cwd));

      expect(await buildProject(rig, project), 0);
      expect(atBuild.keys.where((p) => p.contains('perch_cache')), isEmpty);
    });

    test(
        'the copy directory itself is skipped even without the cache root '
        'being a prefix', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      rig.cacheRootOverride = '${project.path}/deep/er/cache';
      late Map<String, Object> atBuild;
      rig.onProjectBuild = (cwd) => atBuild = snapshotTree(Directory(cwd));

      expect(await buildProject(rig, project), 0);
      expect(atBuild.keys.where((p) => p.startsWith('deep/er/cache')), isEmpty);
    });
  });
}
