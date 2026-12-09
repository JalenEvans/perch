import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

class Call {
  Call(this.executable, this.arguments);
  final String executable;
  final List<String> arguments;
}

class Rig {
  Rig({this.handler});

  final ProcessResult Function(Call call)? handler;
  final List<Call> calls = <Call>[];
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  Future<ProcessResult> _runner(
      String executable, List<String> arguments) async {
    final call = Call(executable, arguments);
    calls.add(call);
    final h = handler;
    if (h != null) return h(call);
    if (arguments.length > 1 && arguments[1] == 'delete') {
      return ProcessResult(
        0,
        1,
        '',
        'Couldn\'t find device with id "perch" in config at "/x.json"',
      );
    }
    return ProcessResult(0, 0, '', '');
  }

  /// A home of its own (`setup --wifi --flavor` writes `~/.perch/projects.json`).
  late final Directory home = () {
    final dir = Directory.systemTemp.createTempSync('perch_setup_home_');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }();

  Future<int> go(List<String> args) => run(
        args,
        runner: _runner,
        out: out,
        err: err,
        operatingSystem: 'macos',
        environment: <String, String>{
          ...Platform.environment, // home-ok: HOME replaced below
          'HOME': home.path,
          'USERPROFILE': home.path,
        },
      );
}

ProcessResult failed() => ProcessResult(0, 1, '', 'boom');

