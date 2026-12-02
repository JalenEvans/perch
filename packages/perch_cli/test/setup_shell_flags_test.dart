import 'dart:convert';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart';

/// `perch setup [--shell S] [--flavor F]` bakes the choice into the custom
/// device commands, as options on `android` after `--serial`:
/// `perch android [--serial X] [--shell S] [--flavor F] <sub> ...`, for ping,
/// install, uninstall, run and forward alike. `S` is `generic` or `project`;
/// `auto` is the default and is left out. The pure function takes
/// `perchCustomDeviceJson({perchCommand, serial, shell, flavor})`.
const List<String> perch = <String>['perch'];

Map<String, Object?> decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

void main() {
  group('perchCustomDeviceJson with shell and flavor', () {
    test('no options: the commands are exactly as before', () {
      final json = perchCustomDeviceJson();
      expect(json['ping'], <String>['perch', 'android', 'ping']);
      expect(
        json['install'],
        <String>['perch', 'android', 'install', r'${localPath}'],
      );
      expect(json['runDebug'], <String>['perch', 'android', 'run']);
    });

    test('--shell project sits between android and the subcommand', () {
      final json = perchCustomDeviceJson(shell: 'project');
      expect(
        json['ping'],
        <String>['perch', 'android', '--shell', 'project', 'ping'],
      );
      expect(
        json['install'],
        <String>[
          'perch',
          'android',
          '--shell',
          'project',
          'install',
          r'${localPath}',
        ],
      );
      expect(
        json['uninstall'],
        <String>['perch', 'android', '--shell', 'project', 'uninstall'],
      );
      expect(
        json['runDebug'],
        <String>['perch', 'android', '--shell', 'project', 'run'],
      );
      expect(
        json['forwardPort'],
        <String>[
          'perch',
          'android',
          '--shell',
          'project',
          'forward',
          r'${hostPort}',
          r'${devicePort}',
        ],
      );
    });

    test('--shell generic is baked in too', () {
      expect(
        perchCustomDeviceJson(shell: 'generic')['ping'],
        <String>['perch', 'android', '--shell', 'generic', 'ping'],
      );
    });

    test('auto is the default and adds nothing', () {
      expect(
        perchCustomDeviceJson(shell: 'auto'),
        perchCustomDeviceJson(),
      );
    });

    test('--flavor is baked in', () {
      final json = perchCustomDeviceJson(flavor: 'dev');
      expect(
        json['runDebug'],
        <String>['perch', 'android', '--flavor', 'dev', 'run'],
      );
      expect(
        json['uninstall'],
        <String>['perch', 'android', '--flavor', 'dev', 'uninstall'],
      );
    });

    test('the order is serial, shell, flavor, subcommand', () {
      final json = perchCustomDeviceJson(
        serial: 'emu-1',
        shell: 'project',
        flavor: 'dev',
      );
      expect(json['ping'], <String>[
        'perch',
        'android',
        '--serial',
        'emu-1',
        '--shell',
        'project',
        '--flavor',
        'dev',
        'ping',
      ]);
      expect(json['install'], <String>[
        'perch',
        'android',
        '--serial',
        'emu-1',
        '--shell',
        'project',
        '--flavor',
        'dev',
        'install',
        r'${localPath}',
      ]);
      expect(json['forwardPort'], <String>[
        'perch',
        'android',
        '--serial',
        'emu-1',
        '--shell',
        'project',
        '--flavor',
        'dev',
        'forward',
        r'${hostPort}',
        r'${devicePort}',
      ]);
    });

    test('works with a custom perch command', () {
      final json = perchCustomDeviceJson(
        perchCommand: <String>['/opt/my tools/perch'],
        shell: 'project',
        flavor: 'dev',
      );
      expect(json['runDebug'], <String>[
        '/opt/my tools/perch',
        'android',
        '--shell',
        'project',
        '--flavor',
        'dev',
        'run',
      ]);
    });

    test('the entry is still valid for the custom-devices schema', () {
      final json = perchCustomDeviceJson(shell: 'project', flavor: 'dev');
      expect(jsonDecode(jsonEncode(json)), json);
      expect(json['platform'], 'linux-arm64');
      expect(json['forwardPortSuccessRegex'], isNotNull);
    });
  });

  group('perch setup --shell/--flavor', () {
    Future<(int, ShellRig)> setup(List<String> args) async {
      final rig = await ShellRig.create();
      final code = await rig.go(<String>['setup', ...args]);
      return (code, rig);
    }

    test('--print writes the baked commands', () async {
      final (code, rig) = await setup(
        <String>['--print', '--shell', 'project', '--flavor', 'dev'],
      );
      expect(code, 0);
      expect(
        decode(rig.out.toString().trim()),
        perchCustomDeviceJson(shell: 'project', flavor: 'dev'),
      );
      expect(rig.calls, isEmpty);
    });

    test('without --print the json goes to flutter custom-devices add',
        () async {
      final (code, rig) = await setup(
        <String>['--shell', 'generic', '--serial', 'emu-1'],
      );
      expect(code, 0);
      final add = rig.calls[1].arguments;
      expect(add.take(3).toList(), <String>['custom-devices', 'add', '--json']);
      expect(
        jsonDecode(add[3]),
        perchCustomDeviceJson(shell: 'generic', serial: 'emu-1'),
      );
    });

    test('--shell auto changes nothing', () async {
      final (code, rig) = await setup(<String>['--print', '--shell', 'auto']);
      expect(code, 0);
      expect(decode(rig.out.toString().trim()), perchCustomDeviceJson());
    });

    test('no options: unchanged output', () async {
      final (code, rig) = await setup(<String>['--print']);
      expect(code, 0);
      expect(decode(rig.out.toString().trim()), perchCustomDeviceJson());
    });

    for (final bad in <List<String>>[
      <String>['--shell', 'bogus'],
      <String>['--shell', 'Project'],
      <String>['--shell'],
      <String>['--flavor', '1dev'],
      <String>['--flavor', 'dev-x'],
      <String>['--flavor', ''],
      <String>['--flavor'],
    ]) {
      test('setup ${bad.join(' ')} exits 64 and runs nothing', () async {
        final (code, rig) = await setup(<String>['--print', ...bad]);
        expect(code, 64);
        expect(rig.calls, isEmpty);
        expect(rig.err.toString(), isNotEmpty);
      });
    }
  });
}
