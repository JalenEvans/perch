import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/serve_rig.dart';

/// S1/S2: what devices report, and what the control API (the laptop side:
/// `perch wifi install`, `runDebug`, `forwardPort`) reads. Also `serve.json`.
///
/// `POST /v1/status` (Bearer) with a `DeviceStatus`: 204 and the server keeps
/// the LATEST one received per device (a device is a paired token); invalid
/// body: 400 `{"error": "bad_request", "message": ...}`; GET: 405.
///
/// Control API (own loopback listener, own port, `X-Perch-Secret`: 401 without,
/// 403 wrong):
/// - `GET /control/devices`: 200 `{"devices": [{"model", "androidSdk",
///   "shellVersionName", "status": <DeviceStatus JSON or null>, "lastSeen":
///   <UTC ISO-8601 of the last request of that device>}]}` in pairing order;
///   never a token or the secret;
/// - `GET /control/status?since=<rev>`: 200 `{"device": {"model", "androidSdk",
///   "shellVersionName"}, "status": <DeviceStatus>}` for a device whose latest
///   status has `rev >= since`, `state == running` and a `vmServiceUri`; if
///   several do, the one that reported most recently. Otherwise held for
///   `longPollTimeout` and 204; released as soon as a status qualifies. `since`
///   is required, a non-negative int: 400 otherwise.
///
/// `serve.json` (`PerchServeConfig.stateFile`): written by `start()` with
/// `{"port": <controlPort>, "secret": <controlSecret>}` (parent directories
/// created, an old file overwritten; owner-only, mode 0600, on POSIX), removed
/// by `close()`. `ServeState({port, secret})` and `Future<ServeState?>
/// readServeState(String path)` (null when the file is missing or is not
/// such a JSON object) read it; `String serveStatePath({environment,
/// operatingSystem})` is `<home>/.perch/serve.json` (`HOME`, `USERPROFILE` on
/// Windows, names case-insensitive there); no home: `ServeException`.
DeviceStatus status({
  String projectId = '3f9a1c2b',
  int rev = 1,
  DeviceState state = DeviceState.running,
  String? vm = 'http://192.168.1.50:41234/AbC=/',
  String? message,
}) =>
    DeviceStatus(
      projectId: projectId,
      rev: rev,
      state: state,
      vmServiceUri: vm,
      message: message,
    );

