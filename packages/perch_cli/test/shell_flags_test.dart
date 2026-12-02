import 'dart:io';

import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// The new options of `perch shell build` and `perch android ...`:
/// `--project <dir>` (shell build only; default: the injected `projectDir`),
/// `--shell generic|project|auto` (default auto) and
/// `--flavor <name>` matching `^[A-Za-z][A-Za-z0-9_]*$`. On `android` they are
/// options before the subcommand, like `--serial`: `android --shell project
/// --flavor dev install <path>`. Usage errors exit 64 and touch nothing.
void main() {
  group('usage errors on perch shell build', () {
    final bad = <List<String>>[
      <String>['--shell', 'bogus'],
      <String>['--shell', 'Generic'],
      <String>['--shell', 'PROJECT'],
      <String>['--shell', ''],
      <String>['--shell'],
      <String>['--flavor'],
      <String>['--flavor', ''],
      <String>['--flavor', '1dev'],
      <String>['--flavor', '_dev'],
      <String>['--flavor', 'dev-x'],
      <String>['--flavor', 'dev x'],
      <String>['--flavor', 'dev/x'],
      <String>['--flavor', 'dev.x'],
      <String>['--project'],
    ];
    for (final extra in bad) {
      test('shell build ${extra.join(' ')} exits 64', () async {
        final rig = await ShellRig.create();
        final project = makeProject();
        final code = await rig.goProject(
          <String>['shell', 'build', ...extra],
          projectDir: project.path,
        );
        expect(code, 64);
        expect(rig.calls, isEmpty);
        expect(rig.builds, isEmpty);
        expect(rig.err.toString(), isNotEmpty);
        expect(Directory(rig.cacheRoot).existsSync(), isFalse);
      });
    }
  });

  group('usage errors on perch android', () {
    final bad = <List<String>>[
      <String>['--shell', 'bogus'],
      <String>['--shell', 'Project'],
      <String>['--shell'],
      <String>['--flavor', '1dev'],
      <String>['--flavor', 'dev-x'],
      <String>['--flavor', 'dev x'],
      <String>['--flavor', ''],
      <String>['--flavor'],
    ];
    for (final extra in bad) {
      test('android ${extra.join(' ')} install exits 64, nothing runs',
          () async {
        final rig = await ShellRig.create();
        final project = makeProject();
        final bundle = Directory.systemTemp.createTempSync('perch_flags_');
        addTearDown(() => bundle.deleteSync(recursive: true));
        File('${bundle.path}/kernel_blob.bin').writeAsStringSync('k');

        final code = await rig.goProject(
          <String>['android', ...extra, 'install', bundle.path],
          projectDir: project.path,
        );
        expect(code, 64);
        expect(rig.calls, isEmpty);
        expect(rig.builds, isEmpty);
      });
    }

    for (final sub in <List<String>>[
      <String>['ping'],
      <String>['uninstall'],
      <String>['run'],
      <String>['forward', '8100', '8101'],
    ]) {
      test('android --shell bogus ${sub.first} exits 64', () async {
        final rig = await ShellRig.create();
        final project = makeProject();
        final code = await rig.goProject(
          <String>['android', '--shell', 'bogus', ...sub],
          projectDir: project.path,
        );
        expect(code, 64);
        expect(rig.calls, isEmpty);
      });
    }
  });

  group('valid options are accepted', () {
    for (final flavor in <String>['dev', 'Prod2', 'a_b', 'A', 'flavor_1']) {
      test('--flavor $flavor', () async {
        final rig = await ShellRig.create();
        final project = makeProject(const ProjectSpec(flavors: true));
        final code = await rig.goProject(
          <String>['shell', 'build', '--shell', 'generic', '--flavor', flavor],
          projectDir: project.path,
        );
        expect(code, isNot(64));
      });
    }

    for (final shell in <String>['generic', 'project', 'auto']) {
      test('--shell $shell', () async {
        final rig = await ShellRig.create();
        final project = makeProject();
        final code = await rig.goProject(
          <String>['shell', 'build', '--shell', shell],
          projectDir: project.path,
        );
        expect(code, 0);
      });
    }
  });

  group('shell selection for shell build', () {
    bool builtGeneric(ShellRig rig) =>
        rig.builds.any((c) => c.arguments.first == 'create');
    bool builtProject(ShellRig rig, Directory project) =>
        Directory(projectCache(rig, project)).existsSync();

    test('auto picks the generic shell for a trivial project', () async {
      final rig = await ShellRig.create();
      final project = makeProject();
      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(builtGeneric(rig), isTrue);
      expect(builtProject(rig, project), isFalse);
    });

    test('auto picks the project shell when the project needs it', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(builtGeneric(rig), isFalse);
      expect(builtProject(rig, project), isTrue);
      expect(rig.builds, hasLength(1));
      expect(rig.builds.single.arguments.take(2).toList(),
          <String>['build', 'apk']);
    });

    test('no --shell is the same as --shell auto', () async {
      final a = await ShellRig.create();
      final b = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      await a.goProject(<String>['shell', 'build'], projectDir: project.path);
      await b.goProject(
        <String>['shell', 'build', '--shell', 'auto'],
        projectDir: project.path,
      );
      expect(
        a.builds.map((c) => c.arguments.first).toList(),
        b.builds.map((c) => c.arguments.first).toList(),
      );
    });

    test('--shell generic wins over a project that needs the project shell',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'generic'],
          projectDir: project.path,
        ),
        0,
      );
      expect(builtGeneric(rig), isTrue);
      expect(builtProject(rig, project), isFalse);
    });

    test('--shell project builds the project shell for a trivial project',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject();
      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
        ),
        0,
      );
      expect(builtGeneric(rig), isFalse);
      expect(builtProject(rig, project), isTrue);
    });

    test('--project overrides the injected project dir', () async {
      final rig = await ShellRig.create();
      final injected = makeProject();
      final chosen = makeProject(const ProjectSpec(helper: true));

      expect(
        await rig.goProject(
          <String>['shell', 'build', '--project', chosen.path],
          projectDir: injected.path,
        ),
        0,
      );
      expect(builtProject(rig, chosen), isTrue);
      expect(builtProject(rig, injected), isFalse);
      expect(builtGeneric(rig), isFalse);
    });

    test('--project to a missing directory exits 1 naming it', () async {
      final rig = await ShellRig.create();
      final project = makeProject();
      final code = await rig.goProject(
        <String>['shell', 'build', '--project', '/nonexistent/perch/project'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('/nonexistent/perch/project'));
      expect(rig.builds, isEmpty);
    });

    test('--shell project on a project without android/ exits 1', () async {
      final rig = await ShellRig.create();
      final project = makeProject();
      Directory('${project.path}/android').deleteSync(recursive: true);

      final code = await rig.goProject(
        <String>['shell', 'build', '--shell', 'project'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString().toLowerCase(), contains('android'));
      expect(rig.builds, isEmpty);
    });
  });
}
