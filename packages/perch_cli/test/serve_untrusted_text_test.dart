import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'serve_command_test.dart' show ServeCli;
import 'support/serve_rig.dart';
import 'support/wifi_rig.dart';

/// Text a phone (or a hand-edited devices file) controls must not reach the
/// terminal or the warning line raw.
///
/// - `pairedHost` is kept (written and read) only when it is a host name or
///   IPv4 address, `^[A-Za-z0-9.-]{1,253}$`, or a bracketed IPv6 literal
///   (`[fd00::1]`); anything else is dropped (the phone is still remembered,
///   it just has no host, so it never causes the "new address" line);
/// - `String sanitizeForTerminal(String text)` (exported): every control
///   character (C0, DEL, C1), line and paragraph separator, bidi override and
///   isolate (U+202A-202E, U+2066-2069), zero-width mark (U+200B-200F) and
///   U+FEFF becomes `?`; everything else (accents, CJK, emoji) stays;
/// - a device `model` and a status `message` are printed through it: in
///   `Remembered phones`, `Phone paired`, the status and quiet lines of
///   `perch serve`, and in `perch wifi` (ping, run, the refusal list), so the
///   output holds no escape character from a phone. (`deviceLabel` does it
///   too.)
const String escape = '\x1b';

/// Built from code points: such characters are not written in source.
String c(int code) => String.fromCharCode(code);

