import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// Revisions never repeat across `perch serve` runs. A phone that stored
/// `lastRev = 1` from an earlier run polls `since=1`; a restarted serve that
/// counted from 1 again would never hand it its first publish.
///
/// - `PerchServeConfig.revBase` (int?, default null): null is the real
///   behaviour: a publish gets `max(previous rev + 1, the clock's epoch
///   MILLISECONDS)`, so every run's revisions are above every earlier run's
///   (as long as the clock moved on by a millisecond between the runs and
///   serve publishes less than once per millisecond). A number counts from it
///   instead (`revBase: 0`: 1, 2, 3; for tests), nothing clock-based;
/// - nothing published is still rev 0 (`PerchServer.rev`, `GET
///   /control/session`, a poll of `since=0` answers 204);
/// - a rev is a plain integer far above 2^31 (about 1.8e12 now): `since` takes
///   up to 15 digits, which fits.
final DateTime t0 = DateTime.utc(2026, 12, 8, 9, 30);

void main() {
  test('the default is clock based', () {
    // home-ok: only constructed, never started
    expect(PerchServeConfig(host: '127.0.0.1').revBase, isNull); // home-ok
    expect(
        PerchServeConfig(host: '127.0.0.1', revBase: 0).revBase, 0); // home-ok
  });

  group('one run', () {
    test('nothing published is rev 0', () async {
      final rig = await ServeRig.start(timeRevs: true, startAt: t0);
      expect(rig.server.rev, 0);
      final token = await rig.pair();
      final response = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '0'}),
        headers: rig.bearer(token),
      );
      expect(response.status, 204);
    });

    test('the first publish is the clock in epoch milliseconds', () async {
      final rig = await ServeRig.start(timeRevs: true, startAt: t0);
      await rig.publish();
      expect(rig.server.rev, t0.millisecondsSinceEpoch);
      expect(rig.server.rev, greaterThan(1 << 31));
    });

    test('each publish is higher, with a frozen clock and with a moving one',
        () async {
      final rig = await ServeRig.start(timeRevs: true, startAt: t0);
      final revs = <int>[];
      for (var i = 0; i < 3; i++) {
        await rig.publish();
        revs.add(rig.server.rev);
      }
      rig.clock.advance(const Duration(seconds: 5));
      await rig.publish();
      revs.add(rig.server.rev);
      expect(revs, <int>[
        t0.millisecondsSinceEpoch,
        t0.millisecondsSinceEpoch + 1,
        t0.millisecondsSinceEpoch + 2,
        t0.add(const Duration(seconds: 5)).millisecondsSinceEpoch,
      ]);
    });

    test('a clock that goes back never lowers it', () async {
      final rig = await ServeRig.start(timeRevs: true, startAt: t0);
      await rig.publish();
      final first = rig.server.rev;
      rig.clock.advance(const Duration(hours: -2));
      await rig.publish();
      expect(rig.server.rev, first + 1);
    });

    test('a poll with a big since works, and the manifest carries the rev',
        () async {
      final rig = await ServeRig.start(timeRevs: true, startAt: t0);
      final token = await rig.pair();
      await rig.publish();
      final rev = rig.server.rev;
      expect((await rig.manifest(token)).rev, rev);
      final same = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '$rev'}),
        headers: rig.bearer(token),
      );
      expect(same.status, 204);
      final status = await rig.postStatus(
        token,
        DeviceStatus(
          projectId: 'p',
          rev: rev,
          state: DeviceState.running,
          vmServiceUri: 'http://10.0.0.2:1/x=/',
        ),
      );
      expect(status.status, 204);
    });

    test('a number base counts on from it', () async {
      final rig = await ServeRig.start(startAt: t0);
      await rig.publish();
      await rig.publish();
      expect(rig.server.rev, 2);
    });
  });

  group('a restarted serve', () {
    test('its first rev is above every rev of the run before', () async {
      final shared = await ServeRig.start();
      final first = await ServeRig.start(
          timeRevs: true, startAt: t0, devicesFile: shared.devicesFile);
      for (var i = 0; i < 50; i++) {
        await first.publish();
      }
      final last = first.server.rev;
      await first.server.close();
      final second = await ServeRig.start(
        timeRevs: true,
        startAt: t0.add(const Duration(seconds: 1)),
        devicesFile: shared.devicesFile,
      );
      await second.publish();
      expect(second.server.rev, greaterThan(last));
    });

    test('a phone that kept an old rev takes the new first publish', () async {
      final shared = await ServeRig.start();
      final first = await ServeRig.start(
          timeRevs: true, startAt: t0, devicesFile: shared.devicesFile);
      final token = await first.pair();
      await first.publish();
      final old = first.server.rev;
      await first.server.close();

      final second = await ServeRig.start(
        timeRevs: true,
        startAt: t0.add(const Duration(seconds: 1)),
        devicesFile: shared.devicesFile,
      );
      await second.publish();
      expect(second.server.rev, isNot(old));
      final response = await second.send(
        'GET',
        second.main('/v1/session', <String, String>{'since': '$old'}),
        headers: second.bearer(token),
      );
      expect(response.status, 200, reason: 'since=$old is not the rev now');
      expect(SessionManifest.fromJson(response.json).rev, second.server.rev);
    });

    test('and one that kept the old small revs does too', () async {
      final shared = await ServeRig.start();
      final first = await ServeRig.start(
          timeRevs: true, startAt: t0, devicesFile: shared.devicesFile);
      final token = await first.pair();
      await first.server.close();
      final second = await ServeRig.start(
        timeRevs: true,
        startAt: t0.add(const Duration(seconds: 1)),
        devicesFile: shared.devicesFile,
      );
      await second.publish();
      for (final since in <int>[1, 2, 7]) {
        final response = await second.send(
          'GET',
          second.main('/v1/session', <String, String>{'since': '$since'}),
          headers: second.bearer(token),
        );
        expect(response.status, 200, reason: 'since=$since');
      }
    });
  });
}
