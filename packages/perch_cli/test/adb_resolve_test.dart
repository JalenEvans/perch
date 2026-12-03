import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/adb_path.dart';
import 'package:test/test.dart';

import 'android_flow_test.dart' as flow
    show FakeProcess, bundleDir, matchingDump;
import 'doctor_test.dart' show doctor;
import 'support/shell_rig.dart' show ShellRig, ok;
import 'support/shell_rig_host.dart';

/// Finding adb (T-710, T-711).
///
/// `String resolveAdbExecutable({required Map<String, String> environment,
/// required String operatingSystem, required bool Function(String path)
/// fileExists})` (`lib/src/adb_path.dart`) returns the adb to run: the first
/// of these whose file exists, else the bare `adb` (looked up on the PATH):
///   1. `<ANDROID_HOME>/platform-tools/adb`
///   2. `<ANDROID_SDK_ROOT>/platform-tools/adb`
///   3. the default SDK of the OS: macOS `$HOME/Library/Android/sdk`, Linux
///      `$HOME/Android/Sdk`, Windows `%LOCALAPPDATA%\Android\Sdk`
///   4. `adb`
/// On Windows the file is `adb.exe`, paths use `\`, and environment names are
/// case-insensitive. Empty variables are ignored; a trailing separator is
/// dropped.
///
/// `run()` resolves it once from its `environment`, `operatingSystem` and
/// `fileExists`, and EVERY adb call uses it: the runner calls of `android
/// ping`, `install`, `uninstall`, `run` and `forward`, the `adb logcat` the
/// starter launches, and the `adb version` / `adb devices -l` of `doctor`.
/// `doctor` says `adb found at <path>` in the adb line when it is not the bare
/// `adb` of the PATH.
/// What a device that answers would say.
ProcessResult reply(List<String> arguments) => ProcessResult(
      0,
      0,
      arguments.contains('devices')
          ? 'List of devices attached\nemu-1\tdevice\n'
          : '',
      '',
    );