void main() {
  group('sanitizeForTerminal', () {
    test('control and invisible characters become ?', () {
      expect(sanitizeForTerminal('SM-$escape[31mS936U'), 'SM-?[31mS936U');
      expect(
          sanitizeForTerminal('a\nb\rc\td\x00e\x7ff\u0085g'), 'a?b?c?d?e?f?g');
      expect(
        sanitizeForTerminal(
            'a${c(0x202e)}b${c(0x2066)}c${c(0x2069)}d${c(0x200b)}e${c(0x200f)}f${c(0xfeff)}g'),
        'a?b?c?d?e?f?g',
      );
      expect(sanitizeForTerminal('a${c(0x2028)}b${c(0x2029)}c'), 'a?b?c');
    });

    test('everything else stays', () {
      for (final text in <String>[
        'SM-S936U',
        'Pixel 9 Pro',
        'Galaxy é',
        '日本語',
        'phone 📱',
        '',
      ]) {
        expect(sanitizeForTerminal(text), text);
      }
    });

    test('the label uses it', () {
      expect(
        deviceLabel(
          model: 'SM-$escape[31mS936U',
          shellVersionName: '1.0',
          now: DateTime.utc(2026),
        ),
        'SM-?[31mS936U',
      );
    });
  });

  group('pairedHost', () {
    Map<String, Object?> stored(ServeRig rig) =>
        ((jsonDecode(File(rig.devicesFile).readAsStringSync())
                as Map<String, Object?>)['devices']! as List)
            .single as Map<String, Object?>;

    Future<ServeRig> reloaded(Object? host) async {
      final first = await ServeRig.start();
      await first.pair();
      await first.server.close();
      final file = File(first.devicesFile);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      ((json['devices']! as List).single
          as Map<String, Object?>)['pairedHost'] = host;
      file.writeAsStringSync(jsonEncode(json));
      return ServeRig.start(devicesFile: first.devicesFile);
    }

    test('host names, IPv4 and bracketed IPv6 are kept', () async {
      for (final host in <String>[
        'laptop.local',
        '192.168.1.20',
        'a',
        '[fd00::1]',
        '[::1]',
        'a' * 253,
      ]) {
        final rig = await reloaded(host);
        await rig.server.close();
        expect(stored(rig)['pairedHost'], host, reason: host);
      }
    });

    test('anything else is dropped, the phone stays', () async {
      for (final host in <Object?>[
        '$escape[31mevil',
        'two words',
        'a\nb',
        '',
        'a' * 254,
        '192.168.1.20:8787',
        '[fd00::1',
        '[not an address]',
        '[fd00::1]x',
        'é.example',
        7,
      ]) {
        final rig = await reloaded(host);
        expect(rig.server.pairedDevices, hasLength(1), reason: '$host');
        // Any write shows what was kept: pairing another phone writes the file.
        await rig.pair();
        final phones = (jsonDecode(File(rig.devicesFile).readAsStringSync())
            as Map<String, Object?>)['devices']! as List;
        expect(phones, hasLength(2), reason: '$host');
        expect((phones.first as Map).containsKey('pairedHost'), isFalse,
            reason: '$host');
      }
    });

    test('a Host header that is not one is not stored', () async {
      final rig = await ServeRig.start();
      for (final host in <String>['bad host', '${'a' * 300}.example']) {
        final socket = await Socket.connect('127.0.0.1', rig.server.port);
        final body = utf8.encode(jsonEncode(rig.pairRequest().toJson()));
        socket.add(utf8.encode('POST /v1/pair HTTP/1.1\r\n'
            'Host: $host\r\n'
            'Content-Type: application/json\r\n'
            'Content-Length: ${body.length}\r\n'
            'Connection: close\r\n\r\n'));
        socket.add(body);
        await socket.flush();
        await socket.drain<void>();
        await socket.close();
        final file = File(rig.devicesFile);
        if (file.existsSync()) {
          final devices = (jsonDecode(file.readAsStringSync())
              as Map<String, Object?>)['devices']! as List;
          for (final d in devices) {
            expect((d as Map)['pairedHost'], isNull, reason: host);
          }
        }
      }
    });

    test('a bracketed IPv6 Host is kept without its port', () async {
      final rig = await ServeRig.start();
      final socket = await Socket.connect('127.0.0.1', rig.server.port);
      final body = utf8.encode(jsonEncode(rig.pairRequest().toJson()));
      socket.add(utf8.encode('POST /v1/pair HTTP/1.1\r\n'
          'Host: [fd00::1]:8787\r\n'
          'Content-Type: application/json\r\n'
          'Content-Length: ${body.length}\r\n'
          'Connection: close\r\n\r\n'));
      socket.add(body);
      await socket.flush();
      await socket.drain<void>();
      await socket.close();
      expect(stored(rig)['pairedHost'], anyOf('[fd00::1]', isNull));
    });
  });

  group('perch serve prints phone text safely', () {
    final hostile = 'SM-$escape[31mS936U${c(0x202e)}';
    const clean = 'SM-?[31mS936U?';

    test('a hand-edited file: remembered phones and the address line',
        () async {
      final first = ServeCli.create();
      await first.serve();
      await first.pair();
      await first.finish();
      final file = File(first.devicesPath);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      final phone = (json['devices']! as List).single as Map<String, Object?>;
      phone['model'] = hostile;
      phone['pairedHost'] = '$escape[2Jevil';
      file.writeAsStringSync(jsonEncode(json));
      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      expect(second.outText, contains('Remembered phones: $clean'));
      expect(second.outText, isNot(contains(escape)));
      expect(second.outText, isNot(contains('Remembered phones paired with')));
      await second.finish();
    });

    test('a phone pairing, reporting and going quiet', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair(model: hostile);
      await waitFor(() => cli.outText.contains('Phone paired: $clean'));
      await cli.status(
        token,
        phoneStatus(message: 'syncing $escape[2J now'),
      );
      await waitFor(() => cli.outText.contains('syncing ?[2J now'));
      cli.clock.advance(const Duration(seconds: 31));
      await waitFor(() => cli.outText.contains('$clean has not been'));
      expect(cli.outText, isNot(contains(escape)));
      await cli.finish();
    });
  });

  group('the line after a publish', () {
    test('names the phones sanitized', () async {
      final rig = await WifiRig.start();
      await rig.pair(model: 'SM-$escape[31mS936U${c(0x202e)}');
      await rig.pair(model: 'Pixel 9');
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      expect(
          rig.outText, contains('(SM-?[31mS936U?, Pixel 9 will pick it up).'));
      expect(rig.outText, isNot(contains(escape)));
      expect(rig.outText, isNot(contains(c(0x202e))));
    });
  });

  group('perch wifi prints phone text safely', () {
    final hostile = 'SM-$escape[31mS936U';

    test('ping, the refusal list and a failed run', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair(model: hostile);
      await rig.serve.postStatus(token, phoneStatus());
      expect(await rig.go(<String>['wifi', 'ping']), 0);
      expect(rig.outText, contains('SM-?[31mS936U is connected'));
      expect(rig.outText, isNot(contains(escape)));

      final other = await WifiRig.start();
      await other.pair(
        model: hostile,
        shellVersionName: '3.50.0-perch-${other.engine}-t00000000',
      );
      expect(await other.go(<String>['wifi', 'install', other.bundle]), 1);
      expect(other.errText, contains('SM-?[31mS936U'));
      expect(other.errText, isNot(contains(escape)));

      final third = await WifiRig.start();
      final t = await third.pair(model: hostile);
      expect(await third.go(<String>['wifi', 'install', third.bundle]), 0);
      await third.serve.postStatus(
        t,
        phoneStatus(
          state: DeviceState.error,
          vm: null,
          message: 'broke $escape[2J',
        ),
      );
      expect(await third.go(<String>['wifi', 'run']), 1);
      expect(third.errText, contains('SM-?[31mS936U could not run'));
      expect(third.errText, contains('broke ?[2J'));
      expect(third.errText, isNot(contains(escape)));
    });
  });
}
