import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/sha256.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// A phone that pairs again is the same phone (device acceptance: `perch serve`
/// said `Remembered phones: SM-S936U, SM-S936U, SM-S936U`, one per re-pair).
///
/// `DeviceInfo.installId` (protocol_messages_test.dart): a random id the shell
/// makes once and keeps. On a successful pairing whose `installId` is the one of
/// a stored device, `perch serve` REPLACES that device instead of adding one:
/// - it keeps its POSITION (the list order of the phones) and its file `id`;
///   the token hash, `model`, `androidSdk`, `shellVersionName`, `pairedAt` and
///   `lastSeen` are the new ones; its reported status is gone (a new session);
/// - the old token stops working (403), the new one works;
/// - the devices file is written (one entry for the phone, with its `installId`
///   so a restarted server still recognises it; an entry whose `installId` is
///   not valid is skipped with a warning, like any bad entry); a restarted
///   server has the phone once, and the next pairing of it still replaces;
/// - without an `installId` (older shells), or with another one, a pairing adds a
///   device as before;
/// - `/control/devices` keeps its shape (no id); the `installId` is in no log
///   line and no response;
/// - a replay of a lost answer (same attempt) is as before: the same token, no
///   second device; a pairing that fails (wrong code, locked) replaces nothing.
void main() {
  const phone = 'install-0123456789abcdef';
  const other = 'install-fedcba9876543210';

  Future<List<Map<String, Object?>>> listed(ServeRig rig) async =>
      ((await rig.send('GET', rig.control('/control/devices'),
                  headers: rig.secret))
              .map['devices']! as List)
          .cast<Map<String, Object?>>();

  List<Map<String, Object?>> entries(ServeRig rig) =>
      ((jsonDecode(File(rig.devicesFile).readAsStringSync())
              as Map<String, Object?>)['devices']! as List)
          .cast<Map<String, Object?>>();

  Future<int> session(ServeRig rig, String token) async => (await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '${rig.server.rev}'}),
        headers: rig.bearer(token),
      ))
          .status;

  group('pairing again with the same installId', () {
    test('replaces the phone: one entry, the old token is dead', () async {
      final rig = await ServeRig.start();
      final first = await rig.pair(installId: phone);
      final second = await rig.pair(installId: phone);
      final third = await rig.pair(installId: phone);
      expect(first, isNot(second));
      expect(entries(rig), hasLength(1));
      expect(rig.server.pairedDevices, hasLength(1));
      expect(await listed(rig), hasLength(1));
      expect(await session(rig, first), 403);
      expect(await session(rig, second), 403);
      expect(await session(rig, third), anyOf(200, 204));
    });

    test('the entry has the new token hash, details and times', () async {
      final rig = await ServeRig.start();
      final first = await rig.pair(
          model: 'Old model',
          installId: phone,
          shellVersionName: '3.50.0-perch-371f77202a73-t00000001');
      final before = entries(rig).single;
      rig.clock.advance(const Duration(hours: 2));
      rig.server.issuePairingCode();
      final second = await rig.pair(
        model: 'New model',
        installId: phone,
        shellVersionName: '3.50.0-perch-371f77202a73-t00000002',
      );
      final entry = entries(rig).single;
      expect(entry['id'], before['id'], reason: 'the same phone, the same id');
      expect(entry['model'], 'New model');
      expect(entry['shellVersionName'], '3.50.0-perch-371f77202a73-t00000002');
      expect(entry['tokenSha256'], sha256Hex(utf8.encode(second)));
      expect(entry['tokenSha256'], isNot(sha256Hex(utf8.encode(first))));
      expect(entry['installId'], phone);
      expect(DateTime.parse(entry['pairedAt']! as String), rig.clock.now);
      expect(DateTime.parse(entry['lastSeen']! as String), rig.clock.now);
      expect(
          DateTime.parse(before['pairedAt']! as String), isNot(rig.clock.now));
    });

    test('it keeps its position among the phones', () async {
      final rig = await ServeRig.start();
      await rig.pair(model: 'a', installId: 'install-aaaaaaaaaaaaaaaa');
      await rig.pair(model: 'b', installId: phone);
      await rig.pair(model: 'c', installId: 'install-cccccccccccccccc');
      await rig.pair(model: 'b2', installId: phone);
      expect(entries(rig).map((e) => e['model']).toList(),
          <String>['a', 'b2', 'c']);
      expect((await listed(rig)).map((d) => d['model']).toList(),
          <String>['a', 'b2', 'c']);
    });

    test('its old status is gone', () async {
      final rig = await ServeRig.start();
      final first = await rig.pair(installId: phone);
      await rig.postStatus(
        first,
        const DeviceStatus(projectId: 'p', rev: 1, state: DeviceState.running),
      );
      expect((await listed(rig)).single['status'], isNotNull);
      await rig.pair(installId: phone);
      expect((await listed(rig)).single['status'], isNull);
    });

    test('the other phones are untouched', () async {
      final rig = await ServeRig.start();
      final a = await rig.pair(model: 'a', installId: other);
      await rig.pair(model: 'b', installId: phone);
      await rig.pair(model: 'b', installId: phone);
      expect(await session(rig, a), anyOf(200, 204));
      expect(entries(rig), hasLength(2));
    });

    test('a replay of a lost answer is the same token and no change', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      final answer = await rig.postPair(
          code: code, attemptId: 'install-replay-attempt-1', installId: phone);
      final again = await rig.postPair(
          code: code, attemptId: 'install-replay-attempt-1', installId: phone);
      expect(again.status, 200);
      expect(PairResponse.fromJson(again.json).token,
          PairResponse.fromJson(answer.json).token);
      expect(entries(rig), hasLength(1));
    });

    test('a failed pairing replaces nothing', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(installId: phone);
      final wrong = await rig.postPair(code: 'AAAAAA', installId: phone);
      expect(wrong.status, 403);
      expect(await session(rig, token), anyOf(200, 204));
      expect(entries(rig).single['tokenSha256'], sha256Hex(utf8.encode(token)));
    });
  });

  group('without a match a pairing adds a phone, as before', () {
    test('no installId', () async {
      final rig = await ServeRig.start();
      await rig.pair();
      await rig.pair();
      expect(entries(rig), hasLength(2));
      expect(entries(rig).first.containsKey('installId'), isFalse);
    });

    test('another installId, or one and then none', () async {
      final rig = await ServeRig.start();
      await rig.pair(installId: phone);
      await rig.pair(installId: other);
      await rig.pair();
      await rig.pair(installId: phone);
      expect(entries(rig), hasLength(3));
    });
  });

  group('a restarted server', () {
    test('knows the phone once, and the next pairing still replaces', () async {
      final first = await ServeRig.start();
      final old = await first.pair(installId: phone);
      await first.pair(installId: phone);
      await first.server.close();

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect(await listed(second), hasLength(1));
      expect(await session(second, old), 403);
      final fresh = await second.pair(installId: phone);
      expect(entries(second), hasLength(1));
      expect(await session(second, fresh), anyOf(200, 204));
      expect(entries(second).single['installId'], phone);
    });

    test('an entry with an invalid installId is skipped with a warning',
        () async {
      final first = await ServeRig.start();
      await first.pair(model: 'good', installId: phone);
      await first.pair(model: 'bad', installId: other);
      await first.server.close();
      final file = File(first.devicesFile);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      ((json['devices']! as List)[1] as Map<String, Object?>)['installId'] = 7;
      file.writeAsStringSync(jsonEncode(json));

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect((await listed(second)).map((d) => d['model']).toList(),
          <String>['good']);
      expect(
          second.logs.where((l) => l.contains(first.devicesFile)), isNotEmpty);
    });

    test('a file written before installIds loads as it did', () async {
      final first = await ServeRig.start();
      await first.pair(model: 'old');
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect(await listed(second), hasLength(1));
      await second.pair(installId: phone);
      expect(entries(second), hasLength(2));
    });
  });

  group('the installId stays private', () {
    test('/control/devices has its old shape', () async {
      final rig = await ServeRig.start();
      await rig.pair(installId: phone);
      final d = (await listed(rig)).single;
      expect(d.keys.toSet(), <String>{
        'id',
        'model',
        'androidSdk',
        'shellVersionName',
        'status',
        'lastSeen',
      });
      expect(jsonEncode(await listed(rig)), isNot(contains(phone)));
    });

    test('it is in no log line and no pairing answer', () async {
      final rig = await ServeRig.start();
      final answer = await rig.postPair(installId: phone);
      await rig.postPair(installId: phone);
      await rig.postPair(code: 'AAAAAA', installId: phone);
      expect(answer.text, isNot(contains(phone)));
      for (final line in rig.logs) {
        expect(line, isNot(contains(phone)));
      }
    });
  });
}
