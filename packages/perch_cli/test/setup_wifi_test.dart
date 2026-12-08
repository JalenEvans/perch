import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart' show noDirectories, noFiles;

/// `perch setup --wifi`: registers the Wi-Fi custom device `perch-wifi`.
///
/// `perchWifiCustomDeviceJson({List<String> perchCommand = const ['perch']})`
/// (exported by perch_cli.dart) is the entry: id `perch-wifi`, label `Perch Dev
/// Client (Wi-Fi)`, `sdkNameAndVersion` `Perch`, enabled, platform
/// `linux-arm64`, and the commands, each starting with [perchCommand]:
/// `wifi ping`, `wifi install ${localPath}`, `wifi run` (runDebug) and `wifi
/// uninstall`. NO forwardPort (the shell's VM service is reachable over Wi-Fi
/// as it is), so `forwardPort` and `forwardPortSuccessRegex` are null (or
/// absent). The other optional entries are explicit nulls, like the adb
/// device's.
///
/// `setup --wifi` runs, in order: `flutter config --enable-custom-devices`;
/// `flutter custom-devices delete -d perch-wifi` until Flutter says "Couldn't
/// find device with id" (at most 10 times, the adb device's loop); `flutter
/// custom-devices add --json <json>`. It never touches the `perch` device (no
/// call names it) and does not register it either. `--print` prints the JSON
/// and runs nothing. `--perch-command` is honoured and the default command is
/// derived as for the adb device. `--wifi` with `--serial`, `--shell` or
/// `--flavor` (adb options) is a usage error (64) naming `--wifi`.
class Recorder {
  final List<List<String>> calls = <List<String>>[];
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  /// How many deletes find an entry before Flutter says there is none.
  int existing = 0;
  bool deleteAlwaysFinds = false;
  bool throwOnRun = false;
  int addExit = 0;

  Future<ProcessResult> call(String executable, List<String> args) async {
    calls.add(<String>[executable, ...args]);
    if (throwOnRun) {
      throw ProcessException(executable, args, 'cannot run', 2);
    }
    if (args.length > 1 && args[0] == 'custom-devices' && args[1] == 'delete') {
      if (deleteAlwaysFinds || existing > 0) {
        existing--;
        return ProcessResult(0, 0, 'Deleted', '');
      }
      return ProcessResult(
        0,
        1,
        '',
        'Couldn\'t find device with id "${args.last}" in config at "/x"',
      );
    }
    if (args.length > 1 && args[0] == 'custom-devices' && args[1] == 'add') {
      return ProcessResult(0, addExit, '', addExit == 0 ? '' : 'add failed');
    }
    return ProcessResult(0, 0, '', '');
  }

  Future<int> go(
    List<String> args, {
    String resolvedExecutable = '/usr/lib/dart/bin/dart',
  }) =>
      run(
        args,
        runner: call,
        out: out,
        err: err,
        operatingSystem: 'macos',
        listDir: noDirectories,
        fileExists: noFiles,
        environment: const <String, String>{'HOME': '/home/dev'},
        resolvedExecutable: resolvedExecutable,
      );

  List<String> get flutterCalls => calls
      .where((c) => c.first == 'flutter')
      .map((c) => c.skip(1).join(' '))
      .toList();
}

