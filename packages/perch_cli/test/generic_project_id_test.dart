import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// App-data isolation for the GENERIC shell, which many projects share:
/// install reads the project id left on the device (`run-as dev.perch.shell
/// cat files/perch/project`). When it is present and differs from
/// `projectId(projectDir)`, `adb shell pm clear dev.perch.shell` runs before
/// the kernel push. After the kernel flow (push, chmod, mkdir, cp, rm, stamp)
/// the id is written with `run-as ... sh -c "'echo <id> > files/perch/
/// project'"`. A missing file (no output, or `cat` failing) means no clear.
const String pkg = 'dev.perch.shell';
const int hostPid = 777;

String get matchingDump => fixtureText('dumpsys/installed.txt').replaceFirst(
    'versionName=0.1.0', 'versionName=3.50.0-perch-371f77202a73-t$buildKey8');

List<String> adb(List<String> args, {String? serial}) =>
    adbArgs(args, serial: serial);

List<String> dumpsysCall({String? serial}) => adb(
      <String>['shell', 'dumpsys', 'package', pkg],
      serial: serial,
    );

List<String> catCall({String? serial}) => adb(
      <String>['shell', 'run-as', pkg, 'cat', 'files/perch/project'],
      serial: serial,
    );

List<String> clearCall({String? serial}) =>
    adb(<String>['shell', 'pm', 'clear', pkg], serial: serial);

List<String> idWriteCall(String id, {String? serial}) => adb(
      <String>[
        'shell',
        'run-as',
        pkg,
        'sh',
        '-c',
        "'echo $id > files/perch/project'",
      ],
      serial: serial,
    );

/// push, chmod, mkdir, cp, rm, stamp: the kernel flow without the id.
List<List<String>> kernelFlow(Directory dir, {String? serial}) {
  final staging = stagingPath(hostPid);
  const name = '3.50.0-perch-371f77202a73-t$buildKey8';
  return <List<String>>[
    adb(<String>['push', '${dir.path}/kernel_blob.bin', staging],
        serial: serial),
    adb(<String>['shell', 'chmod', 'a+r', staging], serial: serial),
    adb(
      <String>['shell', 'run-as', pkg, 'mkdir', '-p', 'files/perch'],
      serial: serial,
    ),
    adb(
      <String>['shell', 'run-as', pkg, 'cp', staging, kAppKernelPath],
      serial: serial,
    ),
    adb(<String>['shell', 'rm', '-f', staging], serial: serial),
    adb(
      <String>[
        'shell',
        'run-as',
        pkg,
        'sh',
        '-c',
        "'echo $name > files/perch/kernel.shell'",
      ],
      serial: serial,
    ),
  ];
}

Directory bundle() {
  final dir = Directory.systemTemp.createTempSync('perch_pid_');
  addTearDown(() => dir.deleteSync(recursive: true));
  File('${dir.path}/kernel_blob.bin').writeAsStringSync('k');
  return dir;
}

/// A rig whose installed shell matches and whose device holds [onDevice] as
/// the project id (null: no such file).
Future<ShellRig> rigWith({
  String? onDevice,
  ProcessResult Function()? catResult,
  ProcessResult? Function(Call)? other,
}) {
  return ShellRig.create(
    handler: (call) {
      if (call.arguments.contains('dumpsys')) return ok(matchingDump);
      if (call.arguments.contains('cat')) {
        if (catResult != null) return catResult();
        return onDevice == null
            ? failed(1, 'cat: files/perch/project: No such file or directory')
            : ok(onDevice);
      }
      return other == null ? null : other(call);
    },
  );
}

Future<int> install(
  ShellRig rig,
  Directory project,
  Directory bundle, {
  List<String> before = const <String>[],
}) {
  return rig.goProject(
    <String>['android', ...before, 'install', bundle.path],
    projectDir: project.path,
  );
}

