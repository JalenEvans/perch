import 'dart:io';

import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/project_rig.dart';
import 'support/shell_rig.dart';
import 'support/shell_rig_host.dart';

/// T-708: when a symbolic link cannot be created in the project copy (Windows
/// without Developer Mode, a file system without links), the copy gets what
/// the link points to instead, and the build goes on.
///
/// Seam: `run(linkCreator: void Function(String path, String target))`, the
/// function that creates the link at [path] (inside the copy) pointing at
/// [target] (as the library computed it: relative if it stays inside the
/// project, else absolute). Default: `Link(path).createSync(target)`. When it
/// throws a [FileSystemException] for a link:
/// - a link to a file becomes a regular copy of that file;
/// - a link to a directory becomes a copy of that directory, recursively;
/// - a dangling link, or one that points at the project itself or at a
///   directory that contains it (copying it would never end), is skipped
///   (the project itself is tested here; a parent directory is not, so a
///   wrong implementation cannot copy a whole temp directory);
/// - `err` names the link (its path relative to the project) for every one
///   of these, the exit code is unaffected, and the other links are made as
///   usual.
const String stamp = '.perch-complete';

FileSystemException denied(String path) => refused(path);

void main() {
  late Directory project;
  late ShellRig rig;
  late Directory outside;

  setUp(() async {
    rig = await ShellRig.create();
    project = makeProject(const ProjectSpec(helper: true));
    outside = Directory.systemTemp.createTempSync('perch_link_outside_');
    addTearDown(() => outside.deleteSync(recursive: true));
  });

  Future<int> build({
    required void Function(String path, String target) linkCreator,
  }) =>
      rig.goHost(
        <String>['shell', 'build', '--shell', 'project'],
        projectDir: project.path,
        linkCreator: linkCreator,
      );

  String copy(String relative) => '${copyDirOf(rig, project)}/$relative';

  void alwaysFail(String path, String target) => throw denied(path);

  group('a link that cannot be created', () {
    test('to a file in the project: the file is copied', () async {
      Link('${project.path}/lib/alias.dart').createSync('main.dart');

      expect(await build(linkCreator: alwaysFail), 0,
          reason: rig.err.toString());

      expect(FileSystemEntity.isLinkSync(copy('lib/alias.dart')), isFalse);
      expect(File(copy('lib/alias.dart')).existsSync(), isTrue);
      expect(
        File(copy('lib/alias.dart')).readAsStringSync(),
        File('${project.path}/lib/main.dart').readAsStringSync(),
      );
      expect(rig.err.toString(), contains('lib/alias.dart'));
    }, skip: symlinkSkip);

    test('to a directory in the project: the directory is copied', () async {
      File('${project.path}/assets/real/data.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('shared');
      File('${project.path}/assets/real/deep/more.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('deeper');
      Link('${project.path}/assets/linked').createSync('real');

      expect(await build(linkCreator: alwaysFail), 0);

      expect(FileSystemEntity.isLinkSync(copy('assets/linked')), isFalse);
      expect(File(copy('assets/linked/data.txt')).readAsStringSync(), 'shared');
      expect(
        File(copy('assets/linked/deep/more.txt')).readAsStringSync(),
        'deeper',
      );
      expect(rig.err.toString(), contains('assets/linked'));
    }, skip: symlinkSkip);

    test('to a file outside the project: the file is copied', () async {
      File('${outside.path}/data.txt').writeAsStringSync('from outside');
      Link('${project.path}/assets/outer.txt')
          .createSync('${outside.path}/data.txt');

      expect(await build(linkCreator: alwaysFail), 0);

      expect(FileSystemEntity.isLinkSync(copy('assets/outer.txt')), isFalse);
      expect(
        File(copy('assets/outer.txt')).readAsStringSync(),
        'from outside',
      );
    }, skip: symlinkSkip);

    test('to a directory outside the project: the directory is copied',
        () async {
      File('${outside.path}/shared/a.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('a');
      Link('${project.path}/assets/shared')
          .createSync('${outside.path}/shared');

      expect(await build(linkCreator: alwaysFail), 0);

      expect(File(copy('assets/shared/a.txt')).readAsStringSync(), 'a');
    }, skip: symlinkSkip);

    test('dangling: skipped, and named', () async {
      Link('${project.path}/lib/missing.dart').createSync('not_there.dart');

      expect(await build(linkCreator: alwaysFail), 0);

      expect(
        FileSystemEntity.typeSync(copy('lib/missing.dart'), followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(rig.err.toString(), contains('lib/missing.dart'));
    }, skip: symlinkSkip);

    test('to the project itself: skipped, no endless copy', () async {
      Link('${project.path}/self').createSync('.');

      expect(await build(linkCreator: alwaysFail), 0);

      expect(
        FileSystemEntity.typeSync(copy('self'), followLinks: false),
        FileSystemEntityType.notFound,
      );
      expect(rig.err.toString(), contains('self'));
    }, skip: symlinkSkip);

    test('the build still completes: stamp, apk path, exit 0', () async {
      Link('${project.path}/lib/alias.dart').createSync('main.dart');

      expect(await build(linkCreator: alwaysFail), 0);

      expect(rig.outLines.last, endsWith('app-debug.apk'));
      expect(File('${copyDirOf(rig, project)}/$stamp').existsSync(), isTrue);
    }, skip: symlinkSkip);

    test('only the links that fail are copied, the others stay links',
        () async {
      Link('${project.path}/lib/alias.dart').createSync('main.dart');
      Link('${project.path}/lib/other.dart').createSync('main.dart');

      expect(
        await build(
          linkCreator: (path, target) {
            if (path.endsWith('alias.dart')) throw denied(path);
            Link(path).createSync(target);
          },
        ),
        0,
      );

      expect(FileSystemEntity.isLinkSync(copy('lib/alias.dart')), isFalse);
      expect(File(copy('lib/alias.dart')).existsSync(), isTrue);
      expect(FileSystemEntity.isLinkSync(copy('lib/other.dart')), isTrue);
      expect(rig.err.toString(), contains('lib/alias.dart'));
      expect(rig.err.toString(), isNot(contains('lib/other.dart')));
    }, skip: symlinkSkip);
  });

  group('a link that can be created', () {
    test('goes through the creator, as before', () async {
      Link('${project.path}/lib/alias.dart').createSync('main.dart');
      final made = <List<String>>[];

      expect(
        await build(
          linkCreator: (path, target) {
            made.add(<String>[path, target]);
            Link(path).createSync(target);
          },
        ),
        0,
      );

      expect(made, hasLength(1));
      expect(posix(made.single[0]), endsWith('/lib/alias.dart'));
      expect(posix(made.single[0]), startsWith(posix(copyDirOf(rig, project))));
      expect(made.single[1], 'main.dart',
          reason: 'a link that stays inside the project stays relative');
      expect(FileSystemEntity.isLinkSync(copy('lib/alias.dart')), isTrue);
      expect(Link(copy('lib/alias.dart')).targetSync(), 'main.dart');
      expect(rig.err.toString(), isNot(contains('alias.dart')));
    }, skip: symlinkSkip);

    test('without a creator the real one is used', () async {
      Link('${project.path}/lib/alias.dart').createSync('main.dart');

      expect(
        await rig.goHost(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
        ),
        0,
      );
      expect(FileSystemEntity.isLinkSync(copy('lib/alias.dart')), isTrue);
    }, skip: symlinkSkip);

    test('a project without links never calls it', () async {
      var calls = 0;
      expect(
        await build(
          linkCreator: (path, target) {
            calls++;
            throw denied(path);
          },
        ),
        0,
      );
      expect(calls, 0);
    });
  });
}
