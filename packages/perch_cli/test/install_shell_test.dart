import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart';

const int hostPid = 777;

/// `adb shell dumpsys package dev.perch.shell` output for a given versionName,
/// derived from a real capture of the installed shell.
String dumpsysFor(String versionName) => fixture('dumpsys/installed.txt')
    .replaceFirst('versionName=0.1.0', 'versionName=$versionName');

String get missingDump => fixture('dumpsys/missing.txt');

/// The 3.50.0 revision the rig's SDK reports, and the shell template hash.
const String currentRev = '371f77202a73';
final String matching = dumpsysFor('3.50.0-perch-$currentRev-t$buildKey8');

/// A shell built from a different engine revision.
final String stale = dumpsysFor('3.50.0-perch-aaaaaaaaaaaa-t$buildKey8');

/// A shell with the right engine but built from an older shell template.
final String oldTemplate = dumpsysFor('3.50.0-perch-$currentRev-t00000000');

/// The pre-hash version name format: always replaced.
final String oldFormat = dumpsysFor('3.50.0-perch-$currentRev');

Future<Directory> bundleDir({bool withKernel = true}) async {
  final dir = await Directory.systemTemp.createTemp('perch_cli_install_');
  addTearDown(() => dir.delete(recursive: true));
  if (withKernel) {
    File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
  }
  return dir;
}

List<String> dumpsysCall({String? serial}) => adbArgs(
      <String>['shell', 'dumpsys', 'package', kShellPackage],
      serial: serial,
    );

/// Signatures differ between shells built by different Flutter/AGP versions,
/// so a replacement is uninstall + a plain install (never `install -r`).
List<String> uninstallCall({String? serial}) =>
    adbArgs(<String>['uninstall', kShellPackage], serial: serial);

List<String> installCall(String apk, {String? serial}) =>
    adbArgs(<String>['install', apk], serial: serial);

/// The shell's version name for the 3.50.0 test SDK (what a freshly built
/// shell is called, and what the matching dumpsys reports).
const String currentName = '3.50.0-perch-$currentRev-t$buildKey8';

/// Records which shell build the pushed kernel belongs to.
List<String> stampCall({String versionName = currentName, String? serial}) =>
    adbArgs(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'sh',
        '-c',
        "'echo $versionName > files/perch/kernel.shell'",
      ],
      serial: serial,
    );

/// The project id the generic shell keeps on the device is the id of the
/// project dir (the cwd in these tests).
final String cwdProjectId = projectId(Directory.current.path);

/// Reads the project id left on the device (a missing/empty answer, as the
/// default fake gives, means "no other project": no clear).
List<String> catCall({String? serial}) => adbArgs(
      <String>['shell', 'run-as', kShellPackage, 'cat', 'files/perch/project'],
      serial: serial,
    );

/// Records which project the shell's app data belongs to.
List<String> idWriteCall({String? serial}) => adbArgs(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'sh',
        '-c',
        "'echo $cwdProjectId > files/perch/project'",
      ],
      serial: serial,
    );

/// The kernel push flow, as run after any shell (re)install: read the project
/// id, push, chmod, mkdir, cp, staging cleanup, the version stamp, then write
/// the project id. [versionName] is the shell's versionName: the parsed one
/// when it matched, else the freshly built one.
List<List<String>> kernelFlow(
  Directory dir, {
  String? serial,
  String versionName = currentName,
}) {
  final staging = stagingPath(hostPid);
  return <List<String>>[
    catCall(serial: serial),
    adbArgs(<String>['push', '${dir.path}/kernel_blob.bin', staging],
        serial: serial),
    adbArgs(<String>['shell', 'chmod', 'a+r', staging], serial: serial),
    adbArgs(
      <String>['shell', 'run-as', kShellPackage, 'mkdir', '-p', 'files/perch'],
      serial: serial,
    ),
    adbArgs(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'cp',
        staging,
        kAppKernelPath,
      ],
      serial: serial,
    ),
    adbArgs(<String>['shell', 'rm', '-f', staging], serial: serial),
    stampCall(versionName: versionName, serial: serial),
    idWriteCall(serial: serial),
  ];
}

/// Answers dumpsys with [dump]; everything else goes to [other] (or succeeds).
ProcessResult? Function(Call) respond(
  String dump, {
  ProcessResult? Function(Call)? other,
}) {
  return (call) {
    if (call.arguments.contains('dumpsys')) return ok(dump);
    return other == null ? null : other(call);
  };
}

