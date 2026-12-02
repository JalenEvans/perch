import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// The project shell is the project's OWN debug app, so everything that used
/// `dev.perch.shell` uses the project's package instead:
///
/// - package = `resolveApplicationId(android/app/build.gradle(.kts), manifest,
///   flavor)`, activity = `<package>/<resolveLauncherActivity(manifest,
///   namespace)>` (e.g. `com.example.app/com.example.app.MainActivity`);
/// - version names look like `<ver>-perch-<rev12>-p<fp8>`
///   (`parseProjectBuildId`);
/// - matching shell: dumpsys, then the kernel flow against that package. No
///   `cat`/`pm clear` of a project id and no project id write;
/// - not installed, an older perch project build, or any other installed app
///   (a normal `flutter run` debug build): build (or use the cache) and
///   `adb install -r -d <apk>` (keeps the app's data), then the kernel flow
///   stamped with the NEW version name;
/// - only an install that fails with INSTALL_FAILED_UPDATE_INCOMPATIBLE: exit
///   1 and tell the user to run `adb uninstall <package>`. The CLI never calls
///   `adb uninstall`.
const String pkg = 'com.example.app';
const String component = 'com.example.app/com.example.app.MainActivity';
const int hostPid = 777;

String dumpFor(String versionName) => fixtureText('dumpsys/installed.txt')
    .replaceFirst('versionName=0.1.0', 'versionName=$versionName');

String get missingDump => fixtureText('dumpsys/missing.txt');

Directory bundle({bool withKernel = true}) {
  final dir = Directory.systemTemp.createTempSync('perch_pinstall_');
  addTearDown(() => dir.deleteSync(recursive: true));
  if (withKernel) File('${dir.path}/kernel_blob.bin').writeAsStringSync('k');
  File('${dir.path}/vm_snapshot_data').writeAsStringSync('vm');
  return dir;
}

List<String> adb(List<String> args, {String? serial}) =>
    adbArgs(args, serial: serial);

List<String> dumpsysCall(String package, {String? serial}) => adb(
      <String>['shell', 'dumpsys', 'package', package],
      serial: serial,
    );

List<String> runAsCall(String package, List<String> command,
        {String? serial}) =>
    adb(<String>['shell', 'run-as', package, ...command], serial: serial);

/// The kernel flow against [package], stamped with [versionName].
List<List<String>> kernelFlow(
  Directory dir,
  String package,
  String versionName, {
  String? serial,
}) {
  final staging = stagingPath(hostPid);
  return <List<String>>[
    adb(<String>['push', '${dir.path}/kernel_blob.bin', staging],
        serial: serial),
    adb(<String>['shell', 'chmod', 'a+r', staging], serial: serial),
    runAsCall(package, <String>['mkdir', '-p', 'files/perch'], serial: serial),
    runAsCall(package, <String>['cp', staging, kAppKernelPath], serial: serial),
    adb(<String>['shell', 'rm', '-f', staging], serial: serial),
    runAsCall(
      package,
      <String>['sh', '-c', "'echo $versionName > files/perch/kernel.shell'"],
      serial: serial,
    ),
  ];
}

ProcessResult? Function(Call) answers(
  String dump, {
  ProcessResult? Function(Call)? other,
}) {
  return (call) {
    if (call.arguments.contains('dumpsys')) return ok(dump);
    return other == null ? null : other(call);
  };
}

bool anyCallHas(ShellRig rig, bool Function(List<String>) test) =>
    rig.runnerArgs.any(test);

bool isAdbUninstall(List<String> args) =>
    args.contains('uninstall') && !args.contains('run-as');

bool touchesProjectId(List<String> args) =>
    args.contains('pm') || args.join(' ').contains('files/perch/project');