void main() {
  group('the project id on the device', () {
    test('the same project: no clear, the id is written again', () async {
      final project = makeProject();
      final id = projectId(project.path);
      final rig = await rigWith(onDevice: '$id\n');
      final dir = bundle();

      expect(await install(rig, project, dir), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        catCall(),
        ...kernelFlow(dir),
        idWriteCall(id),
      ]);
    });

    test('another project: pm clear before the kernel push', () async {
      final project = makeProject();
      final id = projectId(project.path);
      final rig = await rigWith(onDevice: 'deadbeef\n');
      final dir = bundle();

      expect(await install(rig, project, dir), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        catCall(),
        clearCall(),
        ...kernelFlow(dir),
        idWriteCall(id),
      ]);
    });

    test('a missing file: no clear, the id is written', () async {
      final project = makeProject();
      final id = projectId(project.path);
      final rig = await rigWith();
      final dir = bundle();

      expect(await install(rig, project, dir), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        catCall(),
        ...kernelFlow(dir),
        idWriteCall(id),
      ]);
    });

    for (final output in <String>['', '\n', '  \r\n']) {
      test(
          'an empty file ("${output.replaceAll('\n', r'\n').replaceAll('\r', r'\r')}") '
          'counts as missing', () async {
        final project = makeProject();
        final rig = await rigWith(onDevice: output);
        final dir = bundle();

        expect(await install(rig, project, dir), 0);
        expect(rig.runnerArgs.any((a) => a.contains('clear')), isFalse);
      });
    }

    for (final suffix in <String>['\n', '\r\n', '  \n', '']) {
      test('the stored id is trimmed (suffix ${suffix.codeUnits})', () async {
        final project = makeProject();
        final id = projectId(project.path);
        final rig = await rigWith(onDevice: '$id$suffix');
        final dir = bundle();

        expect(await install(rig, project, dir), 0);
        expect(rig.runnerArgs.any((a) => a.contains('clear')), isFalse);
      });
    }

    test('the comparison is exact: a different case counts as another project',
        () async {
      // An id made only of numbers equals its upper-case form, so pick a
      // project whose id has a letter (98% of random paths do).
      var project = makeProject();
      for (var i = 0; i < 100; i++) {
        if (projectId(project.path) != projectId(project.path).toUpperCase()) {
          break;
        }
        project = makeProject();
      }
      final id = projectId(project.path);
      expect(id, isNot(id.toUpperCase()), reason: 'the fixture has a letter');
      final rig = await rigWith(onDevice: id.toUpperCase());
      final dir = bundle();

      expect(await install(rig, project, dir), 0);
      expect(rig.runnerArgs, contains(equals(clearCall())));
    });

    test('the id comes from the injected project dir, not the cwd', () async {
      final a = makeProject();
      final b = makeProject();
      final rig = await rigWith(onDevice: projectId(a.path));
      final dir = bundle();

      expect(await install(rig, b, dir), 0);
      expect(rig.runnerArgs, contains(equals(clearCall())),
          reason: 'the device holds project a, we install b');
      expect(rig.runnerArgs.last, idWriteCall(projectId(b.path)));
    });

    test('a trailing slash on the project dir is the same project', () async {
      final project = makeProject();
      final rig = await rigWith(onDevice: projectId(project.path));
      final dir = bundle();

      final code = await rig.goProject(
        <String>['android', 'install', dir.path],
        projectDir: '${project.path}/',
      );
      expect(code, 0);
      expect(rig.runnerArgs.any((a) => a.contains('clear')), isFalse);
    });

    test('--serial prefixes cat, pm clear and the id write', () async {
      final project = makeProject();
      final id = projectId(project.path);
      final rig = await rigWith(onDevice: 'deadbeef');
      final dir = bundle();

      expect(
        await install(
          rig,
          project,
          dir,
          before: <String>['--serial', 'emu-1'],
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(serial: 'emu-1'),
        catCall(serial: 'emu-1'),
        clearCall(serial: 'emu-1'),
        ...kernelFlow(dir, serial: 'emu-1'),
        idWriteCall(id, serial: 'emu-1'),
      ]);
    });
  });

  group('failures around the project id', () {
    test('pm clear fails: exit 1, nothing is pushed', () async {
      final project = makeProject();
      final rig = await rigWith(
        onDevice: 'deadbeef',
        other: (call) => call.arguments.contains('clear') ? failed() : null,
      );
      final dir = bundle();

      expect(await install(rig, project, dir), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        catCall(),
        clearCall(),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failed id write: exit 1 and no asset calls', () async {
      final project = makeProject();
      final id = projectId(project.path);
      final rig = await rigWith(
        onDevice: id,
        other: (call) =>
            call.arguments.join(' ').contains('files/perch/project')
                ? failed()
                : null,
      );
      final dir = bundle();
      File('${dir.path}/AssetManifest.json').writeAsStringSync('{}');

      expect(await install(rig, project, dir), 1);
      expect(
        rig.runnerArgs.expand((a) => a).join(' '),
        isNot(contains('perch_assets')),
      );
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failed kernel flow writes no id', () async {
      final project = makeProject();
      final rig = await rigWith(
        onDevice: projectId(project.path),
        other: (call) => call.arguments.contains('chmod') ? failed() : null,
      );
      final dir = bundle();

      expect(await install(rig, project, dir), 1);
      expect(
        rig.runnerArgs.any((a) =>
            a.join(' ').contains('files/perch/project') && !a.contains('cat')),
        isFalse,
      );
    });

    test('the id is written before the assets', () async {
      final project = makeProject();
      final id = projectId(project.path);
      final rig = await rigWith(onDevice: id);
      final dir = bundle();
      File('${dir.path}/AssetManifest.json').writeAsStringSync('{}');

      expect(await install(rig, project, dir), 0);
      final wanted = idWriteCall(id).join('\u0000');
      final at = rig.runnerArgs.indexWhere((a) => a.join('\u0000') == wanted);
      final firstAsset = rig.runnerArgs
          .indexWhere((a) => a.join(' ').contains('perch_assets'));
      expect(at, isNonNegative);
      expect(firstAsset, greaterThan(at));
    });

    test(
        'a replaced shell starts from a clean device: cat comes after '
        'install -r', () async {
      final project = makeProject();
      final stale = fixtureText('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) {
          if (call.arguments.contains('dumpsys')) return ok(stale);
          if (call.arguments.contains('cat')) return failed();
          return null;
        },
      );
      rig.putApk();
      final dir = bundle();

      expect(await install(rig, project, dir), 0);
      expect(rig.runnerArgs[1], <String>['uninstall', pkg]);
      expect(rig.runnerArgs[2], <String>['install', rig.apkPath]);
      expect(rig.runnerArgs[3], catCall());
    });

    test('--no-auto-shell mismatch exits before reading the id', () async {
      final project = makeProject();
      final stale = fixtureText('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(stale) : null,
      );
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', 'install', dir.path, '--no-auto-shell'],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.runnerArgs, <List<String>>[dumpsysCall()]);
    });
  });
}