void main() {
  group('perchCustomDeviceJson', () {
    test('default entry pins the schema keys and commands', () {
      final json = perchCustomDeviceJson();
      expect(json['id'], 'perch');
      expect(json['label'], 'Perch Dev Client (Android)');
      expect(json['sdkNameAndVersion'], 'Perch');
      expect(json['enabled'], true);
      expect(json['platform'], 'linux-arm64');
      expect(json['ping'], <String>['perch', 'android', 'ping']);
      expect(
        json['install'],
        <String>['perch', 'android', 'install', r'${localPath}'],
      );
      expect(json['uninstall'], <String>['perch', 'android', 'uninstall']);
      expect(json['runDebug'], <String>['perch', 'android', 'run']);
      expect(
        json['forwardPort'],
        <String>[
          'perch',
          'android',
          'forward',
          r'${hostPort}',
          r'${devicePort}'
        ],
      );
    });

    test('optional entries are null (absent or explicit null)', () {
      final json = perchCustomDeviceJson();
      for (final key in <String>[
        'pingSuccessRegex',
        'postBuild',
        'screenshot',
        'readLogs',
      ]) {
        expect(json[key], isNull, reason: key);
      }
    });

    test('forwardPortSuccessRegex is a regex matching the ready marker', () {
      final regex = perchCustomDeviceJson()['forwardPortSuccessRegex'];
      expect(regex, isA<String>());
      expect(RegExp(regex! as String).hasMatch(kForwardReadyMarker), isTrue);
    });

    test('perchCommand prefixes every command array', () {
      final json = perchCustomDeviceJson(
        perchCommand: <String>['dart', 'run', 'perch'],
      );
      expect(
        json['ping'],
        <String>['dart', 'run', 'perch', 'android', 'ping'],
      );
      expect(
        json['install'],
        <String>['dart', 'run', 'perch', 'android', 'install', r'${localPath}'],
      );
      expect(
        json['forwardPort'],
        <String>[
          'dart',
          'run',
          'perch',
          'android',
          'forward',
          r'${hostPort}',
          r'${devicePort}',
        ],
      );
    });

    test('serial is placed after android and before the subcommand', () {
      final json = perchCustomDeviceJson(serial: 'emu-1');
      expect(
        json['ping'],
        <String>['perch', 'android', '--serial', 'emu-1', 'ping'],
      );
      expect(
        json['install'],
        <String>[
          'perch',
          'android',
          '--serial',
          'emu-1',
          'install',
          r'${localPath}',
        ],
      );
      expect(
        json['uninstall'],
        <String>['perch', 'android', '--serial', 'emu-1', 'uninstall'],
      );
      expect(
        json['runDebug'],
        <String>['perch', 'android', '--serial', 'emu-1', 'run'],
      );
      expect(
        json['forwardPort'],
        <String>[
          'perch',
          'android',
          '--serial',
          'emu-1',
          'forward',
          r'${hostPort}',
          r'${devicePort}',
        ],
      );
    });

    test('satisfies the Flutter 3.50 custom-device schema constraints', () {
      final json = perchCustomDeviceJson();
      for (final key in <String>['ping', 'install', 'uninstall', 'runDebug']) {
        expect(json[key], isA<List<Object?>>(), reason: key);
        expect(json[key]! as List<Object?>, isNotEmpty, reason: key);
      }
      // forwardPort requires forwardPortSuccessRegex.
      expect(json['forwardPort'], isNotNull);
      expect(json['forwardPortSuccessRegex'], isNotNull);
    });

    test('survives a JSON encode/decode round trip', () {
      final json = perchCustomDeviceJson(serial: 'emu-1');
      expect(jsonDecode(jsonEncode(json)), json);
    });
  });

  group('perch setup', () {
    test('--print writes the JSON to out and runs nothing', () async {
      final rig = Rig();
      expect(await rig.go(<String>['setup', '--print']), 0);
      expect(rig.calls, isEmpty);
      expect(jsonDecode(rig.out.toString().trim()), perchCustomDeviceJson());
    });

    test('--print honours --serial and a --perch-command with spaces',
        () async {
      final rig = Rig();
      final code = await rig.go(<String>[
        'setup',
        '--print',
        '--serial',
        'emu-1',
        '--perch-command',
        '/opt/my tools/perch',
      ]);
      expect(code, 0);
      expect(
        jsonDecode(rig.out.toString().trim()),
        perchCustomDeviceJson(
          perchCommand: <String>['/opt/my tools/perch'],
          serial: 'emu-1',
        ),
      );
      expect(rig.calls, isEmpty);
    });

    test('--perch-command is one element, never split', () async {
      final rig = Rig();
      await rig.go(<String>[
        'setup',
        '--print',
        '--perch-command',
        'dart run perch',
      ]);
      final json =
          jsonDecode(rig.out.toString().trim()) as Map<String, Object?>;
      expect(
        json['ping'],
        <String>['dart run perch', 'android', 'ping'],
      );
      expect(
        json['runDebug'],
        <String>['dart run perch', 'android', 'run'],
      );
    });

    test('a Windows-style path with spaces stays one element', () async {
      final rig = Rig();
      await rig.go(<String>[
        'setup',
        '--perch-command',
        r'C:\Program Files\Perch\perch.exe',
      ]);
      expect(
        jsonDecode(rig.calls[2].arguments[3]),
        perchCustomDeviceJson(
          perchCommand: <String>[r'C:\Program Files\Perch\perch.exe'],
        ),
      );
    });

    test('enables custom devices, deletes any old entry, then adds via --json',
        () async {
      final rig = Rig();
      expect(await rig.go(<String>['setup']), 0);

      expect(rig.calls, hasLength(3));
      expect(rig.calls[0].executable, 'flutter');
      expect(
        rig.calls[0].arguments,
        <String>['config', '--enable-custom-devices'],
      );
      expect(rig.calls[1].executable, 'flutter');
      expect(
        rig.calls[1].arguments,
        <String>['custom-devices', 'delete', '-d', 'perch'],
      );
      expect(rig.calls[2].executable, 'flutter');
      final add = rig.calls[2].arguments;
      expect(add, hasLength(4));
      expect(add.take(3).toList(), <String>['custom-devices', 'add', '--json']);
      expect(jsonDecode(add[3]), perchCustomDeviceJson());
    });

    test('passes --serial and --perch-command into the added entry', () async {
      final rig = Rig();
      await rig.go(<String>[
        'setup',
        '--serial',
        'emu-1',
        '--perch-command',
        '/opt/bin/perch',
      ]);
      expect(
        jsonDecode(rig.calls[2].arguments[3]),
        perchCustomDeviceJson(
          perchCommand: <String>['/opt/bin/perch'],
          serial: 'emu-1',
        ),
      );
    });

    test('exits 1 when enabling custom devices fails', () async {
      final rig = Rig(handler: (_) => failed());
      expect(await rig.go(<String>['setup']), 1);
      expect('${rig.out}${rig.err}', isNotEmpty);
    });

    test('exits 1 when custom-devices add fails', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('add')
            ? failed()
            : call.arguments.contains('delete')
                ? ProcessResult(
                    0, 1, '', 'Couldn\'t find device with id "perch" in x')
                : ProcessResult(0, 0, '', ''),
      );
      expect(await rig.go(<String>['setup']), 1);
      expect('${rig.out}${rig.err}', isNotEmpty);
    });

    test('exits 1 without throwing when flutter is missing', () async {
      final rig = Rig(
        handler: (call) =>
            throw ProcessException(call.executable, call.arguments, 'nope', 2),
      );
      expect(await rig.go(<String>['setup']), 1);
      expect('${rig.out}${rig.err}', isNotEmpty);
    });

    test('an unknown flag exits 64 and runs nothing', () async {
      final rig = Rig();
      expect(await rig.go(<String>['setup', '--bogus']), 64);
      expect(rig.calls, isEmpty);
      expect(rig.err.toString(), isNotEmpty);
    });
  });
}