void main() {
  String resolve(
    Map<String, String> env,
    Set<String> files, {
    String os = 'macos',
  }) =>
      resolveAdbExecutable(
        environment: env,
        operatingSystem: os,
        fileExists: files.contains,
      );

  group('resolveAdbExecutable', () {
    test('ANDROID_HOME first', () {
      expect(
        resolve(
          <String, String>{
            'ANDROID_HOME': '/sdk/a',
            'ANDROID_SDK_ROOT': '/sdk/b',
            'HOME': '/Users/me',
          },
          <String>{
            '/sdk/a/platform-tools/adb',
            '/sdk/b/platform-tools/adb',
            '/Users/me/Library/Android/sdk/platform-tools/adb',
          },
        ),
        '/sdk/a/platform-tools/adb',
      );
    });

    test('then ANDROID_SDK_ROOT', () {
      expect(
        resolve(
          <String, String>{
            'ANDROID_HOME': '/sdk/a',
            'ANDROID_SDK_ROOT': '/sdk/b',
          },
          <String>{'/sdk/b/platform-tools/adb'},
        ),
        '/sdk/b/platform-tools/adb',
      );
    });

    test('a candidate counts only if the file exists', () {
      expect(
        resolve(
          <String, String>{'ANDROID_HOME': '/sdk/a', 'HOME': '/Users/me'},
          <String>{'/Users/me/Library/Android/sdk/platform-tools/adb'},
        ),
        '/Users/me/Library/Android/sdk/platform-tools/adb',
      );
    });

    test('macOS default: ~/Library/Android/sdk', () {
      expect(
        resolve(
          <String, String>{'HOME': '/Users/me'},
          <String>{'/Users/me/Library/Android/sdk/platform-tools/adb'},
        ),
        '/Users/me/Library/Android/sdk/platform-tools/adb',
      );
    });

    test('Linux default: ~/Android/Sdk', () {
      expect(
        resolve(
          <String, String>{'HOME': '/home/me'},
          <String>{'/home/me/Android/Sdk/platform-tools/adb'},
          os: 'linux',
        ),
        '/home/me/Android/Sdk/platform-tools/adb',
      );
    });

    test('the Linux default is not used on macOS, nor the reverse', () {
      expect(
        resolve(
          <String, String>{'HOME': '/Users/me'},
          <String>{'/Users/me/Android/Sdk/platform-tools/adb'},
        ),
        'adb',
      );
      expect(
        resolve(
          <String, String>{'HOME': '/home/me'},
          <String>{'/home/me/Library/Android/sdk/platform-tools/adb'},
          os: 'linux',
        ),
        'adb',
      );
    });

    test('Windows: adb.exe, backslashes, %LOCALAPPDATA%\\Android\\Sdk', () {
      expect(
        resolve(
          <String, String>{'LOCALAPPDATA': r'C:\Users\me\AppData\Local'},
          <String>{
            r'C:\Users\me\AppData\Local\Android\Sdk\platform-tools\adb.exe',
          },
          os: 'windows',
        ),
        r'C:\Users\me\AppData\Local\Android\Sdk\platform-tools\adb.exe',
      );
    });

    test('Windows: ANDROID_HOME wins, the file is adb.exe', () {
      expect(
        resolve(
          <String, String>{
            'ANDROID_HOME': r'D:\sdk',
            'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
          },
          <String>{
            r'D:\sdk\platform-tools\adb.exe',
            r'C:\Users\me\AppData\Local\Android\Sdk\platform-tools\adb.exe',
          },
          os: 'windows',
        ),
        r'D:\sdk\platform-tools\adb.exe',
      );
    });

    test('Windows: a plain `adb` file does not count', () {
      expect(
        resolve(
          <String, String>{'ANDROID_HOME': r'D:\sdk'},
          <String>{r'D:\sdk\platform-tools\adb'},
          os: 'windows',
        ),
        'adb',
      );
    });

    test('Windows: names in any case', () {
      expect(
        resolve(
          <String, String>{'Android_Home': r'D:\sdk'},
          <String>{r'D:\sdk\platform-tools\adb.exe'},
          os: 'windows',
        ),
        r'D:\sdk\platform-tools\adb.exe',
      );
      expect(
        resolve(
          <String, String>{'LocalAppData': r'C:\L'},
          <String>{r'C:\L\Android\Sdk\platform-tools\adb.exe'},
          os: 'windows',
        ),
        r'C:\L\Android\Sdk\platform-tools\adb.exe',
      );
    });

    test('POSIX: ANDROID_HOME is case-sensitive', () {
      expect(
        resolve(
          <String, String>{'android_home': '/sdk'},
          <String>{'/sdk/platform-tools/adb'},
        ),
        'adb',
      );
    });

    test('a trailing separator is dropped', () {
      expect(
        resolve(
          <String, String>{'ANDROID_HOME': '/sdk/'},
          <String>{'/sdk/platform-tools/adb'},
        ),
        '/sdk/platform-tools/adb',
      );
      expect(
        resolve(
          <String, String>{'ANDROID_HOME': r'D:\sdk\'},
          <String>{r'D:\sdk\platform-tools\adb.exe'},
          os: 'windows',
        ),
        r'D:\sdk\platform-tools\adb.exe',
      );
    });

    test('empty variables are ignored', () {
      expect(
        resolve(
          <String, String>{
            'ANDROID_HOME': '',
            'ANDROID_SDK_ROOT': '/sdk/b',
          },
          <String>{'/sdk/b/platform-tools/adb'},
        ),
        '/sdk/b/platform-tools/adb',
      );
    });

    test('nothing found: the bare adb of the PATH', () {
      for (final os in <String>['macos', 'linux', 'windows']) {
        expect(
          resolve(<String, String>{}, const <String>{}, os: os),
          'adb',
          reason: os,
        );
      }
    });

    test('Windows: nothing found is `adb`, not `adb.exe`', () {
      expect(
          resolve(<String, String>{}, const <String>{}, os: 'windows'), 'adb');
    });

    test('it only asks about files, never reads the disk', () {
      final asked = <String>[];
      resolveAdbExecutable(
        environment: <String, String>{
          'ANDROID_HOME': '/sdk/a',
          'ANDROID_SDK_ROOT': '/sdk/b',
          'HOME': '/h',
        },
        operatingSystem: 'linux',
        fileExists: (path) {
          asked.add(path);
          return false;
        },
      );
      expect(asked, <String>[
        '/sdk/a/platform-tools/adb',
        '/sdk/b/platform-tools/adb',
        '/h/Android/Sdk/platform-tools/adb',
      ]);
    });
  });

  group('every adb call uses it', () {
    const adb = '/sdk/platform-tools/adb';

    late List<String> runnerExecutables;
    late List<String> starterExecutables;
    late StringBuffer out;
    late StringBuffer err;
    late flow.FakeProcess logcat;

    setUp(() {
      runnerExecutables = <String>[];
      starterExecutables = <String>[];
      out = StringBuffer();
      err = StringBuffer();
      logcat = flow.FakeProcess();
    });

    Future<int> android(
      List<String> args, {
      Map<String, String>? environment,
      bool Function(String)? fileExists,
      Completer<void>? terminate,
    }) {
      return run(
        <String>['android', ...args],
        runner: (String executable, List<String> arguments) async {
          if (executable == 'which') return ProcessResult(0, 1, '', '');
          runnerExecutables.add(executable);
          if (arguments.contains('devices')) return reply(arguments);
          if (arguments.contains('dumpsys')) {
            return ProcessResult(0, 0, flow.matchingDump, '');
          }
          if (arguments.contains('pidof')) {
            return ProcessResult(
              0,
              0,
              runnerExecutables.where((e) => e == executable).length < 3
                  ? ''
                  : '4321\n',
              '',
            );
          }
          if (arguments.length >= 2 &&
              arguments[0] == 'shell' &&
              arguments[1] == 'pm') {
            return ProcessResult(0, 0, 'package:/data/app/x/base.apk\n', '');
          }
          return ProcessResult(0, 0, '', '');
        },
        starter: (String executable, List<String> arguments) async {
          starterExecutables.add(executable);
          return logcat;
        },
        out: out,
        err: err,
        operatingSystem: 'macos',
        environment: environment ??
            const <String, String>{
              'ANDROID_HOME': '/sdk',
              'HOME': '/nowhere',
            },
        fileExists: fileExists ?? (path) => path == adb,
        terminate: terminate?.future,
        hostPid: 777,
        pidPollInterval: const Duration(milliseconds: 1),
        pidTimeout: const Duration(seconds: 2),
      ).timeout(const Duration(seconds: 10));
    }

    test('ping', () async {
      expect(await android(<String>['ping']), 0);
      expect(runnerExecutables, isNotEmpty);
      expect(runnerExecutables.toSet(), <String>{adb});
    });

    test('ping with a serial', () async {
      expect(await android(<String>['--serial', 'emu-1', 'ping']), 0);
      expect(runnerExecutables.toSet(), <String>{adb});
    });

    test('uninstall', () async {
      expect(await android(<String>['uninstall']), 0);
      expect(runnerExecutables, isNotEmpty);
      expect(runnerExecutables.toSet(), <String>{adb});
    });

    test('forward, and removing the forward afterwards', () async {
      final stop = Completer<void>();
      final done =
          android(<String>['forward', '8100', '8101'], terminate: stop);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      stop.complete();
      expect(await done, 0);
      expect(runnerExecutables.length, greaterThanOrEqualTo(2));
      expect(runnerExecutables.toSet(), <String>{adb});
    });

    test('install (a matching shell, so the kernel flow runs)', () async {
      final bundle = await flow.bundleDir();
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(flow.matchingDump) : null,
      );
      final code = await rig.goHost(
        <String>['android', 'install', bundle.path],
        env: <String, String>{...rig.environment(), 'ANDROID_HOME': '/sdk'},
        fileExists: (path) => path == adb,
      );
      expect(code, 0, reason: rig.err.toString());
      expect(rig.calls.length, greaterThan(3));
      expect(rig.calls.map((c) => c.executable).toSet(), <String>{adb});
    });

    test('run: the runner calls and the logcat the starter launches', () async {
      final stop = Completer<void>();
      final done = android(<String>['run'], terminate: stop);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (starterExecutables.isEmpty && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(starterExecutables, <String>[adb]);
      stop.complete();
      logcat.finish();
      await done;
      expect(runnerExecutables, isNotEmpty);
      expect(runnerExecutables.toSet(), <String>{adb});
    });

    test('nothing found: the bare adb everywhere', () async {
      expect(
        await android(
          <String>['ping'],
          fileExists: (_) => false,
        ),
        0,
      );
      expect(runnerExecutables.toSet(), <String>{'adb'});
    });

    test('the OS default is found too (Linux, no ANDROID_HOME)', () async {
      final calls = <String>[];
      final code = await run(
        <String>['android', 'ping'],
        runner: (String executable, List<String> arguments) async {
          calls.add(executable);
          return reply(arguments);
        },
        out: StringBuffer(),
        err: StringBuffer(),
        operatingSystem: 'linux',
        environment: const <String, String>{'HOME': '/home/me'},
        fileExists: (path) => path == '/home/me/Android/Sdk/platform-tools/adb',
      );
      expect(code, 0);
      expect(
          calls.toSet(), <String>{'/home/me/Android/Sdk/platform-tools/adb'});
    });

    test('Windows: adb.exe from LOCALAPPDATA', () async {
      const exe = r'C:\L\Android\Sdk\platform-tools\adb.exe';
      final calls = <String>[];
      final code = await run(
        <String>['android', 'ping'],
        runner: (String executable, List<String> arguments) async {
          calls.add(executable);
          return reply(arguments);
        },
        out: StringBuffer(),
        err: StringBuffer(),
        operatingSystem: 'windows',
        environment: const <String, String>{'LocalAppData': r'C:\L'},
        fileExists: (path) => path == exe,
      );
      expect(code, 0);
      expect(calls.toSet(), <String>{exe});
    });
  });

  group('doctor', () {
    const adbPath = '/android/sdk/platform-tools/adb';

    test('says where it found adb when it is not on the PATH', () async {
      final r = await doctor(
        existing: <String>{'/android/sdk', '/opt/perch/bin/perch', adbPath},
        adb: adbPath,
      );
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), contains('adb found at $adbPath'));
      expect(r.calls, contains(equals(<String>[adbPath, 'version'])));
      expect(r.calls, contains(equals(<String>[adbPath, 'devices', '-l'])));
      expect(
        r.calls.where((c) => c.first == 'adb'),
        isEmpty,
        reason: 'never the bare adb when one was found',
      );
    });

    test('says nothing of the kind for the adb of the PATH', () async {
      final r = await doctor();
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), isNot(contains('found at')));
      expect(r.calls, contains(equals(<String>['adb', 'version'])));
    });

    test('Windows: the .exe is run and named', () async {
      const exe = r'D:\sdk\platform-tools\adb.exe';
      final r = await doctor(
        operatingSystem: 'windows',
        environment: <String, String>{
          'ANDROID_HOME': r'D:\sdk',
          'APPDATA': r'C:\Users\me\AppData\Roaming',
          'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
        },
        files: <String, String>{
          r'C:\Users\me\AppData\Roaming\.flutter_custom_devices.json':
              '{"custom-devices": []}',
        },
        existing: <String>{r'D:\sdk', exe},
        adb: exe,
      );
      expect(r.line('adb'), contains('adb found at $exe'));
      expect(r.calls, contains(equals(<String>[exe, 'version'])));
    });

    test('no adb anywhere: FAIL as before, with the platform-tools hint',
        () async {
      final r = await doctor(
        handler: (e, a) =>
            e == 'adb' ? throw ProcessException(e, a, 'not found', 2) : null,
      );
      expect(r.status('adb'), 'FAIL');
      expect(r.hint('adb')!.toLowerCase(), contains('platform-tools'));
    });
  });
}
