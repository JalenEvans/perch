import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// A phone says what it is running now (A1, A5): after a reinstall its pairing
/// stays but its build changed.
///
/// - every authorized `/v1` request may carry `X-Perch-Shell: <versionName>`
///   (1..128 printable ASCII) and `X-Perch-App: <applicationId>` (a valid
///   Android package). A valid one replaces the device's `shellVersionName` /
///   `appId`; an invalid or missing one changes nothing (the request itself is
///   served as always);
/// - the devices file is rewritten only when something changed; a changed
///   build clears the reported status (before the request itself is handled);
/// - `/control/devices` and `PairedDevice` expose `appId` once known;
/// - `String deviceLabel({required String model, required String
///   shellVersionName, String? appId, DateTime? lastSeen, required DateTime
///   now})` (exported): `<model> (<appId>, project|generic shell, seen <age>)`,
///   leaving out what is unknown; the kind is from the `-p`/`-t` suffix; with
///   no kind and no appId the bare model. Age: `just now` under a minute, then
///   `N min ago`, `N h ago` (under a day), `N d ago`.
const String oldShell = '3.50.0-perch-371f77202a73-t65d7b7ea';
const String newShell = '3.50.0-perch-371f77202a73-p49e1d99b';

Future<Resp> poll(ServeRig rig, String token, {String? shell, String? app}) =>
    rig.send(
      'GET',
      rig.main('/v1/session', <String, String>{'since': '${rig.server.rev}'}),
      headers: <String, String>{
        ...rig.bearer(token),
        if (shell != null) 'x-perch-shell': shell,
        if (app != null) 'x-perch-app': app,
      },
    );

Future<Map<String, Object?>> listed(ServeRig rig) async => ((await rig
            .send('GET', rig.control('/control/devices'), headers: rig.secret))
        .map['devices']! as List)
    .single as Map<String, Object?>;

Map<String, Object?> stored(ServeRig rig) =>
    ((jsonDecode(File(rig.devicesFile).readAsStringSync())
            as Map<String, Object?>)['devices']! as List)
        .single as Map<String, Object?>;

