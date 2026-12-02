import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// Two guards for how the Flutter tool drives the hooks.
///
/// 1. Flutter calls `uninstall` before EVERY install. When the package is not
///    installed (a fresh project shell) there is nothing to clean up:
///    `perch android uninstall` first runs `adb shell pm path <pkg>` (exit 0
///    with `package:` output = installed) and, when it is not installed,
///    exits 0 silently without any run-as call. A run-as failure whose stderr
///    says "unknown package" is success too (a race).
/// 2. Flutter calls `runDebug` even when the install failed, so `perch
///    android run` first checks `dumpsys package <pkg>`: the shell must be a
///    perch build for the project's engine (generic: `parseShellBuildId`,
///    project: `parseProjectBuildId`), else exit 1 with
///    "The Perch shell for this project isn't installed or is out of date; see
///    the install error above" and NO am start / logcat. The generic build key
///    and the project's native fingerprint are not compared. When the SDK
///    can't be found, the engine comparison is skipped but a perch build is
///    still required.
const String generic = 'dev.perch.shell';
const String pkg = 'com.example.app';
const String component = 'com.example.app/com.example.app.MainActivity';

const String outOfDate =
    "The Perch shell for this project isn't installed or is out of date";

String dumpFor(String versionName) => fixtureText('dumpsys/installed.txt')
    .replaceFirst('versionName=0.1.0', 'versionName=$versionName');

String get missingDump => fixtureText('dumpsys/missing.txt');

List<String> dumpsysCall(String package, {String? serial}) => adbArgs(
      <String>['shell', 'dumpsys', 'package', package],
      serial: serial,
    );

List<String> pmPathCall(String package, {String? serial}) =>
    adbArgs(<String>['shell', 'pm', 'path', package], serial: serial);

bool isPmPath(Call call) =>
    call.arguments.contains('pm') && call.arguments.contains('path');

ProcessResult installedApp(String package) =>
    ok('package:/data/app/~~x/$package-y/base.apk\n');

/// A run of `perch android [options] run` against [dump].
class RunResult {
  RunResult(this.rig, this.code, this.starts);
  final ShellRig rig;
  final int code;
  final List<List<String>> starts;
}

Future<RunResult> runWith(
  String dump, {
  List<String> options = const <String>[],
  Directory? project,
  bool sdkKnown = true,
  TestSdk sdk = sdk3500,
}) async {
  var pidofCalls = 0;
  final starts = <List<String>>[];
  final rig = await ShellRig.create(
    sdk: sdk,
    handler: (call) {
      if (call.executable == 'which') return failed();
      if (call.arguments.contains('dumpsys')) return ok(dump);
      if (call.arguments.contains('pidof')) {
        return ok(pidofCalls++ == 0 ? '' : '4321\n');
      }
      return null;
    },
  );
  final dir = project ?? makeProject();
  final code = await rig.goProject(
    <String>['android', ...options, 'run'],
    projectDir: dir.path,
    env: sdkKnown ? rig.environment() : <String, String>{'HOME': rig.home},
    starter: (String executable, List<String> arguments) async {
      starts.add(<String>[executable, ...arguments]);
      return QuietProcess();
    },
    terminate: Future<void>.value(),
  );
  return RunResult(rig, code, starts);
}

/// The runner calls without the SDK lookup.
List<List<String>> adbCalls(ShellRig rig) => rig.calls
    .where((c) => c.executable != 'which')
    .map((c) => c.arguments)
    .toList();

void expectRefused(RunResult r, String package, {String? serial}) {
  expect(r.code, 1);
  final message = r.rig.err.toString();
  expect(message, contains(outOfDate));
  expect(message, contains('see the install error above'));
  expect(adbCalls(r.rig), <List<String>>[dumpsysCall(package, serial: serial)],
      reason: 'only the check ran: no pidof, force-stop or am start');
  expect(r.starts, isEmpty, reason: 'no logcat');
  expect(r.rig.out.toString(), isEmpty);
}