void main() {
  group('install checks the installed shell version', () {
    test('matching engine revision: only the kernel push flow runs', () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir();

      final code = await rig.go(<String>['android', 'install', dir.path]);
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...kernelFlow(dir),
      ]);
      expect(rig.builds, isEmpty);
    });

    test('only revision and template hash matter, not the flutter version',
        () async {
      final rig = await ShellRig.create(
        handler: respond(dumpsysFor('3.99.9-perch-$currentRev-t$buildKey8')),
      );
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        // The stamp records the versionName parsed from dumpsys.
        ...kernelFlow(
          dir,
          versionName: '3.99.9-perch-$currentRev-t$buildKey8',
        ),
      ]);
    });

    test('mismatch with a cached apk: uninstall, install, then the kernel flow',
        () async {
      final rig = await ShellRig.create(handler: respond(stale));
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        uninstallCall(),
        installCall(rig.apkPath),
        ...kernelFlow(dir),
      ]);
      expect(rig.builds, isEmpty, reason: 'cache hit means no build');
    });

    final replaced = <String, String Function()>{
      'a different template hash': () => oldTemplate,
      'the old version name format (no template hash)': () => oldFormat,
    };
    replaced.forEach((name, dump) {
      test('$name replaces the shell', () async {
        final rig = await ShellRig.create(handler: respond(dump()));
        rig.putApk();
        final dir = await bundleDir();

        expect(await rig.go(<String>['android', 'install', dir.path]), 0);
        expect(rig.runnerArgs, <List<String>>[
          dumpsysCall(),
          uninstallCall(),
          installCall(rig.apkPath),
          ...kernelFlow(dir),
        ]);
      });

      test('--no-auto-shell with $name errors', () async {
        final rig = await ShellRig.create(handler: respond(dump()));
        final dir = await bundleDir();

        final code = await rig.go(
          <String>['android', 'install', dir.path, '--no-auto-shell'],
        );
        expect(code, 1);
        expect(rig.err.toString(), contains('perch shell build'));
        expect(rig.runnerArgs, <List<String>>[dumpsysCall()]);
      });
    });

    test('a build triggered by install runs under FLUTTER_ALREADY_LOCKED',
        () async {
      final rig = await ShellRig.create(handler: respond(stale));
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.builds, hasLength(2));
      for (final build in rig.builds) {
        expect(
          build.environment?['FLUTTER_ALREADY_LOCKED'],
          'true',
          reason: build.arguments.first,
        );
      }
    });

    test('install builds into the revision-and-hash cache dir', () async {
      final rig = await ShellRig.create(handler: respond(stale));
      final dir = await bundleDir();

      await rig.go(<String>['android', 'install', dir.path]);
      expect(rig.builds.first.arguments.last, rig.buildDir);
      expect(rig.buildDir, contains('$currentRev-$buildKey8'));
      expect(rig.builds.last.arguments,
          contains('--build-name=3.50.0-perch-$currentRev-t$buildKey8'));
    });

    test('mismatch without a cache: builds the shell, then replaces it',
        () async {
      late ShellRig rig;
      int? buildsAtInstall;
      int? buildsAtUninstall;
      rig = await ShellRig.create(
        handler: respond(
          stale,
          other: (call) {
            if (call.arguments.contains('install')) {
              buildsAtInstall = rig.builds.length;
            }
            if (call.arguments.contains('uninstall')) {
              buildsAtUninstall = rig.builds.length;
            }
            return null;
          },
        ),
      );
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.builds, hasLength(2));
      expect(rig.builds[0].arguments.first, 'create');
      expect(
          rig.builds[1].arguments.take(2).toList(), <String>['build', 'apk']);
      expect(buildsAtInstall, 2, reason: 'build finishes before adb install');
      expect(
        buildsAtUninstall,
        2,
        reason: 'never uninstall the old shell before the new one is built',
      );
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        uninstallCall(),
        installCall(rig.apkPath),
        ...kernelFlow(dir),
      ]);
    });

    test('shell not installed behaves like a mismatch', () async {
      final rig = await ShellRig.create(handler: respond(missingDump));
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        uninstallCall(),
        installCall(rig.apkPath),
        ...kernelFlow(dir),
      ]);
    });

    test('a shell without a perch build name (0.1.0) is replaced', () async {
      final rig = await ShellRig.create(
        handler: respond(fixture('dumpsys/installed.txt')),
      );
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs[1], uninstallCall());
      expect(rig.runnerArgs[2], installCall(rig.apkPath));
    });

    test('the project SDK falls back to `which flutter`', () async {
      late ShellRig rig;
      rig = await ShellRig.create(
        handler: (call) {
          if (call.executable == 'which') {
            return ok('${rig.sdkRoot}/bin/flutter\n');
          }
          if (call.arguments.contains('dumpsys')) return ok(matching);
          return null;
        },
      );
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', dir.path],
        env: rig.environment(withRoot: false),
      );
      expect(code, 0);
      expect(
        rig.calls.where((c) => c.executable == 'which').single.arguments,
        <String>['flutter'],
      );
      expect(rig.runnerArgs, containsAll(kernelFlow(dir)));
    });

    test('no flutter found: exit 1 and nothing is pushed or installed',
        () async {
      final rig = await ShellRig.create(
        handler: (call) {
          if (call.executable == 'which') return failed();
          if (call.arguments.contains('dumpsys')) return ok(matching);
          return null;
        },
      );
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', dir.path],
        env: rig.environment(withRoot: false),
      );
      expect(code, 1);
      expect(rig.err.toString().toLowerCase(), contains('flutter'));
      final all = rig.runnerArgs.expand((a) => a);
      expect(all, isNot(contains('push')));
      expect(all, isNot(contains('install')));
    });

    test('install has no --flutter-root flag: usage error 64', () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', dir.path, '--flutter-root', rig.sdkRoot],
      );
      expect(code, 64);
      expect(rig.calls, isEmpty);
    });

    test('missing kernel_blob.bin: exit 1 before any adb call', () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir(withKernel: false);

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.calls, isEmpty);
      expect(rig.builds, isEmpty);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('nonexistent localPath: exit 1 before any adb call', () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', '${dir.path}/does_not_exist'],
      );
      expect(code, 1);
      expect(rig.calls, isEmpty);
    });
  });

  group('install failures and --no-auto-shell', () {
    test('adb install failure: exit 1, the kernel is not pushed', () async {
      final rig = await ShellRig.create(
        handler: respond(
          stale,
          other: (call) => call.arguments.contains('install') ? failed() : null,
        ),
      );
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        uninstallCall(),
        installCall(rig.apkPath),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failed uninstall (e.g. not installed) is ignored', () async {
      final rig = await ShellRig.create(
        handler: respond(
          stale,
          other: (call) => call.arguments.contains('uninstall')
              ? failed(1, 'Failure [DELETE_FAILED_INTERNAL_ERROR]')
              : null,
        ),
      );
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        uninstallCall(),
        installCall(rig.apkPath),
        ...kernelFlow(dir),
      ]);
    });

    test('a failed uninstall still lets a failing install exit 1', () async {
      final rig = await ShellRig.create(
        handler: respond(
          stale,
          other: (call) => call.arguments.contains('uninstall') ||
                  call.arguments.contains('install')
              ? failed()
              : null,
        ),
      );
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        uninstallCall(),
        installCall(rig.apkPath),
      ]);
    });

    test('the replacement is a plain install: no -r anywhere', () async {
      final rig = await ShellRig.create(handler: respond(stale));
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs.expand((a) => a), isNot(contains('-r')));
      expect(
        rig.runnerArgs.where((a) => a.contains('install')).single,
        <String>['install', rig.apkPath],
      );
    });

    test('shell build failure: exit 1, no install and no push', () async {
      final rig = await ShellRig.create(handler: respond(stale));
      rig.buildExit = 1;
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[dumpsysCall()]);
      expect(rig.err.toString(), isNotEmpty);
    });

    final noAuto = <String, String Function()>{
      'mismatch': () => stale,
      'not installed': () => missingDump,
      'shell without a perch build name': () =>
          fixture('dumpsys/installed.txt'),
    };
    noAuto.forEach((name, dump) {
      test('--no-auto-shell with $name: exit 1 and tells how to fix it',
          () async {
        final rig = await ShellRig.create(handler: respond(dump()));
        final dir = await bundleDir();

        final code = await rig.go(
          <String>['android', 'install', dir.path, '--no-auto-shell'],
        );
        expect(code, 1);
        final message = rig.err.toString();
        expect(message, contains('perch shell build'));
        expect(message, contains('adb install'));
        expect(message, contains(rig.apkPath));
        expect(rig.runnerArgs, <List<String>>[dumpsysCall()]);
        expect(rig.builds, isEmpty);
      });
    });

    test('--no-auto-shell may come before the path', () async {
      final rig = await ShellRig.create(handler: respond(stale));
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', '--no-auto-shell', dir.path],
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('perch shell build'));
      expect(rig.runnerArgs, <List<String>>[dumpsysCall()]);
    });

    test('--no-auto-shell still errors when an apk is already cached',
        () async {
      final rig = await ShellRig.create(handler: respond(stale));
      rig.putApk();
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', dir.path, '--no-auto-shell'],
      );
      expect(code, 1);
      expect(rig.runnerArgs, <List<String>>[dumpsysCall()]);
    });

    test('--no-auto-shell with a matching shell installs the kernel as usual',
        () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', dir.path, '--no-auto-shell'],
      );
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...kernelFlow(dir),
      ]);
    });

    test('--serial applies to dumpsys, uninstall, install and the kernel push',
        () async {
      final rig = await ShellRig.create(handler: respond(stale));
      rig.putApk();
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', '--serial', 'emu-1', 'install', dir.path],
      );
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(serial: 'emu-1'),
        uninstallCall(serial: 'emu-1'),
        installCall(rig.apkPath, serial: 'emu-1'),
        ...kernelFlow(dir, serial: 'emu-1'),
      ]);
    });

    test('--serial applies to the matching-shell flow too', () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', '--serial', 'emu-1', 'install', dir.path],
      );
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(serial: 'emu-1'),
        ...kernelFlow(dir, serial: 'emu-1'),
      ]);
    });
  });

  group('install version stamp', () {
    test('a failed stamp exits 1 after the kernel flow', () async {
      final rig = await ShellRig.create(
        handler: respond(
          matching,
          other: (call) => call.arguments.join(' ').contains('kernel.shell')
              ? failed()
              : null,
        ),
      );
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      // Everything up to and including the stamp; no project id after it.
      final flow = kernelFlow(dir);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...flow.sublist(0, flow.length - 1),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('on the replace path the stamp holds the new build name', () async {
      final rig = await ShellRig.create(handler: respond(stale));
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      final stamp = rig.runnerArgs[rig.runnerArgs.length - 2];
      expect(rig.runnerArgs.last, idWriteCall());
      expect(stamp, stampCall(versionName: rig.sdk.buildName));
      expect(stamp.last, isNot(contains('aaaaaaaaaaaa')));
    });

    test('the stamp command is one single-quoted sh -c script', () async {
      final rig = await ShellRig.create(handler: respond(matching));
      final dir = await bundleDir();

      await rig.go(<String>['android', 'install', dir.path]);
      expect(rig.runnerArgs[rig.runnerArgs.length - 2], <String>[
        'shell',
        'run-as',
        'dev.perch.shell',
        'sh',
        '-c',
        "'echo $currentName > files/perch/kernel.shell'",
      ]);
    });

    test('nothing is stamped when the install fails before the kernel',
        () async {
      final rig = await ShellRig.create(
        handler: respond(
          stale,
          other: (call) => call.arguments.contains('install') ? failed() : null,
        ),
      );
      rig.putApk();
      final dir = await bundleDir();

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(
        rig.runnerArgs.where((a) => a.join(' ').contains('kernel.shell')),
        isEmpty,
      );
    });
  });

  group('--no-auto-shell message when only the template differs', () {
    test('says the shell was built by a different perch version', () async {
      final rig = await ShellRig.create(handler: respond(oldTemplate));
      final dir = await bundleDir();

      final code = await rig.go(
        <String>['android', 'install', dir.path, '--no-auto-shell'],
      );
      expect(code, 1);
      final message = rig.err.toString();
      expect(message, contains('built by a different perch version'));
      expect(message, isNot(contains('different Flutter SDK')));
      expect(message, contains('perch shell build'));
    });

    test('a different engine still blames the Flutter SDK', () async {
      final rig = await ShellRig.create(handler: respond(stale));
      final dir = await bundleDir();

      await rig.go(
        <String>['android', 'install', dir.path, '--no-auto-shell'],
      );
      final message = rig.err.toString();
      expect(message, isNot(contains('built by a different perch version')));
      expect(message, contains("Flutter SDK"));
    });
  });
}