void main() {
  group('the headers update the phone', () {
    test('the new build and app, in the list and the file', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(shellVersionName: oldShell);
      await poll(rig, token, shell: newShell, app: 'com.example.app');
      expect((await listed(rig))['shellVersionName'], newShell);
      expect((await listed(rig))['appId'], 'com.example.app');
      expect(stored(rig)['shellVersionName'], newShell);
      expect(stored(rig)['appId'], 'com.example.app');
      expect(rig.server.pairedDevices.single.info.shellVersionName, newShell);
      expect(rig.server.pairedDevices.single.appId, 'com.example.app');
    });

    test('they survive a restart', () async {
      final first = await ServeRig.start();
      final token = await first.pair(shellVersionName: oldShell);
      await poll(first, token, shell: newShell, app: 'com.example.app');
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect((await listed(second))['shellVersionName'], newShell);
      expect((await listed(second))['appId'], 'com.example.app');
    });

    test('no header changes nothing, and no appId key appears', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(shellVersionName: oldShell);
      await poll(rig, token);
      expect((await listed(rig))['shellVersionName'], oldShell);
      expect((await listed(rig)).containsKey('appId'), isFalse);
      expect(stored(rig).containsKey('appId'), isFalse);
    });

    test('invalid values are ignored one by one; the request is served',
        () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(shellVersionName: oldShell);
      for (final (shell, app) in <(String, String)>[
        ('', ''),
        ('v' * 129, 'a.${'b' * 260}'),
        ('1.0\tx', 'nodots'),
        ('a\tb', 'com.app;end'),
      ]) {
        final response = await poll(rig, token, shell: shell, app: app);
        expect(response.status, anyOf(200, 204), reason: '$shell $app');
        expect((await listed(rig))['shellVersionName'], oldShell);
        expect((await listed(rig)).containsKey('appId'), isFalse);
      }
      await poll(rig, token, shell: newShell, app: 'nodots');
      expect((await listed(rig))['shellVersionName'], newShell);
    });

    test('an unknown token changes nothing', () async {
      final rig = await ServeRig.start();
      await rig.pair(shellVersionName: oldShell);
      final response = await poll(rig, 'A' * 43, shell: newShell);
      expect(response.status, 403);
      expect((await listed(rig))['shellVersionName'], oldShell);
    });

    test('the file is written only when something changed', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(shellVersionName: oldShell);
      await poll(rig, token, shell: newShell, app: 'com.example.app');
      final past = DateTime.utc(2020);
      File(rig.devicesFile).setLastModifiedSync(past);
      rig.clock.advance(const Duration(minutes: 3));
      await poll(rig, token, shell: newShell, app: 'com.example.app');
      await poll(rig, token);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        File(rig.devicesFile).lastModifiedSync().toUtc(),
        past,
        reason: 'not rewritten',
      );
    });

    test('a new build clears the status; the same one keeps it', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(shellVersionName: oldShell);
      const running =
          DeviceStatus(projectId: 'p', rev: 1, state: DeviceState.launcher);
      await rig.postStatus(token, running);
      await poll(rig, token, shell: oldShell, app: 'com.example.app');
      expect((await listed(rig))['status'], isNotNull);
      await poll(rig, token, shell: newShell);
      expect((await listed(rig))['status'], isNull);
    });

    test('a status that comes with the new build is kept', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(shellVersionName: oldShell);
      await rig.send(
        'POST',
        rig.main('/v1/status'),
        json: const DeviceStatus(
                projectId: 'p', rev: 1, state: DeviceState.launcher)
            .toJson(),
        headers: <String, String>{
          ...rig.bearer(token),
          'x-perch-shell': newShell,
        },
      );
      expect((await listed(rig))['status'], isNotNull);
      expect((await listed(rig))['shellVersionName'], newShell);
    });

    test('the installId is still nowhere', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(installId: 'install-0123456789abcdef');
      await poll(rig, token, shell: newShell, app: 'com.example.app');
      expect(jsonEncode(await listed(rig)),
          isNot(contains('install-0123456789abcdef')));
      expect(stored(rig)['installId'], 'install-0123456789abcdef');
    });
  });

  group('stopping saves when the phones were last seen', () {
    // `close()` writes the devices file when something in it changed since the
    // last write (a `lastSeen` moved on); otherwise it is left alone. A server
    // that never started writes nothing.
    DateTime seen(ServeRig rig) =>
        DateTime.parse(stored(rig)['lastSeen']! as String);

    test('a restarted server knows when', () async {
      final first = await ServeRig.start();
      final token = await first.pair();
      first.clock.advance(const Duration(hours: 5));
      await poll(first, token);
      final last = first.clock.now;
      expect(seen(first), isNot(last), reason: 'not written on every request');
      first.clock.advance(const Duration(minutes: 7));
      await first.server.close();
      expect(seen(first), last);

      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect(second.server.pairedDevices.single.lastSeen, last);
    });

    test('a phone held in a poll is seen when serve stops', () async {
      final rig =
          await ServeRig.start(longPollTimeout: const Duration(seconds: 15));
      final token = await rig.pair();
      final held = poll(rig, token).then<void>((_) {}, onError: (Object _) {});
      // Only a held poll makes serve report a phone as seen "now": move the
      // clock a second at a time until it does, so the poll is known to be held.
      var registered = false;
      for (var i = 0; i < 300 && !registered; i++) {
        rig.clock.advance(const Duration(seconds: 1));
        final seenNow =
            DateTime.parse((await listed(rig))['lastSeen']! as String);
        registered = seenNow == rig.clock.now;
        if (!registered) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      }
      expect(registered, isTrue, reason: 'the poll was never held');
      rig.clock.advance(const Duration(minutes: 2));
      await rig.server.close();
      await held;
      expect(seen(rig), rig.clock.now);
    });

    test('nothing changed: the file is left alone', () async {
      final rig = await ServeRig.start();
      await rig.pair();
      final past = DateTime.utc(2020);
      File(rig.devicesFile).setLastModifiedSync(past);
      rig.clock.advance(const Duration(hours: 1));
      await rig.server.close();
      await rig.server.close();
      expect(File(rig.devicesFile).lastModifiedSync().toUtc(), past);
    });

    test('no phones: no file appears', () async {
      final rig = await ServeRig.start();
      await rig.server.close();
      expect(File(rig.devicesFile).existsSync(), isFalse);
    });
  });

  group('which phone is which (A8)', () {
    // `/control/devices` gives every phone its `id` (the id of the devices
    // file: from the token, but not the token), so two entries of one model
    // are told apart; `ControlDevice.id`, `PairedDevice.id`.
    test('each phone has an id; it is the file id, never the token', () async {
      final rig = await ServeRig.start();
      final a = await rig.pair(installId: 'install-aaaaaaaaaaaaaaaa');
      await rig.pair(installId: 'install-bbbbbbbbbbbbbbbb');
      final list = ((await rig.send('GET', rig.control('/control/devices'),
                  headers: rig.secret))
              .map['devices']! as List)
          .cast<Map<String, Object?>>();
      final file = ((jsonDecode(File(rig.devicesFile).readAsStringSync())
              as Map<String, Object?>)['devices']! as List)
          .cast<Map<String, Object?>>();
      expect(list.map((d) => d['id']).toSet(), hasLength(2));
      expect(
          list.map((d) => d['id']).toList(), file.map((d) => d['id']).toList());
      expect(jsonEncode(list), isNot(contains(a)));
      expect(rig.server.pairedDevices.map((d) => d.id).toList(),
          list.map((d) => d['id']).toList());
    });

    test('a phone pairing again keeps its id', () async {
      final rig = await ServeRig.start();
      await rig.pair(installId: 'install-aaaaaaaaaaaaaaaa');
      final before = (await listed(rig))['id'];
      await rig.pair(installId: 'install-aaaaaaaaaaaaaaaa');
      expect((await listed(rig))['id'], before);
    });
  });

  group('the host a phone paired with (A9)', () {
    // The devices file keeps `pairedHost`: the host of the request that
    // paired (the `Host` header without its port); a phone that pairs again
    // gets the new one. Not in `/control/devices`.
    test('it is stored at pairing', () async {
      final rig = await ServeRig.start();
      await rig.pair();
      expect(stored(rig)['pairedHost'], '127.0.0.1');
      expect((await listed(rig)).containsKey('pairedHost'), isFalse);
    });

    test('a phone pairing again from another host gets the new one', () async {
      final rig = await ServeRig.start();
      await rig.pair(installId: 'install-aaaaaaaaaaaaaaaa');
      final file = File(rig.devicesFile);
      file.writeAsStringSync(
          file.readAsStringSync().replaceAll('127.0.0.1', '192.168.1.20'));
      await rig.server.close();
      final second = await ServeRig.start(devicesFile: rig.devicesFile);
      await second.pair(installId: 'install-aaaaaaaaaaaaaaaa');
      expect(stored(second)['pairedHost'], '127.0.0.1');
    });

    test('it survives a restart, and an old file without it loads', () async {
      final first = await ServeRig.start();
      await first.pair();
      final file = File(first.devicesFile);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      ((json['devices']! as List).single as Map<String, Object?>)
          .remove('pairedHost');
      file.writeAsStringSync(jsonEncode(json));
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect(await listed(second), isNotNull);
      expect(stored(second).containsKey('pairedHost'), isFalse);
    });
  });

  group('deviceLabel', () {
    final now = DateTime.utc(2026, 12, 8, 12);
    String label({
      String shell = newShell,
      String? app = 'com.x.y',
      Duration? ago = Duration.zero,
    }) =>
        deviceLabel(
          model: 'SM-S936U',
          shellVersionName: shell,
          appId: app,
          lastSeen: ago == null ? null : now.subtract(ago),
          now: now,
        );

    test('app, kind and age', () {
      expect(label(), 'SM-S936U (com.x.y, project shell, seen just now)');
      expect(label(shell: oldShell, app: null),
          'SM-S936U (generic shell, seen just now)');
      expect(label(ago: null), 'SM-S936U (com.x.y, project shell)');
      expect(label(shell: '1.0', ago: null), 'SM-S936U (com.x.y)');
    });

    test('nothing known is the bare model', () {
      expect(label(shell: '1.0', app: null), 'SM-S936U');
    });

    test('the age', () {
      String age(Duration d) =>
          label(ago: d).split(', seen ').last.replaceAll(')', '');
      expect(age(const Duration(seconds: 59)), 'just now');
      expect(age(const Duration(minutes: 1)), '1 min ago');
      expect(age(const Duration(minutes: 59)), '59 min ago');
      expect(age(const Duration(hours: 1)), '1 h ago');
      expect(age(const Duration(hours: 23)), '23 h ago');
      expect(age(const Duration(days: 3)), '3 d ago');
      expect(age(const Duration(seconds: -30)), 'just now');
    });
  });
}
