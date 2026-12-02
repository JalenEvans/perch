import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// Pure parsers for `perch doctor`:
/// - `AdbVersionInfo? parseAdbVersion(String)` with `bridgeVersion`,
///   `toolsVersion` and `installedAs` (null when it isn't adb's output);
/// - `List<AdbDevice> parseAdbDevices(String)` for `adb devices` and
///   `adb devices -l` (`serial`, `state`, `model`, `product`, `isReady`).
void main() {
  group('parseAdbVersion', () {
    test('the real adb version output', () {
      final info = parseAdbVersion(fixture('adb/version.txt'));
      expect(info, isNotNull);
      expect(info!.bridgeVersion, '1.0.41');
      expect(info.toolsVersion, '37.0.1-15733141');
      expect(info.installedAs, '/opt/homebrew/bin/adb');
    });

    test('only the first line is required', () {
      final info = parseAdbVersion('Android Debug Bridge version 1.0.39\n');
      expect(info!.bridgeVersion, '1.0.39');
      expect(info.toolsVersion, isNull);
      expect(info.installedAs, isNull);
    });

    test('CRLF line endings and leading noise', () {
      final info = parseAdbVersion(
        '* daemon started successfully\r\n'
        'Android Debug Bridge version 1.0.41\r\n'
        'Version 36.0.0-13206524\r\n'
        r'Installed as C:\platform-tools\adb.exe'
        '\r\n',
      );
      expect(info!.bridgeVersion, '1.0.41');
      expect(info.toolsVersion, '36.0.0-13206524');
      expect(info.installedAs, r'C:\platform-tools\adb.exe');
    });

    for (final bad in <String>[
      '',
      'adb: command not found',
      'Android Debug Bridge',
      'Android Debug Bridge version \n',
      'some other tool version 1.0\n',
    ]) {
      test('null for "${bad.replaceAll('\n', r'\n')}"', () {
        expect(parseAdbVersion(bad), isNull);
      });
    }
  });

  group('parseAdbDevices', () {
    test('the real `adb devices` output', () {
      final devices = parseAdbDevices(fixture('adb/devices.txt'));
      expect(devices.map((d) => d.serial).toList(), <String>[
        '5ME0000000000001',
        'adb-R5CY0000000-AbCdEf._adb-tls-connect._tcp',
        'emulator-5554',
        'emulator-5556',
      ]);
      expect(devices.every((d) => d.state == 'device'), isTrue);
      expect(devices.every((d) => d.isReady), isTrue);
    });

    test('the real `adb devices -l` output carries models', () {
      final devices = parseAdbDevices(fixture('adb/devices_l.txt'));
      expect(devices, hasLength(4));
      final wireless = devices.singleWhere(
        (d) => d.serial.startsWith('adb-R5CY'),
      );
      expect(wireless.serial, 'adb-R5CY0000000-AbCdEf._adb-tls-connect._tcp');
      expect(wireless.state, 'device');
      expect(wireless.model, 'SM_S936U');
      expect(wireless.product, 'pa2qsqw');
      final emulator = devices.singleWhere((d) => d.serial == 'emulator-5556');
      expect(emulator.model, 'sdk_gphone_arm64');
    });

    test('devices without -l have no model', () {
      final devices = parseAdbDevices(fixture('adb/devices.txt'));
      expect(devices.first.model, isNull);
      expect(devices.first.product, isNull);
    });

    test('the order of the output is kept', () {
      final devices = parseAdbDevices(fixture('adb/devices_l.txt'));
      expect(devices.first.serial, '5ME0000000000001');
      expect(devices.last.serial, 'emulator-5556');
    });

    group('states', () {
      final states = <String, String>{
        'device': 'device',
        'offline': 'offline',
        'unauthorized': 'unauthorized',
        'authorizing': 'authorizing',
        'recovery': 'recovery',
        'bootloader': 'bootloader',
        'sideload': 'sideload',
        'host': 'host',
        'connecting': 'connecting',
      };
      states.forEach((text, state) {
        test(text, () {
          final devices = parseAdbDevices(
            'List of devices attached\nABC123\t$text\n\n',
          );
          expect(devices.single.serial, 'ABC123');
          expect(devices.single.state, state);
          expect(devices.single.isReady, state == 'device');
        });
      });

      test('"no permissions" keeps its words as the state', () {
        final devices = parseAdbDevices(
          'List of devices attached\n'
          'ABC123\tno permissions (user dev is not in the plugdev group); '
          'see [http://developer.android.com/tools/device.html]\n',
        );
        expect(devices.single.serial, 'ABC123');
        expect(devices.single.state, 'no permissions');
        expect(devices.single.isReady, isFalse);
      });

      test('an unauthorized wireless device with -l details', () {
        final devices = parseAdbDevices(
          'List of devices attached\n'
          'adb-X-Y._adb-tls-connect._tcp unauthorized usb:1 transport_id:3\n',
        );
        expect(devices.single.serial, 'adb-X-Y._adb-tls-connect._tcp');
        expect(devices.single.state, 'unauthorized');
      });
    });

    test('daemon start-up noise is skipped', () {
      final devices = parseAdbDevices(
        '* daemon not running; starting now at tcp:5037\n'
        '* daemon started successfully\n'
        'List of devices attached\n'
        'emulator-5554\tdevice\n\n',
      );
      expect(devices.map((d) => d.serial).toList(), <String>['emulator-5554']);
    });

    test('CRLF line endings', () {
      final devices = parseAdbDevices(
        'List of devices attached\r\nemulator-5554\tdevice\r\n\r\n',
      );
      expect(devices.single.serial, 'emulator-5554');
      expect(devices.single.state, 'device');
    });

    for (final empty in <String>[
      '',
      '\n',
      'List of devices attached\n',
      'List of devices attached\n\n',
      'garbage with no header\n',
    ]) {
      test('no devices for "${empty.replaceAll('\n', r'\n')}"', () {
        expect(parseAdbDevices(empty), isEmpty);
      });
    }
  });

  group('checkAdbDevices', () {
    DoctorCheck check(String output) =>
        checkAdbDevices(parseAdbDevices(output));
    String devices(List<String> lines) =>
        'List of devices attached\n${lines.join('\n')}\n\n';

    test('PASS when every device is ready', () {
      final result = check(fixtureOf('adb/devices_l.txt'));
      expect(result.status, CheckStatus.pass);
      expect(result.name, 'Devices');
      expect(result.detail, contains('emulator-5556'));
      expect(result.detail, contains('SM_S936U'));
      expect(result.hint, isNull);
    });

    test('WARN with a hint when no device is attached', () {
      final result = check(devices(<String>[]));
      expect(result.status, CheckStatus.warn);
      expect(result.hint, isNotNull);
      expect(result.hint!.toLowerCase(), contains('device'));
    });

    for (final state in <String>[
      'unauthorized',
      'offline',
      'no permissions (user x is not in the plugdev group)',
    ]) {
      test('WARN naming a $state device', () {
        final result = check(devices(<String>['ABC123\t$state']));
        expect(result.status, CheckStatus.warn);
        expect(result.detail, contains('ABC123'));
        expect(result.detail, contains(state.split(' (').first));
        expect(result.hint, isNotNull);
      });
    }

    test('unauthorized hint tells how to accept the prompt', () {
      final result = check(devices(<String>['ABC123\tunauthorized']));
      expect(result.hint!.toLowerCase(), contains('allow'));
    });

    test('a bad device next to a ready one still warns, naming it', () {
      final result = check(
        devices(<String>['emulator-5554\tdevice', 'ABC123\toffline']),
      );
      expect(result.status, CheckStatus.warn);
      expect(result.detail, contains('ABC123'));
      expect(result.detail, contains('offline'));
    });

    test('a wireless serial is shown whole', () {
      final result = check(fixtureOf('adb/devices.txt'));
      expect(
        result.detail,
        contains('adb-R5CY0000000-AbCdEf._adb-tls-connect._tcp'),
      );
    });
  });
}

String fixtureOf(String relative) => fixture(relative);