void main() {
  group('a matching project shell', () {
    test('only the kernel flow runs, against the project package', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final name = projectBuildName(probe, project);
      final rig = await ShellRig.create(handler: answers(dumpFor(name)));
      final dir = bundle();

      final code = await rig.goProject(
        <String>['android', '--shell', 'project', 'install', dir.path],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(pkg),
        ...kernelFlow(dir, pkg, name),
      ]);
      expect(rig.builds, isEmpty);
    });

    test('no pm clear and no project id for the project shell', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final rig = await ShellRig.create(
        handler: answers(dumpFor(projectBuildName(probe, project))),
      );
      final dir = bundle();

      await rig.goProject(
        <String>['android', '--shell', 'project', 'install', dir.path],
        projectDir: project.path,
      );
      expect(anyCallHas(rig, touchesProjectId), isFalse);
      expect(anyCallHas(rig, (a) => a.contains('dev.perch.shell')), isFalse);
    });

    test('the assets go to the project package too', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final name = projectBuildName(probe, project);
      final rig = await ShellRig.create(handler: answers(dumpFor(name)));
      final dir = bundle();
      File('${dir.path}/AssetManifest.json').writeAsStringSync('{}');

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      final staging = '/data/local/tmp/perch_assets_$hostPid';
      expect(
        rig.runnerArgs,
        contains(
          equals(runAsCall(pkg, <String>[
            'sh',
            '-c',
            "'rm -rf files/perch/res && mkdir -p files/perch/res/assets && "
                "cp -r $staging files/perch/res/assets/flutter_assets'",
          ])),
        ),
      );
      expect(anyCallHas(rig, (a) => a.contains('dev.perch.shell')), isFalse);
    });

    test('--serial prefixes every call', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final name = projectBuildName(probe, project);
      final rig = await ShellRig.create(handler: answers(dumpFor(name)));
      final dir = bundle();

      await rig.goProject(
        <String>[
          'android',
          '--serial',
          'emu-1',
          '--shell',
          'project',
          'install',
          dir.path,
        ],
        projectDir: project.path,
      );
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(pkg, serial: 'emu-1'),
        ...kernelFlow(dir, pkg, name, serial: 'emu-1'),
      ]);
    });

    test('a missing kernel_blob.bin still fails before any adb call', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create();
      final dir = bundle(withKernel: false);

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.calls, isEmpty);
    });
  });

  group('replacing or adding the project shell', () {
    test('not installed: build, adb install -r -d, then the kernel flow',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(missingDump));
      final name = projectBuildName(rig, project);
      final dir = bundle();

      final code = await rig.goProject(
        <String>['android', '--shell', 'project', 'install', dir.path],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(rig.builds, hasLength(1));
      final apk = projectApkOf(rig, project);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(pkg),
        <String>['install', '-r', '-d', apk],
        ...kernelFlow(dir, pkg, name),
      ]);
      expect(anyCallHas(rig, isAdbUninstall), isFalse);
    });

    test('an install-triggered project build claims the flutter lock',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(missingDump));
      final dir = bundle();

      await rig.goProject(
        <String>['android', '--shell', 'project', 'install', dir.path],
        projectDir: project.path,
      );
      expect(rig.builds.single.environment?['FLUTTER_ALREADY_LOCKED'], 'true');
    });

    test('a cached project build is not built again', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(missingDump));
      putProjectBuild(rig, project);
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds, isEmpty);
      expect(rig.runnerArgs[1], <String>[
        'install',
        '-r',
        '-d',
        projectApkOf(rig, project),
      ]);
    });

    test('an older perch project build: adb install -r -d, no uninstall',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final old = '3.50.0-perch-371f77202a73-pdeadbeef';
      final rig = await ShellRig.create(handler: answers(dumpFor(old)));
      putProjectBuild(rig, project);
      final dir = bundle();
      final name = projectBuildName(probe, project);

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(pkg),
        <String>['install', '-r', '-d', projectApkOf(rig, project)],
        ...kernelFlow(dir, pkg, name),
      ]);
      expect(anyCallHas(rig, isAdbUninstall), isFalse);
    });

    test('another engine revision counts as older too', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final fp = fingerprintOf(project, probe).fp8;
      final rig = await ShellRig.create(
        handler: answers(dumpFor('3.50.0-perch-aaaaaaaaaaaa-p$fp')),
      );
      putProjectBuild(rig, project);
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(
        rig.runnerArgs[1].take(3).toList(),
        <String>['install', '-r', '-d'],
      );
    });

    test('the stamp holds the NEW version name after a replacement', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(
        handler: answers(dumpFor('3.50.0-perch-371f77202a73-pdeadbeef')),
      );
      putProjectBuild(rig, project);
      final dir = bundle();
      final name = projectBuildName(rig, project);

      await rig.goProject(
        <String>['android', '--shell', 'project', 'install', dir.path],
        projectDir: project.path,
      );
      expect(
        rig.runnerArgs.last,
        runAsCall(pkg, <String>[
          'sh',
          '-c',
          "'echo $name > files/perch/kernel.shell'",
        ]),
      );
      expect(rig.runnerArgs.last.join(' '), isNot(contains('deadbeef')));
    });

    test('no pm clear, no project id, nothing for dev.perch.shell', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(missingDump));
      final dir = bundle();

      await rig.goProject(
        <String>['android', '--shell', 'project', 'install', dir.path],
        projectDir: project.path,
      );
      expect(anyCallHas(rig, touchesProjectId), isFalse);
      expect(anyCallHas(rig, (a) => a.contains('dev.perch.shell')), isFalse);
    });

    test('a failing project build: exit 1, nothing installed or pushed',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(missingDump));
      rig.buildExit = 1;
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.runnerArgs, <List<String>>[dumpsysCall(pkg)]);
    });

    test('a failing adb install: exit 1, no kernel push', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(
        handler: answers(
          missingDump,
          other: (call) => call.arguments.contains('-r') ? failed() : null,
        ),
      );
      putProjectBuild(rig, project);
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.runnerArgs, hasLength(2));
      expect(anyCallHas(rig, isAdbUninstall), isFalse);
      expect(rig.err.toString(), isNotEmpty);
    });
  });

  group('replacing a foreign app keeps its data, and never uninstalls', () {
    // An installed app that is not a perch project build (a normal
    // `flutter run` debug build, say) is replaced in place with
    // `adb install -r -d <apk>`, which keeps its data. Only an install that
    // fails with INSTALL_FAILED_UPDATE_INCOMPATIBLE ends in exit 1 and the
    // `adb uninstall <package>` instructions. The CLI never uninstalls.
    final foreignVersions = <String, String>{
      "the user's own release": '1.0.0',
      "a build number": '2.3.1+7',
      'a generic perch shell build': '3.50.0-perch-371f77202a73-t1873bc5b',
      'the old name without a hash': '3.50.0-perch-371f77202a73',
    };
    foreignVersions.forEach((label, version) {
      test('$label ($version): adb install -r -d, then the kernel flow',
          () async {
        final project = makeProject(const ProjectSpec(helper: true));
        final rig = await ShellRig.create(handler: answers(dumpFor(version)));
        putProjectBuild(rig, project);
        final dir = bundle();
        final name = projectBuildName(rig, project);

        final code = await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        );
        expect(code, 0);
        expect(rig.runnerArgs, <List<String>>[
          dumpsysCall(pkg),
          <String>['install', '-r', '-d', projectApkOf(rig, project)],
          ...kernelFlow(dir, pkg, name),
        ]);
        expect(anyCallHas(rig, isAdbUninstall), isFalse);
        expect(rig.err.toString(), isEmpty);
      });
    });

    test(
        'a foreign app gets the project build built first when none is '
        'cached', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(dumpFor('1.0.0')));
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds, hasLength(1));
      expect(
          rig.runnerArgs[1].take(3).toList(), <String>['install', '-r', '-d']);
    });

    for (final where in <String>['stderr', 'stdout']) {
      test('INSTALL_FAILED_UPDATE_INCOMPATIBLE on $where', () async {
        final project = makeProject(const ProjectSpec(helper: true));
        const message = 'Failure [INSTALL_FAILED_UPDATE_INCOMPATIBLE: '
            'Existing package com.example.app signatures do not match]';
        final rig = await ShellRig.create(
          handler: answers(
            missingDump,
            other: (call) => call.arguments.contains('-r')
                ? ProcessResult(
                    0,
                    1,
                    where == 'stdout' ? message : '',
                    where == 'stderr' ? message : '',
                  )
                : null,
          ),
        );
        putProjectBuild(rig, project);
        final dir = bundle();

        final code = await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        );
        expect(code, 1);
        expect(rig.err.toString(), contains('adb uninstall $pkg'));
        expect(anyCallHas(rig, isAdbUninstall), isFalse);
        expect(rig.runnerArgs, hasLength(2), reason: 'no kernel push');
      });
    }

    test('--no-auto-shell on an older perch build says how to fix it',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(
        handler: answers(dumpFor('3.50.0-perch-371f77202a73-pdeadbeef')),
      );
      final dir = bundle();

      final code = await rig.goProject(
        <String>[
          'android',
          '--shell',
          'project',
          'install',
          dir.path,
          '--no-auto-shell',
        ],
        projectDir: project.path,
      );
      expect(code, 1);
      final message = rig.err.toString();
      expect(message, contains('perch shell build --shell project'));
      expect(message, contains('adb install -r -d'));
      expect(message, contains(projectApkOf(rig, project)));
      expect(rig.runnerArgs, <List<String>>[dumpsysCall(pkg)]);
      expect(rig.builds, isEmpty);
    });

    test('--no-auto-shell on a foreign app says how to replace it', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(handler: answers(dumpFor('1.0.0')));
      final dir = bundle();

      final code = await rig.goProject(
        <String>[
          'android',
          '--shell',
          'project',
          'install',
          dir.path,
          '--no-auto-shell',
        ],
        projectDir: project.path,
      );
      expect(code, 1);
      final message = rig.err.toString();
      expect(message, contains('perch shell build --shell project'));
      expect(message, contains('adb install -r -d'));
      expect(message, contains(projectApkOf(rig, project)));
      expect(rig.runnerArgs, <List<String>>[dumpsysCall(pkg)]);
      expect(anyCallHas(rig, isAdbUninstall), isFalse);
    });

    test('--no-auto-shell with a matching shell installs the kernel as usual',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final name = projectBuildName(probe, project);
      final rig = await ShellRig.create(handler: answers(dumpFor(name)));
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>[
            'android',
            '--shell',
            'project',
            'install',
            dir.path,
            '--no-auto-shell',
          ],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(pkg),
        ...kernelFlow(dir, pkg, name),
      ]);
    });
  });

  group('flavors and shell selection on install', () {
    test('a flavor changes package, apk and version name', () async {
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );
      final probe = await ShellRig.create();
      const devPackage = 'com.example.app.dev';
      final name = projectBuildName(probe, project, flavor: 'dev');
      final rig = await ShellRig.create(handler: answers(missingDump));
      putProjectBuild(rig, project, flavor: 'dev');
      final dir = bundle();

      final code = await rig.goProject(
        <String>[
          'android',
          '--shell',
          'project',
          '--flavor',
          'dev',
          'install',
          dir.path,
        ],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(devPackage),
        <String>[
          'install',
          '-r',
          '-d',
          projectApkOf(rig, project, flavor: 'dev'),
        ],
        ...kernelFlow(dir, devPackage, name),
      ]);
      expect(projectApkOf(rig, project, flavor: 'dev'),
          endsWith('app-dev-debug.apk'));
    });

    test('auto picks the project shell for a project that needs it', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final name = projectBuildName(probe, project);
      final rig = await ShellRig.create(handler: answers(dumpFor(name)));
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs.first, dumpsysCall(pkg));
    });

    test('auto picks the generic shell for a trivial project', () async {
      final project = makeProject();
      final probe = await ShellRig.create();
      final key = buildKey8;
      final dump = dumpFor('3.50.0-perch-371f77202a73-t$key');
      final rig = await ShellRig.create(handler: answers(dump));
      final dir = bundle();
      expect(probe, isNotNull);

      expect(
        await rig.goProject(
          <String>['android', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs.first, dumpsysCall('dev.perch.shell'));
    });

    test(
        '--shell generic forces the generic shell on a project that needs '
        'more', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final dump = dumpFor('3.50.0-perch-371f77202a73-t$buildKey8');
      final rig = await ShellRig.create(handler: answers(dump));
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'generic', 'install', dir.path],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs.first, dumpsysCall('dev.perch.shell'));
    });
  });

  group('unresolvable package or launcher', () {
    test('a dynamic applicationId: exit 1 naming applicationId', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final gradle = File('${project.path}/android/app/build.gradle.kts');
      gradle.writeAsStringSync(
        gradle
            .readAsStringSync()
            .replaceAll('applicationId = "com.example.app"',
                'applicationId = System.getenv("APP_ID")')
            .replaceAll('namespace = "com.example.app"', ''),
      );
      final rig = await ShellRig.create(handler: answers(missingDump));
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.err.toString(), contains('applicationId'));
      expect(rig.calls, isEmpty);
    });

    test('no launcher activity: exit 1 naming the launcher', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/main/AndroidManifest.xml')
          .writeAsStringSync(
        '<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
        '<application><activity android:name=".MainActivity"/></application>'
        '</manifest>',
      );
      final rig = await ShellRig.create(handler: answers(missingDump));
      final dir = bundle();

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'install', dir.path],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.err.toString().toLowerCase(), contains('launcher'));
      expect(rig.calls, isEmpty);
    });
  });

  group('parseProjectBuildId', () {
    test('parses <ver>-perch-<rev12>-p<fp8>', () {
      final id = parseProjectBuildId('3.50.0-perch-371f77202a73-p0a1b2c3d');
      expect(id, isNotNull);
      expect(id!.flutterVersion, '3.50.0');
      expect(id.engineRev12, '371f77202a73');
      expect(id.fingerprint, '0a1b2c3d');
    });

    test('pre-release and hotfix versions too', () {
      expect(
        parseProjectBuildId('3.39.0-1.0.pre-123-perch-371f77202a73-p00000001')!
            .flutterVersion,
        '3.39.0-1.0.pre-123',
      );
      expect(
        parseProjectBuildId('3.38.1+hotfix.2.pre-5-perch-371f77202a73-p1')
            ?.flutterVersion,
        isNull,
        reason: 'the fingerprint must be 8 hex characters',
      );
    });

    for (final bad in <String>[
      '',
      '1.0.0',
      '3.50.0-perch-371f77202a73',
      '3.50.0-perch-371f77202a73-t1873bc5b',
      '3.50.0-perch-371f77202a73-p1873bc5',
      '3.50.0-perch-371f77202a73-p1873bc5bc',
      '3.50.0-perch-371f77202a73-pzzzzzzzz',
      '3.50.0-perch-371f77202a7-p1873bc5b',
      '-perch-371f77202a73-p1873bc5b',
    ]) {
      test('rejects "$bad"', () {
        expect(parseProjectBuildId(bad), isNull);
      });
    }

    test('a generic shell name is not a project build, and the reverse', () {
      expect(parseShellBuildId('3.50.0-perch-371f77202a73-p1873bc5b'), isNull);
      expect(
          parseProjectBuildId('3.50.0-perch-371f77202a73-t1873bc5b'), isNull);
    });
  });

  group('run, uninstall, forward and ping with the project shell', () {
    final runArgs = <String>['android', '--shell', 'project'];

    test('run uses the project package and its launcher activity', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final probe = await ShellRig.create();
      final dump = dumpFor(projectBuildName(probe, project));
      var pidofCalls = 0;
      final starts = <List<String>>[];
      final rig = await ShellRig.create(
        handler: (call) {
          if (call.arguments.contains('dumpsys')) return ok(dump);
          if (call.arguments.contains('pidof')) {
            return ok(pidofCalls++ == 0 ? '' : '4321\n');
          }
          return null;
        },
      );

      await rig.goProject(
        <String>[...runArgs, 'run'],
        projectDir: project.path,
        starter: (String executable, List<String> arguments) async {
          starts.add(<String>[executable, ...arguments]);
          return QuietProcess();
        },
        terminate: Future<void>.value(),
      );
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(pkg),
        <String>['shell', 'pidof', pkg],
        <String>['shell', 'am', 'force-stop', pkg],
        <String>['shell', 'am', 'start', '-W', '-n', component],
        <String>['shell', 'pidof', pkg],
      ]);
      expect(starts.single, <String>[
        'adb',
        'logcat',
        '--pid=4321',
        '-v',
        'brief',
      ]);
    });

    test('run with a flavor uses the flavor package', () async {
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );
      final probe = await ShellRig.create();
      final dump = dumpFor(projectBuildName(probe, project, flavor: 'dev'));
      var pidofCalls = 0;
      final rig = await ShellRig.create(
        handler: (call) {
          if (call.arguments.contains('dumpsys')) return ok(dump);
          if (call.arguments.contains('pidof')) {
            return ok(pidofCalls++ == 0 ? '' : '4321\n');
          }
          return null;
        },
      );

      await rig.goProject(
        <String>[...runArgs, '--flavor', 'dev', 'run'],
        projectDir: project.path,
        starter: (String executable, List<String> arguments) async =>
            QuietProcess(),
        terminate: Future<void>.value(),
      );
      expect(rig.runnerArgs[0], dumpsysCall('com.example.app.dev'));
      expect(rig.runnerArgs[2], <String>[
        'shell',
        'am',
        'force-stop',
        'com.example.app.dev',
      ]);
      expect(rig.runnerArgs[3], <String>[
        'shell',
        'am',
        'start',
        '-W',
        '-n',
        'com.example.app.dev/com.example.app.MainActivity',
      ]);
    });

    test('run without a launcher activity: exit 1, no adb call', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/main/AndroidManifest.xml')
          .writeAsStringSync(
        '<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
        '<application/></manifest>',
      );
      final rig = await ShellRig.create();

      final code = await rig.goProject(
        <String>[...runArgs, 'run'],
        projectDir: project.path,
        starter: (String executable, List<String> arguments) async =>
            QuietProcess(),
        terminate: Future<void>.value(),
      );
      expect(code, 1);
      expect(rig.err.toString().toLowerCase(), contains('launcher'));
      expect(rig.calls, isEmpty);
    });

    test('uninstall removes files in the project package, never the app',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(
        handler: (call) => call.arguments.contains('pm')
            ? ok('package:/data/app/~~x/$pkg-y/base.apk\n')
            : null,
      );

      expect(
        await rig.goProject(
          <String>[...runArgs, 'uninstall'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[
        <String>['shell', 'pm', 'path', pkg],
        runAsCall(pkg, <String>['rm', '-f', kAppKernelPath]),
        runAsCall(pkg, <String>[
          'rm',
          '-rf',
          'files/perch/res',
          'files/perch/kernel.shell',
        ]),
      ]);
      expect(anyCallHas(rig, isAdbUninstall), isFalse);
    });

    test('uninstall without --shell project still targets dev.perch.shell',
        () async {
      final project = makeProject();
      final rig = await ShellRig.create();

      await rig.goProject(
        <String>['android', 'uninstall'],
        projectDir: project.path,
      );
      expect(rig.runnerArgs.first.contains('dev.perch.shell'), isTrue);
    });

    test('forward and ping accept the options and behave as before', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final rig = await ShellRig.create(
        handler: (call) => call.arguments.contains('devices')
            ? ok('List of devices attached\nemu-1\tdevice\n\n')
            : null,
      );

      expect(
        await rig.goProject(
          <String>[...runArgs, '--flavor', 'dev', 'ping'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[
        <String>['devices'],
      ]);

      final forward = await ShellRig.create();
      expect(
        await forward.goProject(
          <String>[...runArgs, 'forward', '8100', '8101'],
          projectDir: project.path,
          terminate: Future<void>.value(),
        ),
        0,
      );
      expect(forward.runnerArgs.first, <String>[
        'forward',
        'tcp:8100',
        'tcp:8101',
      ]);
    });
  });
}