void main() {
  group('perchWifiCustomDeviceJson', () {
    final json = perchWifiCustomDeviceJson();

    test('the identity', () {
      expect(json['id'], 'perch-wifi');
      expect(json['label'], 'Perch Dev Client (Wi-Fi)');
      expect(json['sdkNameAndVersion'], 'Perch');
      expect(json['enabled'], true);
      expect(json['platform'], 'linux-arm64');
    });

    test('the commands', () {
      expect(json['ping'], <String>['perch', 'wifi', 'ping']);
      expect(
        json['install'],
        <String>['perch', 'wifi', 'install', r'${localPath}'],
      );
      expect(json['uninstall'], <String>['perch', 'wifi', 'uninstall']);
      expect(json['runDebug'], <String>['perch', 'wifi', 'run']);
    });

    test('no port forwarding', () {
      expect(json['forwardPort'], isNull);
      expect(json['forwardPortSuccessRegex'], isNull);
    });

    test('the other optional entries are nulls, like the adb device', () {
      for (final key in <String>[
        'pingSuccessRegex',
        'postBuild',
        'screenshot',
        'readLogs',
      ]) {
        expect(json[key], isNull, reason: key);
      }
    });

    test('every command starts with the perch command, one element', () {
      final custom = perchWifiCustomDeviceJson(
        perchCommand: <String>['/opt/my tools/perch'],
      );
      for (final key in <String>['ping', 'install', 'uninstall', 'runDebug']) {
        final command = custom[key]! as List;
        expect(command.first, '/opt/my tools/perch', reason: key);
        expect(command[1], 'wifi', reason: key);
      }
    });

    test('is plain JSON', () {
      expect(jsonDecode(jsonEncode(json)), json);
    });

    test('is not the adb device', () {
      final adb = perchCustomDeviceJson();
      expect(json['id'], isNot(adb['id']));
      expect(json['label'], isNot(adb['label']));
      expect(jsonEncode(json), isNot(contains('android')));
    });
  });

  group('setup --wifi', () {
    test('config, delete until none, add: in that order', () async {
      final r = Recorder();
      expect(await r.go(<String>['setup', '--wifi']), 0,
          reason: r.err.toString());
      expect(r.flutterCalls, <String>[
        'config --enable-custom-devices',
        'custom-devices delete -d perch-wifi',
        'custom-devices add --json ${jsonEncode(perchWifiCustomDeviceJson())}',
      ]);
      expect(r.out.toString(), contains('perch-wifi'));
    });

    test('the perch device is left alone', () async {
      final r = Recorder()..existing = 2;
      await r.go(<String>['setup', '--wifi']);
      for (final call in r.calls) {
        expect(call.contains('perch'), isFalse, reason: '$call');
        if (call.contains('custom-devices') && call.contains('add')) {
          final added = jsonDecode(call.last) as Map;
          expect(added['id'], 'perch-wifi');
        }
      }
      expect(
        r.flutterCalls.where((c) => c.startsWith('custom-devices delete')),
        everyElement('custom-devices delete -d perch-wifi'),
      );
    });

    test('idempotent: every earlier perch-wifi is deleted first', () async {
      final r = Recorder()..existing = 3;
      expect(await r.go(<String>['setup', '--wifi']), 0);
      final deletes = r.flutterCalls
          .where((c) => c.startsWith('custom-devices delete'))
          .length;
      expect(deletes, 4, reason: '3 found, then the one that finds none');
      expect(r.flutterCalls.last, startsWith('custom-devices add'));
    });

    test('running it twice adds one entry each time after deleting', () async {
      final r = Recorder();
      await r.go(<String>['setup', '--wifi']);
      r.existing = 1;
      await r.go(<String>['setup', '--wifi']);
      expect(
        r.flutterCalls.where((c) => c.startsWith('custom-devices add')),
        hasLength(2),
      );
      expect(
        r.flutterCalls.where((c) => c.startsWith('custom-devices delete')),
        hasLength(3),
      );
    });

    test('gives up when deletes never run out, and adds nothing', () async {
      final r = Recorder()..deleteAlwaysFinds = true;
      expect(await r.go(<String>['setup', '--wifi']), 1);
      expect(r.err.toString(), contains('perch-wifi'));
      expect(
        r.flutterCalls.where((c) => c.startsWith('custom-devices add')),
        isEmpty,
      );
      expect(
        r.flutterCalls.where((c) => c.startsWith('custom-devices delete')),
        hasLength(10),
      );
    });

    test('a failing add: exit 1 and a message', () async {
      final r = Recorder()..addExit = 2;
      expect(await r.go(<String>['setup', '--wifi']), 1);
      expect(r.err.toString(), contains('add failed'));
    });

    test('flutter missing: exit 1', () async {
      final r = Recorder()..throwOnRun = true;
      expect(await r.go(<String>['setup', '--wifi']), 1);
      expect(r.err.toString(), contains('Could not run flutter'));
    });

    test('--print: the JSON, and no calls', () async {
      final r = Recorder();
      expect(await r.go(<String>['setup', '--wifi', '--print']), 0);
      expect(r.calls, isEmpty);
      expect(jsonDecode(r.out.toString()), perchWifiCustomDeviceJson());
    });

    test('the default command: perch under the Dart VM, else the binary',
        () async {
      final dart = Recorder();
      await dart.go(<String>['setup', '--wifi', '--print']);
      expect((jsonDecode(dart.out.toString()) as Map)['ping'],
          <String>['perch', 'wifi', 'ping']);

      final bin = Recorder();
      await bin.go(
        <String>['setup', '--wifi', '--print'],
        resolvedExecutable: '/opt/perch/bin/perch',
      );
      expect((jsonDecode(bin.out.toString()) as Map)['ping'],
          <String>['/opt/perch/bin/perch', 'wifi', 'ping']);
    });

    test('--perch-command is one element', () async {
      final r = Recorder();
      await r.go(<String>[
        'setup',
        '--wifi',
        '--print',
        '--perch-command',
        '/opt/my tools/perch',
      ]);
      final json = jsonDecode(r.out.toString()) as Map;
      expect(json['runDebug'], <String>['/opt/my tools/perch', 'wifi', 'run']);
    });

    test('--serial is a usage error naming --wifi', () async {
      final r = Recorder();
      expect(await r.go(<String>['setup', '--wifi', '--serial', 'emu-1']), 64);
      expect(r.err.toString(), contains('--wifi'));
      expect(r.calls, isEmpty);
    });

    test('--shell and --flavor go into the perch-wifi commands', () async {
      for (final (args, options) in <(List<String>, List<String>)>[
        (<String>['--shell', 'project'], <String>['--shell', 'project']),
        (<String>['--shell', 'generic'], <String>['--shell', 'generic']),
        (<String>['--flavor', 'dev'], <String>['--flavor', 'dev']),
        (
          <String>['--shell', 'project', '--flavor', 'dev'],
          <String>['--shell', 'project', '--flavor', 'dev'],
        ),
        (<String>['--shell', 'auto'], <String>[]),
      ]) {
        final r = Recorder();
        expect(await r.go(<String>['setup', '--wifi', '--print', ...args]), 0,
            reason: '$args ${r.err}');
        final json = jsonDecode(r.out.toString()) as Map<String, Object?>;
        final head = <String>[
          (json['ping']! as List).first as String,
          'wifi',
          ...options,
        ];
        expect(json['ping'], <String>[...head, 'ping'], reason: '$args');
        expect(json['install'], <String>[...head, 'install', r'${localPath}']);
        expect(json['uninstall'], <String>[...head, 'uninstall']);
        expect(json['runDebug'], <String>[...head, 'run']);
      }
    });

    test('--flavor with --shell generic is a usage error', () async {
      final r = Recorder();
      expect(
        await r.go(<String>[
          'setup',
          '--wifi',
          '--shell',
          'generic',
          '--flavor',
          'dev',
        ]),
        64,
      );
      expect(r.calls, isEmpty);
    });

    test('arguments are still refused', () async {
      final r = Recorder();
      expect(await r.go(<String>['setup', '--wifi', 'extra']), 64);
      expect(r.calls, isEmpty);
    });
  });

  group('setup without --wifi is unchanged', () {
    test('it still registers only the adb device', () async {
      final r = Recorder();
      expect(await r.go(<String>['setup']), 0);
      final add =
          r.flutterCalls.firstWhere((c) => c.startsWith('custom-devices add'));
      expect(add, contains('"id":"perch"'));
      expect(add, isNot(contains('perch-wifi')));
      expect(
        r.flutterCalls.where((c) => c.startsWith('custom-devices delete')),
        everyElement('custom-devices delete -d perch'),
      );
    });
  });
}
