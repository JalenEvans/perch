import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// The escalating cooldown after a lock (`PerchServer`, `PerchServeConfig`),
/// so that a LAN attacker cannot force `maxPairingAttempts` guesses per code
/// change once a second.
///
/// When the `maxPairingAttempts`-th wrong code locks pairing, the server counts
/// a LOCK (`int pairingLockCount`, the k-th since the last successful pairing)
/// and starts a cooldown of `pairingLockCooldown` (default 30 s) x 2^(k-1),
/// never more than `pairingLockCooldownMax` (default 10 min), by the injected
/// clock: 30 s, 1 min, 2 min, 4 min, 8 min, 10 min, 10 min, ...
/// - `DateTime? pairingReopensAt`: when the cooldown ends (the clock's time of
///   the lock plus the cooldown), null when there is none or it is over;
/// - until then every `POST /v1/pair` that is not a replay of a lost reply is
///   429 `{"error": "locked"}` with a `Retry-After` header of the seconds left
///   (rounded up), WHATEVER the code (the right one too, a fresh one issued by
///   `issuePairingCode()` too): not a wrong try, not logged as one, nothing
///   consumed (the code and the devices are as they were). The cooldown is
///   checked before the code's expiry;
/// - `issuePairingCode()` still clears the wrong-try count (and
///   `pairingLocked`), but not the cooldown: after it, wrong codes count again
///   once the cooldown is over (so tries made during it never add up);
/// - the cooldown is over exactly when the clock reaches `pairingReopensAt`;
/// - a successful pairing sets the lock count back to 0 (a replay of one does
///   not); the next lock starts again at the base cooldown;
/// - a replay (same attemptId, used code, inside `pairReplayWindow`) works
///   during the cooldown, as before.
void main() {
  const base = Duration(seconds: 30);

  /// Five wrong tries (403 each), as the command's polling would see them.
  Future<void> lockIt(ServeRig rig) async {
    final bad = rig.server.currentPairingCode == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
    for (var i = 0; i < 5; i++) {
      expect((await rig.postPair(code: bad)).status, 403, reason: 'try $i');
    }
  }

  group('the config', () {
    test('defaults: 30 seconds, capped at 10 minutes', () {
      final config = PerchServeConfig(host: '127.0.0.1'); // home-ok: no I/O
      expect(config.pairingLockCooldown, base);
      expect(config.pairingLockCooldownMax, const Duration(minutes: 10));
    });

    test('both can be set', () {
      final config = PerchServeConfig(
        host: '127.0.0.1',
        devicesFile: null,
        pairingLockCooldown: const Duration(seconds: 5),
        pairingLockCooldownMax: const Duration(seconds: 20),
      );
      expect(config.pairingLockCooldown, const Duration(seconds: 5));
      expect(config.pairingLockCooldownMax, const Duration(seconds: 20));
    });
  });

  group('the first lock', () {
    test('counts one lock and sets the reopening time', () async {
      final rig = await ServeRig.start();
      expect(rig.server.pairingLockCount, 0);
      expect(rig.server.pairingReopensAt, isNull);
      await lockIt(rig);
      expect(rig.server.pairingLockCount, 1);
      expect(rig.server.pairingReopensAt, rig.clock.now.add(base));
    });

    test('four wrong tries are no lock', () async {
      final rig = await ServeRig.start();
      final bad =
          rig.server.currentPairingCode == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
      for (var i = 0; i < 4; i++) {
        await rig.postPair(code: bad);
      }
      expect(rig.server.pairingLockCount, 0);
      expect(rig.server.pairingReopensAt, isNull);
    });

    test('the lock is counted once, however many tries follow', () async {
      final rig = await ServeRig.start();
      await lockIt(rig);
      for (var i = 0; i < 10; i++) {
        await rig.postPair(code: 'AAAAAA');
      }
      expect(rig.server.pairingLockCount, 1);
      expect(rig.server.pairingReopensAt, rig.clock.now.add(base));
    });

    test('a fresh code is refused during the cooldown, whatever the code',
        () async {
      final rig = await ServeRig.start();
      await lockIt(rig);
      final code = rig.server.issuePairingCode();
      expect(rig.server.pairingLocked, isFalse, reason: 'the count is clean');
      for (final tryCode in <String?>[code, 'AAAAAA', null]) {
        final response = await rig.postPair(code: tryCode);
        expect(response.status, 429, reason: '$tryCode');
        expect(response.error, 'locked');
      }
      rig.clock.advance(const Duration(seconds: 29));
      expect((await rig.postPair(code: code)).status, 429);
    });

    test('the refusals are not tries and consume nothing', () async {
      final rig = await ServeRig.start();
      await lockIt(rig);
      final code = rig.server.issuePairingCode();
      final logged = rig.logs.length;
      for (var i = 0; i < 12; i++) {
        expect((await rig.postPair(code: 'AAAAAA')).status, 429);
        expect((await rig.postPair(code: code)).status, 429);
      }
      expect(rig.server.pairingLocked, isFalse);
      expect(rig.server.currentPairingCode, code);
      expect(rig.server.pairedDevices, isEmpty);
      expect(rig.server.pairingLockCount, 1);
      expect(rig.logs.skip(logged).where((l) => l.contains('Wrong')), isEmpty);
      rig.clock.advance(const Duration(seconds: 31));
      // Wrong tries made during the cooldown never added up: four more are
      // fine and the right code still pairs.
      for (var i = 0; i < 4; i++) {
        expect((await rig.postPair(code: 'AAAAAA')).status, 403);
      }
      expect((await rig.postPair(code: code)).status, 200);
    });

    test('it reopens when the cooldown is over', () async {
      final rig = await ServeRig.start();
      await lockIt(rig);
      final code = rig.server.issuePairingCode();
      rig.clock.advance(const Duration(seconds: 31));
      expect(rig.server.pairingReopensAt, isNull);
      expect((await rig.postPair(code: code)).status, 200);
    });

    test('Retry-After is the seconds left, rounded up', () async {
      final rig = await ServeRig.start();
      await lockIt(rig);
      rig.server.issuePairingCode();
      Future<String?> retryAfter() async =>
          (await rig.postPair()).headers['retry-after'];
      expect(await retryAfter(), '30');
      rig.clock.advance(const Duration(seconds: 10));
      expect(await retryAfter(), '20');
      rig.clock.advance(const Duration(milliseconds: 19500));
      expect(await retryAfter(), '1');
    });

    test('the cooldown is checked before the code expires', () async {
      final rig = await ServeRig.start(
        pairingTtl: const Duration(seconds: 10),
      );
      await lockIt(rig);
      rig.server.issuePairingCode();
      rig.clock.advance(const Duration(seconds: 11));
      expect((await rig.postPair()).status, 429, reason: 'not 410 expired');
      rig.clock.advance(const Duration(seconds: 30));
      rig.server.issuePairingCode();
      expect((await rig.postPair()).status, 200);
    });
  });

  group('escalation', () {
    test('30 s, 1 min, 2 min, 4 min, 8 min, then 10 min', () async {
      final rig = await ServeRig.start();
      const expected = <Duration>[
        Duration(seconds: 30),
        Duration(minutes: 1),
        Duration(minutes: 2),
        Duration(minutes: 4),
        Duration(minutes: 8),
        Duration(minutes: 10),
        Duration(minutes: 10),
        Duration(minutes: 10),
      ];
      for (var k = 1; k <= expected.length; k++) {
        rig.server.issuePairingCode();
        await lockIt(rig);
        expect(rig.server.pairingLockCount, k, reason: 'lock $k');
        expect(
          rig.server.pairingReopensAt,
          rig.clock.now.add(expected[k - 1]),
          reason: 'lock $k',
        );
        final code = rig.server.issuePairingCode();
        // Just before it is over: still refused, even the right code.
        rig.clock.advance(expected[k - 1] - const Duration(seconds: 1));
        expect((await rig.postPair(code: code)).status, 429, reason: 'lock $k');
        // Just after: open (and the wrong tries lock again for the next k).
        rig.clock.advance(const Duration(seconds: 2));
        expect(rig.server.pairingReopensAt, isNull);
      }
    });

    test('the base and the cap are configurable', () async {
      final rig = await ServeRig.start(
        pairingLockCooldown: const Duration(seconds: 10),
        pairingLockCooldownMax: const Duration(seconds: 25),
      );
      for (final seconds in <int>[10, 20, 25, 25]) {
        rig.server.issuePairingCode();
        await lockIt(rig);
        expect(rig.server.pairingReopensAt,
            rig.clock.now.add(Duration(seconds: seconds)));
        rig.server.issuePairingCode();
        rig.clock.advance(Duration(seconds: seconds + 1));
      }
    });

    test('a successful pairing starts it over', () async {
      final rig = await ServeRig.start();
      await lockIt(rig);
      rig.server.issuePairingCode();
      rig.clock.advance(const Duration(seconds: 31));
      await lockIt(rig);
      expect(rig.server.pairingLockCount, 2);
      rig.server.issuePairingCode();
      rig.clock.advance(const Duration(minutes: 1, seconds: 1));
      expect((await rig.postPair()).status, 200);
      expect(rig.server.pairingLockCount, 0);
      expect(rig.server.pairingReopensAt, isNull);
      await lockIt(rig);
      expect(rig.server.pairingLockCount, 1);
      expect(rig.server.pairingReopensAt, rig.clock.now.add(base));
    });
  });

  group('a replay during the cooldown', () {
    test('still gets the same answer and changes nothing', () async {
      final rig = await ServeRig.start();
      final used = rig.server.currentPairingCode;
      const attempt = 'attempt-replay-0000001';
      final first = await rig.postPair(attemptId: attempt);
      expect(first.status, 200);
      final token = PairResponse.fromJson(first.json).token;
      await lockIt(rig);
      expect(rig.server.pairingLockCount, 1);
      rig.server.issuePairingCode();
      expect((await rig.postPair()).status, 429);
      final again = await rig.postPair(code: used, attemptId: attempt);
      expect(again.status, 200, reason: again.text);
      expect(PairResponse.fromJson(again.json).token, token);
      expect(rig.server.pairedDevices, hasLength(1));
      expect(rig.server.pairingLockCount, 1, reason: 'a replay is no pairing');
      expect(rig.server.pairingReopensAt, isNotNull);
    });
  });
}