void main() {
  group('POST /v1/status', () {
    test('204, and the device shows it', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final posted = status(rev: 2);
      final response = await rig.postStatus(token, posted);
      expect(response.status, 204);
      expect(response.bytes, isEmpty);

      final devices = await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.secret,
      );
      final entry = (devices.map['devices']! as List).single as Map;
      expect(entry['status'], posted.toJson());
    });

    test('the latest one received wins, not the highest rev', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 5));
      await rig.postStatus(
          token, status(rev: 3, state: DeviceState.syncing, vm: null));
      final devices = await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.secret,
      );
      final entry = (devices.map['devices']! as List).single as Map;
      expect((entry['status'] as Map)['rev'], 3);
      expect((entry['status'] as Map)['state'], 'syncing');
    });

    test('every state is accepted', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      for (final state in DeviceState.values) {
        final response = await rig.postStatus(
          token,
          status(state: state, vm: null, message: 'm'),
        );
        expect(response.status, 204, reason: state.name);
      }
    });

    test('an invalid body: 400', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      for (final body in <Object?>[
        <String, Object?>{},
        <String, Object?>{
          'protocolVersion': 1,
          'projectId': 'p',
          'rev': 1,
          'state': 'flying'
        },
        <String, Object?>{
          'protocolVersion': 2,
          'projectId': 'p',
          'rev': 1,
          'state': 'running'
        },
        <Object?>[],
        'text',
      ]) {
        final response = await rig.send(
          'POST',
          rig.main('/v1/status'),
          json: body,
          headers: rig.bearer(token),
        );
        expect(response.status, 400, reason: jsonEncode(body));
        expect(response.error, 'bad_request');
      }
      final text = await rig.send(
        'POST',
        rig.main('/v1/status'),
        bodyText: 'not json',
        headers: rig.bearer(token),
      );
      expect(text.status, 400);
    });

    test('an invalid body changes nothing', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 4));
      await rig.send(
        'POST',
        rig.main('/v1/status'),
        bodyText: '{',
        headers: rig.bearer(token),
      );
      final devices = await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.secret,
      );
      expect(((devices.map['devices']! as List).single as Map)['status'],
          containsPair('rev', 4));
    });

    test('GET is not allowed', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final response = await rig.send(
        'GET',
        rig.main('/v1/status'),
        headers: rig.bearer(token),
      );
      expect(response.status, 405);
    });
  });

  group('GET /control/devices', () {
    Future<List<Map<String, Object?>>> devices(ServeRig rig) async {
      final response = await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.secret,
      );
      expect(response.status, 200);
      return (response.map['devices']! as List).cast<Map<String, Object?>>();
    }

    test('none paired: an empty list', () async {
      final rig = await ServeRig.start();
      expect(await devices(rig), isEmpty);
    });

    test('a paired device, with no status yet', () async {
      final rig = await ServeRig.start();
      await rig.pair(model: 'SM-S936U');
      final list = await devices(rig);
      expect(list, hasLength(1));
      expect(list.single['model'], 'SM-S936U');
      expect(list.single['androidSdk'], 36);
      expect(list.single['shellVersionName'],
          '3.50.0-perch-371f77202a73-t65d7b7ea');
      expect(list.single['status'], isNull);
      expect(list.single.containsKey('status'), isTrue);
    });

    test('in pairing order, each with its own status', () async {
      final rig = await ServeRig.start();
      final first = await rig.pair(model: 'first');
      final second = await rig.pair(model: 'second');
      await rig.postStatus(second, status(rev: 2));
      await rig.postStatus(
          first, status(rev: 1, state: DeviceState.launcher, vm: null));
      final list = await devices(rig);
      expect(list.map((d) => d['model']).toList(), <String>['first', 'second']);
      expect((list[0]['status']! as Map)['state'], 'launcher');
      expect((list[1]['status']! as Map)['rev'], 2);
    });

    test('lastSeen is the clock at the last request of that device', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      rig.clock.advance(const Duration(minutes: 3));
      await rig.postStatus(token, status());
      final seen =
          DateTime.parse((await devices(rig)).single['lastSeen']! as String);
      expect(seen.isUtc, isTrue);
      expect(seen, rig.clock.now);
    });

    test('never a token or the secret', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.postStatus(token, status());
      final text = (await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.secret,
      ))
          .text;
      expect(text, isNot(contains(token)));
      expect(text, isNot(contains(rig.server.controlSecret)));
      expect(text.toLowerCase(), isNot(contains('token')));
    });

    test('the secret is required', () async {
      final rig = await ServeRig.start();
      expect(
          (await rig.send('GET', rig.control('/control/devices'))).status, 401);
      expect(
        (await rig.send(
          'GET',
          rig.control('/control/devices'),
          headers: <String, String>{'x-perch-secret': 'wrong'},
        ))
            .status,
        403,
      );
    });

    test('is not on the device port', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      for (final headers in <Map<String, String>>[
        rig.secret,
        rig.bearer(token)
      ]) {
        final response = await rig.send('GET', rig.main('/control/devices'),
            headers: headers);
        expect(response.status, 404);
      }
    });
  });

  group('GET /control/status', () {
    Future<Resp> ask(ServeRig rig, String since) => rig.send(
          'GET',
          rig.control('/control/status', <String, String>{'since': since}),
          headers: rig.secret,
        );

    test('a running device with a VM service for that rev', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair(model: 'SM-S936U');
      await rig.postStatus(token, status(rev: 3));
      final response = await ask(rig, '3');
      expect(response.status, 200);
      expect((response.map['device']! as Map)['model'], 'SM-S936U');
      expect(DeviceStatus.fromJson(response.map['status']), status(rev: 3));
    });

    test('a later rev also qualifies', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 9));
      expect((await ask(rig, '3')).status, 200);
    });

    test('an older rev does not: held, then 204', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(milliseconds: 300),
      );
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 2));
      final watch = Stopwatch()..start();
      final response = await ask(rig, '3');
      expect(response.status, 204);
      expect(response.bytes, isEmpty);
      expect(watch.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 250)));
    });

    test('syncing, launcher and error do not qualify', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(milliseconds: 200),
      );
      final token = await rig.pair();
      for (final state in <DeviceState>[
        DeviceState.syncing,
        DeviceState.launcher,
        DeviceState.error,
      ]) {
        await rig.postStatus(token, status(rev: 3, state: state, vm: null));
        expect((await ask(rig, '3')).status, 204, reason: state.name);
      }
    });

    test('running without a VM service URI does not qualify', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(milliseconds: 200),
      );
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 3, vm: null));
      expect((await ask(rig, '3')).status, 204);
    });

    test('a device that restarted into the launcher no longer qualifies',
        () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(milliseconds: 200),
      );
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 3));
      expect((await ask(rig, '3')).status, 200);
      await rig.postStatus(
          token, status(rev: 3, state: DeviceState.launcher, vm: null));
      expect((await ask(rig, '3')).status, 204);
    });

    test('a status that arrives during the wait releases it', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(seconds: 5),
      );
      final token = await rig.pair();
      final waiting = ask(rig, '2');
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await rig.postStatus(token, status(rev: 1));
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await rig.postStatus(
          token, status(rev: 2, vm: 'http://10.0.0.7:5555/x=/'));
      final response = await waiting.timeout(const Duration(seconds: 3));
      expect(response.status, 200);
      expect(
        DeviceStatus.fromJson(response.map['status']).vmServiceUri,
        'http://10.0.0.7:5555/x=/',
      );
    });

    test('several qualify: the one that reported last', () async {
      final rig = await ServeRig.start();
      final first = await rig.pair(model: 'first');
      final second = await rig.pair(model: 'second');
      await rig.postStatus(first, status(rev: 3, vm: 'http://1.1.1.1:1/a=/'));
      await rig.postStatus(second, status(rev: 3, vm: 'http://2.2.2.2:2/b=/'));
      expect(
          (await ask(rig, '3')).map['device'], containsPair('model', 'second'));
      await rig.postStatus(first, status(rev: 3, vm: 'http://1.1.1.1:1/a=/'));
      expect(
          (await ask(rig, '3')).map['device'], containsPair('model', 'first'));
    });

    test('since=0 takes any running device', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 0));
      expect((await ask(rig, '0')).status, 200);
    });

    test('since is required, and a non-negative int', () async {
      final rig = await ServeRig.start();
      for (final since in <String>['abc', '-1', '1.5', '', '1e3']) {
        final response = await ask(rig, since);
        expect(response.status, 400, reason: 'since="$since"');
        expect(response.error, 'bad_request');
      }
      final none = await rig.send(
        'GET',
        rig.control('/control/status'),
        headers: rig.secret,
      );
      expect(none.status, 400);
    });

    test('the secret is required', () async {
      final rig = await ServeRig.start();
      final response = await rig.send(
        'GET',
        rig.control('/control/status', <String, String>{'since': '1'}),
      );
      expect(response.status, 401);
    });

    test('the answer has no token', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.postStatus(token, status(rev: 1));
      final text = (await ask(rig, '1')).text;
      expect(text, isNot(contains(token)));
    });
  });

  group('the control listener', () {
    test('is its own port, on loopback only', () async {
      final rig = await ServeRig.start();
      expect(rig.server.controlPort, isNot(rig.server.port));
      expect(rig.server.controlPort, greaterThan(0));
      expect(rig.server.controlAddress.isLoopback, isTrue);
    });

    test('is on loopback even when the device port is on another address',
        () async {
      // The device port follows the host; the control port never does.
      final rig = await ServeRig.start(host: '127.0.0.1');
      expect(rig.server.controlAddress.address, '127.0.0.1');
    });

    test('unknown control routes: 404', () async {
      final rig = await ServeRig.start();
      final response = await rig.send(
        'GET',
        rig.control('/control/nothing'),
        headers: rig.secret,
      );
      expect(response.status, 404);
      expect(response.error, 'not_found');
    });
  });

  group('serve.json', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('perch_state_'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('written at start with the control port and secret', () async {
      final path = '${dir.path}/perch/serve.json';
      final rig = await ServeRig.start(stateFile: path);
      final json = jsonDecode(File(path).readAsStringSync()) as Map;
      expect(json['port'], rig.server.controlPort);
      expect(json['secret'], rig.server.controlSecret);
    });

    test('the parent directories are created', () async {
      final path = '${dir.path}/a/b/c/serve.json';
      await ServeRig.start(stateFile: path);
      expect(File(path).existsSync(), isTrue);
    });

    test('an old file is overwritten', () async {
      final path = '${dir.path}/serve.json';
      File(path).writeAsStringSync('{"port": 1, "secret": "stale"}');
      final rig = await ServeRig.start(stateFile: path);
      expect((jsonDecode(File(path).readAsStringSync()) as Map)['secret'],
          rig.server.controlSecret);
    });

    test('owner-only on POSIX', () async {
      final path = '${dir.path}/serve.json';
      await ServeRig.start(stateFile: path);
      final mode = File(path).statSync().mode & 511;
      expect(mode, 384, reason: '0600, got ${mode.toRadixString(8)}');
    }, skip: chmodSkip);

    test('removed when the server closes', () async {
      final path = '${dir.path}/serve.json';
      final rig = await ServeRig.start(stateFile: path);
      await rig.server.close();
      expect(File(path).existsSync(), isFalse);
    });

    test('closing twice is fine', () async {
      final path = '${dir.path}/serve.json';
      final rig = await ServeRig.start(stateFile: path);
      await rig.server.close();
      await rig.server.close();
    });

    test('no stateFile: nothing is written', () async {
      final rig = await ServeRig.start();
      expect(rig.server.controlPort, greaterThan(0));
      expect(dir.listSync(), isEmpty);
    });

    test('readServeState reads what start() wrote', () async {
      final path = '${dir.path}/serve.json';
      final rig = await ServeRig.start(stateFile: path);
      final state = await readServeState(path);
      expect(state, isNotNull);
      expect(state!.port, rig.server.controlPort);
      expect(state.secret, rig.server.controlSecret);
    });

    test('readServeState: missing or unusable is null', () async {
      expect(await readServeState('${dir.path}/missing.json'), isNull);
      for (final text in <String>[
        '',
        'nope',
        '[]',
        '{}',
        '{"port": 5}',
        '{"secret": "x"}',
        '{"port": "5", "secret": "x"}',
        '{"port": 5, "secret": 7}',
        '{"port": 0, "secret": "x"}',
        '{"port": 70000, "secret": "x"}',
        '{"port": 5, "secret": ""}',
      ]) {
        final file = File('${dir.path}/bad.json')..writeAsStringSync(text);
        expect(await readServeState(file.path), isNull, reason: text);
      }
    });

    test('readServeState ignores extra keys', () async {
      final file = File('${dir.path}/extra.json')
        ..writeAsStringSync('{"port": 5, "secret": "x", "pid": 42}');
      final state = await readServeState(file.path);
      expect(state!.port, 5);
      expect(state.secret, 'x');
    });
  });

  group('serveStatePath', () {
    test('is <home>/.perch/serve.json', () {
      expect(
        serveStatePath(
          environment: <String, String>{'HOME': '/home/me'},
          operatingSystem: 'linux',
        ),
        '/home/me/.perch/serve.json',
      );
      expect(
        serveStatePath(
          environment: <String, String>{'HOME': '/Users/me'},
          operatingSystem: 'macos',
        ),
        '/Users/me/.perch/serve.json',
      );
    });

    test('on Windows it is USERPROFILE, in any case, and HOME is ignored', () {
      expect(
        serveStatePath(
          environment: <String, String>{
            'UserProfile': r'C:\Users\me',
            'HOME': '/elsewhere',
          },
          operatingSystem: 'windows',
        ),
        endsWith('.perch/serve.json'),
      );
      expect(
        serveStatePath(
          environment: <String, String>{
            'UserProfile': r'C:\Users\me',
            'HOME': '/elsewhere',
          },
          operatingSystem: 'windows',
        ),
        startsWith(r'C:\Users\me'),
      );
    });

    test('no home: a ServeException naming the variable', () {
      expect(
        () => serveStatePath(
          environment: const <String, String>{},
          operatingSystem: 'linux',
        ),
        throwsA(isA<ServeException>()
            .having((e) => e.message, 'message', contains('HOME'))),
      );
      expect(
        () => serveStatePath(
          environment: <String, String>{'HOME': '/x'},
          operatingSystem: 'windows',
        ),
        throwsA(isA<ServeException>()
            .having((e) => e.message, 'message', contains('USERPROFILE'))),
      );
    });
  });

  group('GET /control/session (what `perch wifi run` asks for the revision)',
      () {
    // 200 `{"rev": <n>}`: the current revision (0 when nothing is published
    // yet), without holding the request; the control secret is required.
    Future<Resp> ask(ServeRig rig, {Map<String, String>? headers}) => rig.send(
          'GET',
          rig.control('/control/session'),
          headers: headers ?? rig.secret,
        );

    test('0 before anything is published', () async {
      final rig = await ServeRig.start();
      final response = await ask(rig);
      expect(response.status, 200);
      expect(response.map['rev'], 0);
    });

    test('the revision after each publish, at once', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(seconds: 5),
      );
      for (var n = 1; n <= 2; n++) {
        await rig.publish();
        final watch = Stopwatch()..start();
        final response = await ask(rig);
        expect(response.map['rev'], n);
        expect(watch.elapsed, lessThan(const Duration(seconds: 2)));
      }
    });

    test('the secret is required', () async {
      final rig = await ServeRig.start();
      expect((await ask(rig, headers: const <String, String>{})).status, 401);
      expect(
        (await ask(rig, headers: <String, String>{'x-perch-secret': 'x'}))
            .status,
        403,
      );
    });

    test('is not on the device port', () async {
      final rig = await ServeRig.start();
      final response = await rig.send(
        'GET',
        rig.main('/control/session'),
        headers: rig.secret,
      );
      expect(response.status, 404);
    });

    test('POST is not allowed', () async {
      final rig = await ServeRig.start();
      final response = await rig.send(
        'POST',
        rig.control('/control/session'),
        headers: rig.secret,
      );
      expect(response.status, 405);
    });
  });
}
