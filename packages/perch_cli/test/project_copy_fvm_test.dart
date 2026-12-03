import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// `.fvm` (FVM's per-project SDK cache and link) is left out of the project
/// copy, like the other top-level tool directories: it can hold a whole
/// Flutter SDK. Anchored at the project root: a `.fvm` deeper in the tree is
/// an ordinary name. `.fvmrc` (a small config file) is not excluded.
void main() {
  group('isExcludedFromProjectCopy and .fvm', () {
    test('the directory and everything under it at the root', () {
      for (final path in <String>[
        '.fvm',
        '.fvm/',
        '.fvm/flutter_sdk',
        '.fvm/fvm_config.json',
        '.fvm/versions/3.50.0/bin/flutter',
        '.fvm/flutter_sdk/packages/flutter/lib/src/widgets.dart',
      ]) {
        expect(isExcludedFromProjectCopy(path), isTrue, reason: path);
      }
    });

    test('anchored: not deeper in the tree', () {
      for (final path in <String>[
        'lib/.fvm',
        'lib/.fvm/x.dart',
        'android/.fvm/y',
        'packages/p/.fvm/z',
        'some/nested/.fvm/versions/x',
      ]) {
        expect(isExcludedFromProjectCopy(path), isFalse, reason: path);
      }
    });

    test('lookalikes are ordinary names', () {
      for (final path in <String>[
        '.fvmrc',
        '.fvm_notes',
        '.fvm.md',
        'fvm',
        'fvm/x',
        '.fvmx/y',
        'lib/fvm.dart',
      ]) {
        expect(isExcludedFromProjectCopy(path), isFalse, reason: path);
      }
    });

    test('the existing exclusions are unchanged', () {
      for (final path in <String>['build', '.dart_tool', '.git', 'ios']) {
        expect(isExcludedFromProjectCopy(path), isTrue, reason: path);
      }
      expect(isExcludedFromProjectCopy('lib/main.dart'), isFalse);
    });
  });

  group('the project copy', () {
    Future<(ShellRig, Directory)> build(Map<String, String> extra) async {
      final rig = await ShellRig.create();
      final project = makeProject(
        ProjectSpec(helper: true, extraFiles: extra),
      );
      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
        ),
        0,
        reason: rig.err.toString(),
      );
      return (rig, project);
    }

    test('has no .fvm, but keeps .fvmrc and a nested .fvm', () async {
      final (rig, project) = await build(<String, String>{
        '.fvm/fvm_config.json': '{"flutterSdkVersion": "3.50.0"}',
        '.fvm/versions/3.50.0/bin/flutter': '#!/bin/sh\n',
        '.fvmrc': '{"flutter": "3.50.0"}',
        'lib/.fvm/note.txt': 'ordinary',
        'android/.fvm/other.txt': 'ordinary',
      });
      final copy = copyDirOf(rig, project);

      expect(Directory('$copy/.fvm').existsSync(), isFalse);
      expect(File('$copy/.fvmrc').existsSync(), isTrue);
      expect(File('$copy/lib/.fvm/note.txt').existsSync(), isTrue);
      expect(File('$copy/android/.fvm/other.txt').existsSync(), isTrue);
    });

    test('the original .fvm is untouched', () async {
      final (_, project) = await build(<String, String>{
        '.fvm/versions/3.50.0/bin/flutter': '#!/bin/sh\n',
      });
      expect(
        File('${project.path}/.fvm/versions/3.50.0/bin/flutter')
            .readAsStringSync(),
        '#!/bin/sh\n',
      );
    });

    test('a .fvm/flutter_sdk link is not recreated in the copy', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      Directory('${project.path}/.fvm/versions/3.50.0').createSync(
        recursive: true,
      );
      Link('${project.path}/.fvm/flutter_sdk').createSync('versions/3.50.0');

      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
        ),
        0,
      );
      expect(
        FileSystemEntity.typeSync(
          '${copyDirOf(rig, project)}/.fvm',
          followLinks: false,
        ),
        FileSystemEntityType.notFound,
      );
    }, skip: symlinkSkip);

    test('the build key does not depend on .fvm', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final before = copyDirOf(rig, project);
      File('${project.path}/.fvm/versions/3.50.0/bin/flutter')
        ..createSync(recursive: true)
        ..writeAsStringSync('a whole SDK');
      expect(copyDirOf(rig, project), before);
    });
  });
}