void main() {
  group('uninstall of a package that is not installed', () {
    test('generic shell: silent exit 0, only pm path ran', () async {
      final rig = await ShellRig.create(
        handler: (call) => isPmPath(call) ? failed(1, '') : null,
      );
      final project = makeProject();

      expect(
        await rig.goProject(
          <String>['android', 'uninstall'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[pmPathCall(generic)]);
      expect(rig.err.toString(), isEmpty);
      expect(rig.out.toString(), isEmpty);
    });

    test('project shell: silent exit 0, only pm path <package> ran', () async {
      final rig = await ShellRig.create(
        handler: (call) => isPmPath(call) ? failed(1, '') : null,
      );
      final project = makeProject(const ProjectSpec(helper: true));

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'uninstall'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[pmPathCall(pkg)]);
      expect(rig.err.toString(), isEmpty);
    });

    test('project shell with a flavor checks the flavor package', () async {
      final rig = await ShellRig.create(
        handler: (call) => isPmPath(call) ? failed(1, '') : null,
      );
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );

      expect(
        await rig.goProject(
          <String>[
            'android',
            '--shell',
            'project',
            '--flavor',
            'dev',
            'uninstall',
          ],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[pmPathCall('com.example.app.dev')]);
    });

    test('--serial prefixes pm path', () async {
      final rig = await ShellRig.create(
        handler: (call) => isPmPath(call) ? failed(1, '') : null,
      );
      final project = makeProject();

      expect(
        await rig.goProject(
          <String>['android', '--serial', 'emu-1', 'uninstall'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, <List<String>>[
        pmPathCall(generic, serial: 'emu-1'),
      ]);
    });
  });

  group('uninstall of an installed package', () {
    test('project shell: pm path, then the two run-as removals', () async {
      final rig = await ShellRig.create(
        handler: (call) => isPmPath(call) ? installedApp(pkg) : null,
      );
      final project = makeProject(const ProjectSpec(helper: true));

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'uninstall'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.runnerArgs, hasLength(3));
      expect(rig.runnerArgs.first, pmPathCall(pkg));
      expect(rig.runnerArgs[1].sublist(0, 4),
          <String>['shell', 'run-as', pkg, 'rm']);
    });

    test('"unknown package" from run-as is success for the project shell too',
        () async {
      final rig = await ShellRig.create(
        handler: (call) {
          if (isPmPath(call)) return installedApp(pkg);
          if (call.arguments.contains('run-as')) {
            return failed(1, 'run-as: unknown package: $pkg');
          }
          return null;
        },
      );
      final project = makeProject(const ProjectSpec(helper: true));

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'uninstall'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.err.toString(), isEmpty);
    });

    test('a different run-as failure still exits 1', () async {
      final rig = await ShellRig.create(
        handler: (call) {
          if (isPmPath(call)) return installedApp(pkg);
          if (call.arguments.contains('run-as')) {
            return failed(1, 'run-as: package not debuggable: $pkg');
          }
          return null;
        },
      );
      final project = makeProject(const ProjectSpec(helper: true));

      expect(
        await rig.goProject(
          <String>['android', '--shell', 'project', 'uninstall'],
          projectDir: project.path,
        ),
        1,
      );
      expect(rig.err.toString(), isNotEmpty);
    });
  });

  group('generic run checks the installed shell first', () {
    const good = '3.50.0-perch-371f77202a73-t$buildKey8';

    test('a matching shell: dumpsys, then the usual run sequence', () async {
      final r = await runWith(dumpFor(good));
      expect(adbCalls(r.rig), <List<String>>[
        dumpsysCall(generic),
        <String>['shell', 'pidof', generic],
        <String>['shell', 'am', 'force-stop', generic],
        <String>['shell', 'am', 'start', '-W', '-n', kShellActivity],
        <String>['shell', 'pidof', generic],
      ]);
      expect(r.starts, hasLength(1));
      expect(r.rig.err.toString(), isEmpty);
    });

    test('--serial prefixes the check', () async {
      final r = await runWith(dumpFor(good), options: <String>[
        '--serial',
        'emu-1',
      ]);
      expect(adbCalls(r.rig).first, dumpsysCall(generic, serial: 'emu-1'));
    });

    test(
        'a different template hash (same engine) is accepted: the key is '
        'not compared', () async {
      final r = await runWith(
        dumpFor('3.50.0-perch-371f77202a73-t00000000'),
      );
      expect(r.code, isNot(1));
      expect(r.starts, hasLength(1));
    });

    test('a different Flutter version string (same engine) is accepted',
        () async {
      final r = await runWith(
        dumpFor('3.99.9-perch-371f77202a73-t$buildKey8'),
      );
      expect(r.starts, hasLength(1));
    });

    test('the package is missing: exit 1, nothing launched', () async {
      expectRefused(await runWith(missingDump), generic);
    });

    final refused = <String, String>{
      "the user's own release": '1.0.0',
      'the pre-M3 shell version name': '0.1.0',
      'a perch name without a build key': '3.50.0-perch-371f77202a73',
      'a perch project build (-p)': '3.50.0-perch-371f77202a73-pdeadbeef',
      'a build for another engine': '3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      'an empty version name': '',
    };
    refused.forEach((label, version) {
      test('$label ("$version") is refused', () async {
        final dump = version.isEmpty
            ? fixtureText('dumpsys/installed.txt')
                .replaceFirst('versionName=0.1.0', 'versionName=')
            : dumpFor(version);
        expectRefused(await runWith(dump), generic);
      });
    });

    group('when the Flutter SDK cannot be found', () {
      test('any perch shell build is accepted (no engine comparison)',
          () async {
        final r = await runWith(
          dumpFor('3.50.0-perch-aaaaaaaaaaaa-t$buildKey8'),
          sdkKnown: false,
        );
        expect(r.starts, hasLength(1));
        expect(r.rig.err.toString(), isEmpty);
      });

      test('a non-perch app is still refused', () async {
        expectRefused(
          await runWith(dumpFor('1.0.0'), sdkKnown: false),
          generic,
        );
      });

      test('a missing package is still refused', () async {
        expectRefused(await runWith(missingDump, sdkKnown: false), generic);
      });
    });
  });

  group('project run checks the installed app first', () {
    Future<String> good(Directory project, {String? flavor}) async {
      final probe = await ShellRig.create();
      return projectBuildName(probe, project, flavor: flavor);
    }

    test('a matching project build: dumpsys, then the usual sequence',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final r = await runWith(
        dumpFor(await good(project)),
        options: <String>['--shell', 'project'],
        project: project,
      );
      expect(adbCalls(r.rig), <List<String>>[
        dumpsysCall(pkg),
        <String>['shell', 'pidof', pkg],
        <String>['shell', 'am', 'force-stop', pkg],
        <String>['shell', 'am', 'start', '-W', '-n', component],
        <String>['shell', 'pidof', pkg],
      ]);
      expect(r.starts, hasLength(1));
    });

    test('the native fingerprint is not compared: any -p<8 hex> is accepted',
        () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final r = await runWith(
        dumpFor('3.50.0-perch-371f77202a73-pdeadbeef'),
        options: <String>['--shell', 'project'],
        project: project,
      );
      expect(r.starts, hasLength(1));
    });

    test('a flavor checks the flavor package', () async {
      final project = makeProject(
        const ProjectSpec(helper: true, flavors: true),
      );
      final r = await runWith(
        dumpFor(await good(project, flavor: 'dev')),
        options: <String>['--shell', 'project', '--flavor', 'dev'],
        project: project,
      );
      expect(adbCalls(r.rig).first, dumpsysCall('com.example.app.dev'));
      expect(r.starts, hasLength(1));
    });

    test('--serial prefixes the check', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final r = await runWith(
        dumpFor(await good(project)),
        options: <String>['--serial', 'emu-1', '--shell', 'project'],
        project: project,
      );
      expect(adbCalls(r.rig).first, dumpsysCall(pkg, serial: 'emu-1'));
    });

    test('the package is missing: exit 1, nothing launched', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      expectRefused(
        await runWith(
          missingDump,
          options: <String>['--shell', 'project'],
          project: project,
        ),
        pkg,
      );
    });

    final refused = <String, String>{
      "the user's own release": '1.0.0',
      'a generic perch shell build (-t)':
          '3.50.0-perch-371f77202a73-t$buildKey8',
      'a perch name without a key': '3.50.0-perch-371f77202a73',
      'a project build for another engine':
          '3.50.0-perch-aaaaaaaaaaaa-pdeadbeef',
      'a short fingerprint': '3.50.0-perch-371f77202a73-pdeadbee',
    };
    refused.forEach((label, version) {
      test('$label ("$version") is refused', () async {
        final project = makeProject(const ProjectSpec(helper: true));
        expectRefused(
          await runWith(
            dumpFor(version),
            options: <String>['--shell', 'project'],
            project: project,
          ),
          pkg,
        );
      });
    });

    group('when the Flutter SDK cannot be found', () {
      test('any perch project build is accepted', () async {
        final project = makeProject(const ProjectSpec(helper: true));
        final r = await runWith(
          dumpFor('3.50.0-perch-aaaaaaaaaaaa-pdeadbeef'),
          options: <String>['--shell', 'project'],
          project: project,
          sdkKnown: false,
        );
        expect(r.starts, hasLength(1));
      });

      test('a generic shell build or a foreign app is still refused', () async {
        final project = makeProject(const ProjectSpec(helper: true));
        for (final version in <String>[
          '1.0.0',
          '3.50.0-perch-371f77202a73-t$buildKey8',
        ]) {
          expectRefused(
            await runWith(
              dumpFor(version),
              options: <String>['--shell', 'project'],
              project: project,
              sdkKnown: false,
            ),
            pkg,
          );
        }
      });
    });

    test('an unresolvable launcher still fails before any adb call', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      File('${project.path}/android/app/src/main/AndroidManifest.xml')
          .writeAsStringSync(
        '<manifest xmlns:android="http://schemas.android.com/apk/res/android">'
        '<application/></manifest>',
      );
      final r = await runWith(
        dumpFor('3.50.0-perch-371f77202a73-pdeadbeef'),
        options: <String>['--shell', 'project'],
        project: project,
      );
      expect(r.code, 1);
      expect(r.rig.err.toString().toLowerCase(), contains('launcher'));
      expect(adbCalls(r.rig), isEmpty);
    });
  });
}
