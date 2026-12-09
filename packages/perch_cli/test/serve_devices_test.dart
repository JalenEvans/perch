import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:perch_cli/src/serve/sha256.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/serve_rig.dart';

/// `perch serve` remembers its phones (device acceptance: every restart of
/// `perch serve` unpaired the phone, and the shell clears its session on a
/// 401/403).
///
/// `PerchServeConfig.devicesFile` (String?; default
/// `<home>/.perch/serve-devices.json`, `serveDevicesPath(...)`; a server built
/// without a home has no file). The file is a JSON object
/// `{"devices": [{"id", "model", "androidSdk", "shellVersionName",
/// "tokenSha256", "pairedAt", "lastSeen"}, ...]}` in pairing order: `id` a
/// non-empty string (unique), `tokenSha256` the lower-case hex SHA-256 of the
/// token's UTF-8 bytes (the RAW TOKEN IS NEVER WRITTEN, nor anything else secret:
/// not the control secret, not an attempt id), `pairedAt` and `lastSeen` UTC
/// ISO-8601. Created with mode 0600 on POSIX (parent directories as needed) and
/// written atomically (a temp file in the same directory, then a rename: no
/// temporary file stays). A pairing writes it.
///
/// On `start()` the file is read: a restarted server accepts the Bearer tokens
/// of the devices in it (the presented token's SHA-256 is compared with the
/// stored hash with the constant-time compare), lists them in
/// `/control/devices` (model, androidSdk, shellVersionName, `status: null`,
/// `lastSeen` as stored; the output is as before: no token, hash or id). A
/// file that is missing is no devices; one that is unreadable (not a file, bad
/// JSON, not an object, `devices` not a list) is no devices and a warning
/// through `log` that mentions the file's path; a single bad entry (missing or
/// mistyped field, a hash that is not 64 lower-case hex characters) is skipped
/// with the same kind of warning and the good ones are kept. It never crashes
/// the start. The next pairing writes a valid file again.
void main() {
  Future<List<Map<String, Object?>>> listed(ServeRig rig) async =>
      ((await rig.send('GET', rig.control('/control/devices'),
                  headers: rig.secret))
              .map['devices']! as List)
          .cast<Map<String, Object?>>();

  Map<String, Object?> fileOf(ServeRig rig) =>
      jsonDecode(File(rig.devicesFile).readAsStringSync())
          as Map<String, Object?>;

  List<Map<String, Object?>> entries(ServeRig rig) =>
      (fileOf(rig)['devices']! as List).cast<Map<String, Object?>>();

  Future<int> session(ServeRig rig, String token) async => (await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '${rig.server.rev}'}),
        headers: rig.bearer(token),
      ))
          .status;

  group('a restarted server knows its phones', () {
    test('the old token works', () async {
      final first = await ServeRig.start();
      final token = await first.pair(model: 'SM-S936U');
      await first.server.close();

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      await second.publish();
      final response = await second.send(
        'GET',
        second.main('/v1/session'),
        headers: second.bearer(token),
      );
      expect(response.status, 200, reason: response.text);
      expect(SessionManifest.fromJson(response.json).rev, 1);
    });

    test('without the file the token is unknown', () async {
      final first = await ServeRig.start();
      final token = await first.pair();
      await first.server.close();
      final other = await ServeRig.start();
      expect(await session(other, token), 403);
    });

    test('every phone, each with its own token', () async {
      final first = await ServeRig.start();
      final a = await first.pair(model: 'phone-a');
      final b = await first.pair(model: 'phone-b');
      final c = await first.pair(model: 'phone-c');
      await first.server.close();

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      for (final token in <String>[a, b, c]) {
        expect(await session(second, token), anyOf(200, 204), reason: token);
      }
      expect(
        (await listed(second)).map((d) => d['model']).toList(),
        <String>['phone-a', 'phone-b', 'phone-c'],
      );
    });

    test('a token that was never issued still gets 403', () async {
      final first = await ServeRig.start();
      final token = await first.pair();
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      for (final bad in <String>[
        generateToken(_Fixed()),
        token.substring(1),
        '${token}x',
        '${token.substring(0, 42)}${token[42] == 'A' ? 'B' : 'A'}',
      ]) {
        expect(await session(second, bad), anyOf(401, 403), reason: bad);
      }
      expect(await session(second, token), anyOf(200, 204));
    });

    test('the devices are listed as before: info, no status, no secrets',
        () async {
      final first = await ServeRig.start();
      first.clock.advance(const Duration(minutes: 3));
      final token = await first.pair(model: 'SM-S936U');
      final pairedAt = first.clock.now;
      await first.server.close();

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      final devices = await listed(second);
      expect(devices, hasLength(1));
      final d = devices.single;
      expect(d.keys.toSet(), <String>{
        'id',
        'model',
        'androidSdk',
        'shellVersionName',
        'status',
        'lastSeen',
      });
      expect(d['model'], 'SM-S936U');
      expect(d['androidSdk'], 36);
      expect(d['shellVersionName'], '3.50.0-perch-371f77202a73-t65d7b7ea');
      expect(d['status'], isNull);
      expect(DateTime.parse(d['lastSeen']! as String), pairedAt);
      final text = jsonEncode(devices);
      expect(text, isNot(contains(token)));
      expect(text, isNot(contains(sha256Hex(utf8.encode(token)))));
    });

    test('a phone can report a status after the restart', () async {
      final first = await ServeRig.start();
      final token = await first.pair();
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      final response = await second.postStatus(
        token,
        const DeviceStatus(projectId: 'p', rev: 1, state: DeviceState.launcher),
      );
      expect(response.status, 204);
      expect((await listed(second)).single['status'], isNotNull);
    });

    test('a new phone after the restart is added, the old ones kept', () async {
      final first = await ServeRig.start();
      final old = await first.pair(model: 'old');
      await first.server.close();

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      final fresh = await second.pair(model: 'new');
      expect(entries(second).map((e) => e['model']).toList(),
          <String>['old', 'new']);
      await second.server.close();

      final third = await ServeRig.start(devicesFile: first.devicesFile);
      expect(await session(third, old), anyOf(200, 204));
      expect(await session(third, fresh), anyOf(200, 204));
    });

    test('the restarted server still pairs with its new code', () async {
      final first = await ServeRig.start();
      await first.pair();
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect((await second.postPair()).status, 200);
    });

    test('the pairing replay of a lost answer does not duplicate a phone',
        () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      await rig.postPair(code: code, attemptId: 'devices-replay-attempt-1');
      await rig.postPair(code: code, attemptId: 'devices-replay-attempt-1');
      expect(entries(rig), hasLength(1));
    });
  });

  group('the file', () {
    test('lists each phone with its fields and the hash of its token',
        () async {
      final rig = await ServeRig.start();
      rig.clock.advance(const Duration(minutes: 3));
      final token = await rig.pair(model: 'SM-S936U');
      final entry = entries(rig).single;
      expect(entry.keys.toSet(), <String>{
        'id',
        'model',
        'androidSdk',
        'shellVersionName',
        'tokenSha256',
        'pairedAt',
        'lastSeen',
        'pairedHost',
      });
      expect(entry['id'], isA<String>());
      expect(entry['id'], isNotEmpty);
      expect(entry['model'], 'SM-S936U');
      expect(entry['androidSdk'], 36);
      expect(entry['shellVersionName'], '3.50.0-perch-371f77202a73-t65d7b7ea');
      expect(entry['tokenSha256'], sha256Hex(utf8.encode(token)));
      expect(entry['tokenSha256'], matches(RegExp(r'^[0-9a-f]{64}$')));
      expect(DateTime.parse(entry['pairedAt']! as String), rig.clock.now);
      expect(DateTime.parse(entry['lastSeen']! as String), rig.clock.now);
      expect((entry['pairedAt']! as String).endsWith('Z'), isTrue);
    });

    test('the ids are different', () async {
      final rig = await ServeRig.start();
      await rig.pair(model: 'a');
      await rig.pair(model: 'b');
      final ids = entries(rig).map((e) => e['id']).toSet();
      expect(ids, hasLength(2));
    });

    test('the raw token is never in it, nor anything else secret', () async {
      final rig = await ServeRig.start();
      final tokens = <String>[
        await rig.pair(model: 'a', attemptId: 'secret-attempt-id-0001'),
        await rig.pair(model: 'b', attemptId: 'secret-attempt-id-0002'),
      ];
      await rig.postStatus(
        tokens.first,
        const DeviceStatus(projectId: 'p', rev: 1, state: DeviceState.running),
      );
      final text = File(rig.devicesFile).readAsStringSync();
      for (final secret in <String>[
        ...tokens,
        rig.server.controlSecret,
        'secret-attempt-id-0001',
        'secret-attempt-id-0002',
      ]) {
        expect(text, isNot(contains(secret)), reason: secret);
      }
      expect(text, isNot(contains('Bearer')));
    });

    test('owner-only on POSIX', () async {
      final rig = await ServeRig.start();
      await rig.pair();
      expect(File(rig.devicesFile).statSync().mode & 511, 384, reason: '0600');
    }, skip: chmodSkip);

    test('the parent directories are created', () async {
      final tmp = Directory.systemTemp.createTempSync('perch_devices_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final path = '${tmp.path}/a/b/serve-devices.json';
      final rig = await ServeRig.start(devicesFile: path);
      await rig.pair();
      expect(File(path).existsSync(), isTrue);
    });

    test('written atomically: no temporary file stays', () async {
      final tmp = Directory.systemTemp.createTempSync('perch_devices_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final path = '${tmp.path}/serve-devices.json';
      final rig = await ServeRig.start(devicesFile: path);
      await rig.pair(model: 'a');
      await rig.pair(model: 'b');
      expect(tmp.listSync().map((e) => e.uri.pathSegments.last).toList(),
          <String>['serve-devices.json']);
    });

    test('a stale temporary file beside it is no trouble', () async {
      final tmp = Directory.systemTemp.createTempSync('perch_devices_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      File('${tmp.path}/serve-devices.json.tmp').writeAsStringSync('junk');
      final rig =
          await ServeRig.start(devicesFile: '${tmp.path}/serve-devices.json');
      await rig.pair();
      expect(entries(rig), hasLength(1));
    });

    test('a status or a poll does not duplicate or lose a phone', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(model: 'a');
      await rig.postStatus(
          token,
          const DeviceStatus(
              projectId: 'p', rev: 0, state: DeviceState.launcher));
      await rig.publish();
      await rig.manifest(token);
      final e = entries(rig);
      expect(e, hasLength(1));
      expect(e.single['model'], 'a');
      expect(e.single['tokenSha256'], sha256Hex(utf8.encode(token)));
    });

    test('no hash or token in the logs', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.send('GET', rig.main('/v1/session'),
          headers: rig.bearer(token));
      final all = rig.logs.join('\n');
      expect(all, isNot(contains(token)));
      expect(all, isNot(contains(sha256Hex(utf8.encode(token)))));
    });
  });

  group('the default', () {
    test('a bare config keeps no file: nothing is persisted', () async {
      final config = PerchServeConfig(host: '127.0.0.1', port: 0); // home-ok
      expect(config.devicesFile, isNull);
      // Never start a server that would write to the real home: only when
      // the default is already "no file" does this go on to pair a phone.
      if (config.devicesFile != null) return;
      final home = Directory.systemTemp.createTempSync('perch_bare_');
      addTearDown(() => home.deleteSync(recursive: true));
      final server = PerchServer(config);
      await server.start();
      addTearDown(server.close);
      await sendHttp(
        'POST',
        Uri.parse('http://127.0.0.1:${server.port}/v1/pair'),
        json: PairRequest(
          code: server.currentPairingCode,
          attemptId: 'bare-attempt-0123456789',
          device: const DeviceInfo(
              model: 'm', androidSdk: 36, shellVersionName: 'v'),
        ).toJson(),
      );
      expect(server.pairedDevices, hasLength(1));
      expect(home.listSync(), isEmpty);
    });

    test('an explicit file wins', () {
      final config =
          PerchServeConfig(host: '127.0.0.1', devicesFile: '/x/y.json');
      expect(config.devicesFile, '/x/y.json');
    });
  });

  group('a file that cannot be used', () {
    Future<ServeRig> startWith(String text) async {
      final tmp = Directory.systemTemp.createTempSync('perch_devices_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final path = '${tmp.path}/serve-devices.json';
      File(path).writeAsStringSync(text);
      return ServeRig.start(devicesFile: path);
    }

    bool warned(ServeRig rig) =>
        rig.logs.any((l) => l.contains(rig.devicesFile));

    for (final text in <String>[
      '',
      '   ',
      'not json',
      '{',
      '[]',
      '{}',
      'null',
      '{"devices": 5}',
      '{"devices": "x"}',
      '{"devices": {"a": 1}}',
    ]) {
      test('"${text.replaceAll('\n', ' ')}": no devices, a warning, a start',
          () async {
        final rig = await startWith(text);
        expect(await listed(rig), isEmpty);
        if (text.trim().isNotEmpty && text != '{}') {
          expect(warned(rig), isTrue, reason: rig.logs.join('|'));
        }
        expect((await rig.postPair()).status, 200);
      });
    }

    test('a directory where the file should be', () async {
      final tmp = Directory.systemTemp.createTempSync('perch_devices_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final path = '${tmp.path}/serve-devices.json';
      Directory(path).createSync();
      final rig = await ServeRig.start(devicesFile: path);
      expect(await listed(rig), isEmpty);
      expect(warned(rig), isTrue);
    });

    test('a missing file is simply no devices, without a warning', () async {
      final rig = await ServeRig.start();
      expect(await listed(rig), isEmpty);
      expect(rig.logs.where((l) => l.contains(rig.devicesFile)), isEmpty);
    });

    test('the old token of a corrupt file is unknown', () async {
      final first = await ServeRig.start();
      final token = await first.pair();
      await first.server.close();
      File(first.devicesFile).writeAsStringSync('garbage');
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect(await session(second, token), 403);
    });

    test('the next pairing writes a valid file again', () async {
      final rig = await startWith('garbage');
      final token = await rig.pair();
      expect(entries(rig).single['tokenSha256'], sha256Hex(utf8.encode(token)));
      await rig.server.close();
      final again = await ServeRig.start(devicesFile: rig.devicesFile);
      expect(await session(again, token), anyOf(200, 204));
    });

    test('a bad entry is skipped and the good ones are kept', () async {
      final first = await ServeRig.start();
      final good = await first.pair(model: 'good');
      await first.server.close();
      final file = fileOf(first);
      final goodEntry =
          (file['devices']! as List).single as Map<String, Object?>;
      final broken = <Object?>[
        goodEntry,
        <String, Object?>{...goodEntry, 'id': 'b1', 'tokenSha256': 'abc'},
        <String, Object?>{...goodEntry, 'id': 'b2', 'tokenSha256': 'A' * 64},
        <String, Object?>{...goodEntry, 'id': 'b3', 'model': 7},
        <String, Object?>{...goodEntry, 'id': 'b4', 'androidSdk': 'x'},
        <String, Object?>{...goodEntry, 'id': 'b5'}..remove('tokenSha256'),
        'junk',
        42,
        <String, Object?>{},
      ];
      File(first.devicesFile)
          .writeAsStringSync(jsonEncode(<String, Object?>{'devices': broken}));
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect((await listed(second)).map((d) => d['model']).toList(),
          <String>['good']);
      expect(await session(second, good), anyOf(200, 204));
      expect(warned(second), isTrue);
    });

    test('extra keys in the file are tolerated', () async {
      final first = await ServeRig.start();
      final token = await first.pair();
      await first.server.close();
      final file = fileOf(first)..['somethingNew'] = 1;
      (file['devices']! as List).cast<Map<String, Object?>>().single['more'] =
          true;
      File(first.devicesFile).writeAsStringSync(jsonEncode(file));
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect(await session(second, token), anyOf(200, 204));
    });
  });
}

/// A `Random` that always answers 7, for a token that was never issued.
class _Fixed implements Random {
  @override
  int nextInt(int max) => 7 % max;
  @override
  bool nextBool() => true;
  @override
  double nextDouble() => 0.5;
}
