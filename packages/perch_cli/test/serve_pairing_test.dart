import 'dart:convert';
import 'dart:math';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// S1, S2 and the landing page of `perch serve` (PerchServer, see
/// support/serve_rig.dart for the API).
///
/// A pairing whose answer never arrived (device acceptance bug: the phone's
/// request reached `perch serve` just after the app restarted, before Android
/// let the app use the network; the pairing succeeded, the answer was lost and
/// the single-use code was burnt). The phone now makes an `attemptId` once per
/// pairing attempt and sends it with every try:
/// - a request whose code was already used, from the SAME attemptId that
///   paired with it, within `pairReplayWindow` (a `PerchServeConfig` option,
///   default 5 minutes) of that pairing, is answered 200 with the very same
///   `PairResponse` (same token and server name), whatever the code's own
///   expiry; a replay creates no second device, does not rotate the code
///   again, is not a wrong try (and is not refused by a lockout), is never
///   logged with its attempt id, and does not print `Phone paired` again;
/// - any other request for a used code is what it always was: 403
///   `wrong_code`, counted as a wrong try (another attemptId, the same one with
///   another code, a replay after the window);
/// - a valid current code always pairs normally, whatever the attemptId did
///   before (a new device, a new token);
/// - an invalid `attemptId` (missing, not 16..64 characters of `A-Za-z0-9_-`)
///   is 400 `bad_request` naming `attemptId`, and not a try;
/// - the attemptId is a capability: it is not in `/control/devices` nor in any
///   log line.
///
/// Pairing, `POST /v1/pair` with a `PairRequest`:
/// - the right code: 200 with a `PairResponse` (a fresh well-formed token, the
///   configured server name), JSON. The code is consumed: the server issues a
///   new one (`currentPairingCode` changes) and the old one is just wrong;
/// - wrong code: 403 `{"error": "wrong_code"}`; more than `maxPairingAttempts`
///   (5) wrong tries since the code was issued: 429 `{"error": "locked"}` for
///   every later try, the right code included, until `issuePairingCode()`;
///   (the escalating cooldown after a lock is pinned in serve_cooldown_test.dart:
///   a new code unlocks the count, but pairing stays 429 until it is over);
/// - a code older than `pairingTtl` (10 min, by the injected clock): 410
///   `{"error": "expired"}`;
/// - the code is read like `parsePairingCode` does (lower case, hyphen);
/// - bad JSON, a wrong protocolVersion, a missing field: 400
///   `{"error": "bad_request", "message": ...}`; a body over 64 KiB: 413; GET:
///   405.
///
/// Browsers (a web page the user visits could POST to the LAN address):
/// - `POST /v1/pair` needs `Content-Type: application/json` (any case, a
///   charset or other parameters allowed, nothing else: no type, `text/plain`,
///   a form type and `application/jsonp` are all 415 `unsupported_media_type`),
///   checked after the method (a GET is still 405) and before the body is read;
///   a 415 is not a try, not logged as a wrong code, and consumes nothing;
/// - any request to `/v1` or `/v1/...` that carries an `Origin` header (the
///   phone's client never sends one; browsers do on cross-origin POSTs) is 403
///   `{"error": "forbidden_origin"}` before anything else (before the
///   authorization, so also without a token): not a try, nothing consumed or
///   changed, no `Access-Control-*` header in the answer. Without an `Origin`
///   everything is as before;
/// - `bool PerchServer.pairingLocked`: true once `maxPairingAttempts` wrong
///   tries lock pairing, false again after `issuePairingCode()` (and at the
///   start); a replay never locks.
///
/// Landing page, `GET /c/<CODE>` (only for the current, unexpired code):
/// 200 `text/html` with the `intent://connect?host=<host>&port=<port>&code=<CODE>
/// #Intent;scheme=perch;package=dev.perch.shell;end` link and the code as `K7M-Q3X`;
/// 404 for any other code, 410 for an expired one, 405 for other methods.
///
/// Authorization of the `/v1` routes (session, files, status): no or a
/// malformed `Authorization` header: 401 `{"error": "unauthorized"}` with
/// `WWW-Authenticate: Bearer`; a well-formed token the server did not issue:
/// 403 `{"error": "forbidden"}`. The scheme name is case-insensitive.
void main() {
  group('starting', () {
    test('binds the host and a port, and has a code', () async {
      final rig = await ServeRig.start();
      expect(rig.server.host, '127.0.0.1');
      expect(rig.server.port, greaterThan(0));
      expect(rig.server.address.address, '127.0.0.1');
      expect(parsePairingCode(rig.server.currentPairingCode),
          rig.server.currentPairingCode);
      expect(rig.server.rev, 0);
    });

    test('the landing URL and the connect link carry the code', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      expect(
        rig.server.landingUrl,
        landingUrl(host: '127.0.0.1', port: rig.server.port, code: code),
      );
      expect(
        rig.server.connectLink,
        connectLink(host: '127.0.0.1', port: rig.server.port, code: code),
      );
    });

    test('start() works only once', () async {
      final rig = await ServeRig.start();
      expect(() => rig.server.start(), throwsStateError);
    });
  });

  group('pairing', () {
    test('the right code: a token and the server name', () async {
      final rig = await ServeRig.start(serverName: 'dev-laptop');
      final response = await rig.postPair();
      expect(response.status, 200);
      expect(response.headers['content-type'], contains('application/json'));
      final paired = PairResponse.fromJson(response.json);
      expect(isWellFormedToken(paired.token), isTrue);
      expect(paired.serverName, 'dev-laptop');
    });

    test('every pairing gets its own token', () async {
      final rig = await ServeRig.start();
      final first = await rig.pair();
      final second = await rig.pair(model: 'Pixel 9');
      expect(first, isNot(second));
    });

    test('the code is single use: a new one is issued', () async {
      final rig = await ServeRig.start();
      final used = rig.server.currentPairingCode;
      await rig.pair();
      expect(rig.server.currentPairingCode, isNot(used));
      expect(parsePairingCode(rig.server.currentPairingCode), isNotNull);
    });

    test('the used code is wrong afterwards, and counts as a wrong try',
        () async {
      final rig = await ServeRig.start();
      final used = rig.server.currentPairingCode;
      await rig.pair();
      final again = await rig.postPair(code: used);
      expect(again.status, 403);
      expect(again.error, 'wrong_code');
    });

    test('the new code works', () async {
      final rig = await ServeRig.start();
      await rig.pair();
      expect((await rig.postPair()).status, 200);
    });

    test('a wrong code: 403 wrong_code', () async {
      final rig = await ServeRig.start();
      final wrong =
          rig.server.currentPairingCode == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
      final response = await rig.postPair(code: wrong);
      expect(response.status, 403);
      expect(response.error, 'wrong_code');
      expect(response.headers['content-type'], contains('application/json'));
    });

    test('lower case and a hyphen are read like parsePairingCode does',
        () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      expect(
        (await rig.postPair(code: formatPairingCode(code).toLowerCase()))
            .status,
        200,
      );
    });

    test('a malformed code is a wrong code', () async {
      final rig = await ServeRig.start();
      for (final code in <String>['x', 'K7MQ30', 'not a code']) {
        final response = await rig.postPair(code: code);
        expect(response.status, 403, reason: code);
        expect(response.error, 'wrong_code');
      }
    });

    test('a device is recorded with its model', () async {
      final rig = await ServeRig.start();
      await rig.pair(model: 'SM-S936U');
      final devices = (await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.secret,
      ))
          .map['devices']! as List;
      expect((devices.single as Map)['model'], 'SM-S936U');
    });
  });

  group('lockout after 5 wrong tries', () {
    Future<void> wrong(ServeRig rig, int times) async {
      final bad =
          rig.server.currentPairingCode == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
      for (var i = 0; i < times; i++) {
        expect((await rig.postPair(code: bad)).status, 403,
            reason: 'try ${i + 1}');
      }
    }

    test('four wrong tries, then the right code works', () async {
      final rig = await ServeRig.start();
      await wrong(rig, 4);
      expect((await rig.postPair()).status, 200);
    });

    test('five wrong tries, then even the right code is refused', () async {
      final rig = await ServeRig.start();
      await wrong(rig, 5);
      final response = await rig.postPair();
      expect(response.status, 429);
      expect(response.error, 'locked');
    });

    test('a locked server stays locked', () async {
      final rig = await ServeRig.start();
      await wrong(rig, 5);
      for (var i = 0; i < 3; i++) {
        expect((await rig.postPair()).status, 429);
      }
      rig.clock.advance(const Duration(minutes: 5));
      expect((await rig.postPair()).status, 429);
    });

    test('pairingLocked: false, true after five wrong tries, false again',
        () async {
      final rig = await ServeRig.start();
      expect(rig.server.pairingLocked, isFalse);
      await wrong(rig, 4);
      expect(rig.server.pairingLocked, isFalse);
      await wrong(rig, 1);
      expect(rig.server.pairingLocked, isTrue);
      rig.server.issuePairingCode();
      expect(rig.server.pairingLocked, isFalse);
    });

    test('issuing a new code unlocks (once the cooldown is over)', () async {
      final rig = await ServeRig.start();
      await wrong(rig, 5);
      final code = rig.server.issuePairingCode();
      rig.clock.advance(const Duration(seconds: 31));
      expect(code, rig.server.currentPairingCode);
      expect((await rig.postPair(code: code)).status, 200);
    });

    test('a new code starts with a clean count', () async {
      final rig = await ServeRig.start();
      await wrong(rig, 4);
      rig.server.issuePairingCode();
      await wrong(rig, 4);
      expect((await rig.postPair()).status, 200);
    });

    test('maxPairingAttempts is configurable', () async {
      final rig = await ServeRig.start(maxPairingAttempts: 2);
      await wrong(rig, 2);
      expect((await rig.postPair()).status, 429);
    });

    test('landing page requests are not tries', () async {
      final rig = await ServeRig.start();
      for (var i = 0; i < 10; i++) {
        await rig.send('GET', rig.main('/c/AAAAAA'));
      }
      expect((await rig.postPair()).status, 200);
    });
  });

  group('the code expires after 10 minutes', () {
    test('just before: fine', () async {
      final rig = await ServeRig.start();
      rig.clock.advance(const Duration(minutes: 9, seconds: 59));
      expect((await rig.postPair()).status, 200);
    });

    test('after: 410 expired', () async {
      final rig = await ServeRig.start();
      rig.clock.advance(const Duration(minutes: 10, seconds: 1));
      final response = await rig.postPair();
      expect(response.status, 410);
      expect(response.error, 'expired');
    });

    test('the ttl is configurable', () async {
      final rig = await ServeRig.start(pairingTtl: const Duration(seconds: 30));
      rig.clock.advance(const Duration(seconds: 31));
      expect((await rig.postPair()).status, 410);
    });

    test('issuing a new code restarts the clock', () async {
      final rig = await ServeRig.start();
      rig.clock.advance(const Duration(minutes: 11));
      rig.server.issuePairingCode();
      expect((await rig.postPair()).status, 200);
    });

    test('a code issued late lives its own 10 minutes', () async {
      final rig = await ServeRig.start();
      rig.clock.advance(const Duration(minutes: 8));
      rig.server.issuePairingCode();
      rig.clock.advance(const Duration(minutes: 8));
      expect((await rig.postPair()).status, 200);
    });
  });

  group('browser requests', () {
    List<int> pairBody(ServeRig rig, {String? code}) =>
        utf8.encode(jsonEncode(rig.pairRequest(code: code).toJson()));

    Future<Resp> postAs(ServeRig rig, String? contentType, {String? code}) =>
        rig.send(
          'POST',
          rig.main('/v1/pair'),
          bodyBytes: pairBody(rig, code: code),
          headers: <String, String>{
            if (contentType != null) 'content-type': contentType,
          },
        );

    test('application/json pairs, with a charset, in any case', () async {
      for (final type in <String>[
        'application/json',
        'application/json; charset=utf-8',
        'application/json;charset=UTF-8',
        'Application/JSON',
        'APPLICATION/JSON; charset=utf-8',
      ]) {
        final rig = await ServeRig.start();
        final response = await postAs(rig, type);
        expect(response.status, 200, reason: type);
      }
    });

    test('anything else is 415 unsupported_media_type', () async {
      final rig = await ServeRig.start();
      for (final type in <String?>[
        null,
        'text/plain',
        'text/plain; charset=utf-8',
        'application/x-www-form-urlencoded',
        'multipart/form-data; boundary=x',
        'application/jsonp',
        'application/json-patch+json',
        'application/jsonx',
        'text/json',
        '',
      ]) {
        final response = await postAs(rig, type);
        expect(response.status, 415, reason: '$type');
        expect(response.error, 'unsupported_media_type', reason: '$type');
      }
    });

    test('a 415 is not a try and consumes nothing', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      for (var i = 0; i < 8; i++) {
        expect((await postAs(rig, 'text/plain', code: 'AAAAAA')).status, 415);
        expect((await postAs(rig, null)).status, 415);
      }
      expect(rig.server.pairingLocked, isFalse);
      expect(rig.server.currentPairingCode, code);
      expect(rig.server.pairedDevices, isEmpty);
      expect(rig.logs.where((l) => l.contains('Wrong pairing code')), isEmpty);
      expect((await postAs(rig, 'application/json')).status, 200);
    });

    test('a GET is still 405, before the content type', () async {
      final rig = await ServeRig.start();
      expect((await rig.send('GET', rig.main('/v1/pair'))).status, 405);
    });

    test('an Origin on the pairing is 403 forbidden_origin and nothing else',
        () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      for (final origin in <String>[
        'http://evil.example',
        'https://evil.example:8443',
        'null',
        'http://192.168.1.50:8787',
      ]) {
        final response = await rig.send(
          'POST',
          rig.main('/v1/pair'),
          json: rig.pairRequest().toJson(),
          headers: <String, String>{'origin': origin},
        );
        expect(response.status, 403, reason: origin);
        expect(response.error, 'forbidden_origin', reason: origin);
        expect(
          response.headers.keys.where((k) => k.startsWith('access-control')),
          isEmpty,
        );
      }
      expect(rig.server.currentPairingCode, code, reason: 'not consumed');
      expect(rig.server.pairedDevices, isEmpty);
      expect((await rig.postPair()).status, 200);
    });

    test('an Origin with a wrong code is not a try either', () async {
      final rig = await ServeRig.start();
      for (var i = 0; i < 8; i++) {
        final response = await rig.send(
          'POST',
          rig.main('/v1/pair'),
          json: rig.pairRequest(code: 'AAAAAA').toJson(),
          headers: <String, String>{'origin': 'http://evil.example'},
        );
        expect(response.status, 403);
        expect(response.error, 'forbidden_origin');
      }
      expect(rig.server.pairingLocked, isFalse);
      expect((await rig.postPair()).status, 200);
    });

    test('every /v1 route refuses an Origin, with or without a token',
        () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      const origin = <String, String>{'origin': 'http://evil.example'};
      final requests = <(String, String, Map<String, String>)>[
        ('GET', '/v1/session', rig.bearer(token)),
        ('GET', '/v1/session', const <String, String>{}),
        ('POST', '/v1/status', rig.bearer(token)),
        ('GET', '/v1/files/${sha256Of['abc']}', rig.bearer(token)),
        ('GET', '/v1/files/${sha256Of['abc']}', const <String, String>{}),
        ('GET', '/v1/nothing', rig.bearer(token)),
        ('GET', '/v1', const <String, String>{}),
        ('GET', '/v1/pair', const <String, String>{}),
      ];
      for (final (method, path, headers) in requests) {
        final response = await rig.send(
          method,
          rig.main(path),
          json: method == 'POST'
              ? const DeviceStatus(
                      projectId: 'p', rev: 1, state: DeviceState.running)
                  .toJson()
              : null,
          headers: <String, String>{...headers, ...origin},
        );
        expect(response.status, 403, reason: '$method $path');
        expect(response.error, 'forbidden_origin', reason: '$method $path');
      }
    });

    test('an Origin changes nothing: the status is not recorded', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final response = await rig.send(
        'POST',
        rig.main('/v1/status'),
        json: const DeviceStatus(
                projectId: 'p', rev: 1, state: DeviceState.running)
            .toJson(),
        headers: <String, String>{
          ...rig.bearer(token),
          'origin': 'http://evil.example',
        },
      );
      expect(response.status, 403);
      expect(rig.server.pairedDevices.single.status, isNull);
    });

    test('without an Origin the same requests are as before', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      expect((await rig.manifest(token)).rev, 1);
      expect((await rig.send('GET', rig.main('/v1/session'))).status, 401);
    });

    test('the landing page and the control port are not by Origin', () async {
      final rig = await ServeRig.start();
      final landing = await rig.send(
        'GET',
        rig.main('/c/${rig.server.currentPairingCode}'),
        headers: <String, String>{'origin': 'http://evil.example'},
      );
      expect(landing.status, 200);
    });
  });

  group('bad pairing requests', () {
    test('not JSON', () async {
      final rig = await ServeRig.start();
      final response = await rig.send(
        'POST',
        rig.main('/v1/pair'),
        bodyText: 'this is not json',
      );
      expect(response.status, 400);
      expect(response.error, 'bad_request');
    });

    test('JSON that is not a PairRequest', () async {
      final rig = await ServeRig.start();
      for (final body in <Object?>[
        <String, Object?>{},
        <Object?>[],
        'text',
        <String, Object?>{'protocolVersion': 1, 'code': 'K7MQ3X'},
        <String, Object?>{'protocolVersion': 2, 'code': 'K7MQ3X', 'device': {}},
      ]) {
        final response =
            await rig.send('POST', rig.main('/v1/pair'), json: body);
        expect(response.status, 400, reason: jsonEncode(body));
        expect(response.error, 'bad_request');
        expect(response.map['message'], isA<String>());
      }
    });

    test('a wrong protocolVersion is named', () async {
      final rig = await ServeRig.start();
      final json = rig.pairRequest().toJson()..['protocolVersion'] = 9;
      final response = await rig.send('POST', rig.main('/v1/pair'), json: json);
      expect(response.status, 400);
      expect(response.map['message'], contains('protocolVersion'));
    });

    test('a bad request is not a try', () async {
      final rig = await ServeRig.start();
      for (var i = 0; i < 8; i++) {
        await rig.send('POST', rig.main('/v1/pair'), bodyText: 'x');
      }
      expect((await rig.postPair()).status, 200);
    });

    test('a body over 64 KiB: 413', () async {
      final rig = await ServeRig.start();
      final response = await rig.send(
        'POST',
        rig.main('/v1/pair'),
        bodyText: '{"padding": "${'x' * (70 * 1024)}"}',
      );
      expect(response.status, 413);
    });

    test('GET is not allowed', () async {
      final rig = await ServeRig.start();
      final response = await rig.send('GET', rig.main('/v1/pair'));
      expect(response.status, 405);
    });
  });

  group('the landing page', () {
    String intent(ServeRig rig, String code) =>
        'intent://connect?host=127.0.0.1&port=${rig.server.port}&code=$code'
        '#Intent;scheme=perch;package=dev.perch.shell;end';

    test('has the intent link and the code', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      final response = await rig.send('GET', rig.main('/c/$code'));
      expect(response.status, 200);
      expect(response.headers['content-type'], contains('text/html'));
      expect(response.text, contains(intent(rig, code)));
      expect(response.text, contains(formatPairingCode(code)));
    });

    test('a lower-case code in the URL is the same code', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      final response =
          await rig.send('GET', rig.main('/c/${code.toLowerCase()}'));
      expect(response.status, 200);
      expect(response.text, contains(intent(rig, code)));
    });

    test('any other code: 404, and no code in the answer', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      final other = code == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
      final response = await rig.send('GET', rig.main('/c/$other'));
      expect(response.status, 404);
      expect(response.text, isNot(contains(code)));
    });

    test('a malformed code, no code: 404', () async {
      final rig = await ServeRig.start();
      for (final path in <String>['/c/', '/c', '/c/x', '/c/K7MQ30', '/c/a/b']) {
        expect((await rig.send('GET', rig.main(path))).status, 404,
            reason: path);
      }
    });

    test('an expired code: 410', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      rig.clock.advance(const Duration(minutes: 11));
      expect((await rig.send('GET', rig.main('/c/$code'))).status, 410);
    });

    test('a used code is not served any more', () async {
      final rig = await ServeRig.start();
      final used = rig.server.currentPairingCode;
      await rig.pair();
      expect((await rig.send('GET', rig.main('/c/$used'))).status, 404);
    });

    test('the new code is served after a pairing', () async {
      final rig = await ServeRig.start();
      await rig.pair();
      final code = rig.server.currentPairingCode;
      expect((await rig.send('GET', rig.main('/c/$code'))).status, 200);
    });

    test('POST is not allowed', () async {
      final rig = await ServeRig.start();
      final code = rig.server.currentPairingCode;
      expect((await rig.send('POST', rig.main('/c/$code'))).status, 405);
    });

    test('the page never contains a token or the control secret', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final code = rig.server.currentPairingCode;
      final text = (await rig.send('GET', rig.main('/c/$code'))).text;
      expect(text, isNot(contains(token)));
      expect(text, isNot(contains(rig.server.controlSecret)));
    });
  });

  group('authorization of the /v1 routes', () {
    final routes = <String, String>{
      'GET /v1/session': 'GET',
      'GET /v1/files/${'0' * 64}': 'GET',
      'POST /v1/status': 'POST',
    };

    Future<Resp> call(ServeRig rig, String route, Map<String, String> headers) {
      final parts = route.split(' ');
      return rig.send(parts[0], rig.main(parts[1]), headers: headers);
    }

    for (final route in routes.keys) {
      test('$route without a header: 401', () async {
        final rig = await ServeRig.start();
        final response = await call(rig, route, const <String, String>{});
        expect(response.status, 401);
        expect(response.error, 'unauthorized');
        expect(response.headers['www-authenticate'], contains('Bearer'));
      });

      test('$route with a malformed header: 401', () async {
        final rig = await ServeRig.start();
        for (final value in <String>[
          'Basic abc',
          'Bearer',
          'Bearer ',
          'token x',
          'abc'
        ]) {
          final response =
              await call(rig, route, <String, String>{'authorization': value});
          expect(response.status, 401, reason: value);
        }
      });

      test('$route with a token the server did not issue: 403', () async {
        final rig = await ServeRig.start();
        final response = await call(
          rig,
          route,
          rig.bearer(generateToken(Random(5))),
        );
        expect(response.status, 403);
        expect(response.error, 'forbidden');
      });

      test('$route: authorization comes before anything else', () async {
        final rig = await ServeRig.start();
        final response = await rig.send(
          routes[route]!,
          rig.main('/v1/files/not-a-hash'),
        );
        expect(response.status, 401);
      });
    }

    test('the scheme name is case-insensitive', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      for (final scheme in <String>['bearer', 'BEARER', 'Bearer']) {
        final response = await rig.send(
          'GET',
          rig.main('/v1/session'),
          headers: <String, String>{'authorization': '$scheme $token'},
        );
        expect(response.status, 200, reason: scheme);
      }
    });

    test('a token from one pairing keeps working after another pairing',
        () async {
      final rig = await ServeRig.start();
      final first = await rig.pair();
      await rig.pair(model: 'other');
      await rig.publish();
      expect(
          (await rig.send('GET', rig.main('/v1/session'),
                  headers: rig.bearer(first)))
              .status,
          200);
    });

    test('a token is not an Authorization for the control API', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final response = await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: rig.bearer(token),
      );
      expect(response.status, anyOf(401, 403));
    });

    test('an unknown route with a token: 404', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final response = await rig.send(
        'GET',
        rig.main('/v1/nothing'),
        headers: rig.bearer(token),
      );
      expect(response.status, 404);
      expect(response.error, 'not_found');
    });
  });

  group('a pairing whose answer was lost: the same attempt asks again', () {
    const attempt = 'attempt-lost-answer-0001';

    Future<(ServeRig, String, String)> paired({
      Duration? window,
      Duration ttl = const Duration(minutes: 10),
    }) async {
      final rig =
          await ServeRig.start(pairReplayWindow: window, pairingTtl: ttl);
      final code = rig.server.currentPairingCode;
      final first = await rig.postPair(code: code, attemptId: attempt);
      expect(first.status, 200, reason: first.text);
      return (rig, code, PairResponse.fromJson(first.json).token);
    }

    Future<List<Object?>> devices(ServeRig rig) async => (await rig.send(
          'GET',
          rig.control('/control/devices'),
          headers: rig.secret,
        ))
            .map['devices']! as List<Object?>;

    test('the same token comes back', () async {
      final (rig, code, token) = await paired();
      final again = await rig.postPair(code: code, attemptId: attempt);
      expect(again.status, 200, reason: again.text);
      final response = PairResponse.fromJson(again.json);
      expect(response.token, token);
      expect(response.serverName, 'dev-laptop');
      expect(again.headers['content-type'], contains('application/json'));
    });

    test('as often as it asks', () async {
      final (rig, code, token) = await paired();
      for (var i = 0; i < 4; i++) {
        final again = await rig.postPair(code: code, attemptId: attempt);
        expect(PairResponse.fromJson(again.json).token, token,
            reason: 'try $i');
      }
    });

    test('the code may be typed with a hyphen and in lower case', () async {
      final (rig, code, token) = await paired();
      final again = await rig.postPair(
        code: formatPairingCode(code).toLowerCase(),
        attemptId: attempt,
      );
      expect(PairResponse.fromJson(again.json).token, token);
    });

    test('the token works', () async {
      final (rig, code, _) = await paired();
      final again = PairResponse.fromJson(
          (await rig.postPair(code: code, attemptId: attempt)).json);
      await rig.publish();
      final manifest = await rig.manifest(again.token);
      expect(manifest.rev, 1);
    });

    test('no second device is made', () async {
      final (rig, code, _) = await paired();
      await rig.postPair(code: code, attemptId: attempt);
      await rig.postPair(code: code, attemptId: attempt);
      expect(await devices(rig), hasLength(1));
    });

    test('the code is not rotated again', () async {
      final (rig, code, _) = await paired();
      final next = rig.server.currentPairingCode;
      expect(next, isNot(code));
      await rig.postPair(code: code, attemptId: attempt);
      expect(rig.server.currentPairingCode, next);
    });

    test('the new code still works after a replay', () async {
      final (rig, code, _) = await paired();
      await rig.postPair(code: code, attemptId: attempt);
      expect((await rig.postPair()).status, 200);
    });

    test('another attempt id with the used code is a wrong code', () async {
      final (rig, code, token) = await paired();
      final other =
          await rig.postPair(code: code, attemptId: 'another-attempt-0002');
      expect(other.status, 403);
      expect(other.error, 'wrong_code');
      expect(other.text, isNot(contains(token)));
    });

    test('the same attempt id with another code is a wrong code', () async {
      final (rig, code, token) = await paired();
      final wrong = code == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
      final response = await rig.postPair(code: wrong, attemptId: attempt);
      expect(response.status, 403);
      expect(response.error, 'wrong_code');
      expect(response.text, isNot(contains(token)));
    });

    test('the same attempt id with the NEW code pairs normally', () async {
      final (rig, _, token) = await paired();
      final response = await rig.postPair(attemptId: attempt);
      expect(response.status, 200);
      expect(PairResponse.fromJson(response.json).token, isNot(token));
      expect(await devices(rig), hasLength(2));
    });

    test('a replay of an earlier pairing, after another phone paired',
        () async {
      final (rig, code, token) = await paired();
      final secondToken =
          await rig.pair(attemptId: 'second-phone-attempt-01', model: 'second');
      expect(secondToken, isNot(token));
      final again = await rig.postPair(code: code, attemptId: attempt);
      expect(PairResponse.fromJson(again.json).token, token);
      expect(await devices(rig), hasLength(2));
    });

    test('two phones, each replaying, each get their own token', () async {
      final rig = await ServeRig.start();
      final codeA = rig.server.currentPairingCode;
      final a = PairResponse.fromJson((await rig.postPair(
              code: codeA, attemptId: 'phone-a-attempt-0001', model: 'a'))
          .json);
      final codeB = rig.server.currentPairingCode;
      final b = PairResponse.fromJson((await rig.postPair(
              code: codeB, attemptId: 'phone-b-attempt-0001', model: 'b'))
          .json);
      expect(
        PairResponse.fromJson((await rig.postPair(
                    code: codeA, attemptId: 'phone-a-attempt-0001'))
                .json)
            .token,
        a.token,
      );
      expect(
        PairResponse.fromJson((await rig.postPair(
                    code: codeB, attemptId: 'phone-b-attempt-0001'))
                .json)
            .token,
        b.token,
      );
      expect(a.token, isNot(b.token));
    });

    group('the window', () {
      test('5 minutes by default, counted from the pairing', () async {
        final (rig, code, token) = await paired();
        rig.clock.advance(const Duration(minutes: 4, seconds: 59));
        expect(
          PairResponse.fromJson(
                  (await rig.postPair(code: code, attemptId: attempt)).json)
              .token,
          token,
        );
        rig.clock.advance(const Duration(seconds: 2));
        final late = await rig.postPair(code: code, attemptId: attempt);
        expect(late.status, 403);
        expect(late.error, 'wrong_code');
      });

      test('it is configurable', () async {
        final (rig, code, token) =
            await paired(window: const Duration(seconds: 30));
        rig.clock.advance(const Duration(seconds: 29));
        expect(
          PairResponse.fromJson(
                  (await rig.postPair(code: code, attemptId: attempt)).json)
              .token,
          token,
        );
        rig.clock.advance(const Duration(seconds: 2));
        expect(
            (await rig.postPair(code: code, attemptId: attempt)).status, 403);
      });

      test('a replay does not extend it', () async {
        final (rig, code, _) = await paired();
        rig.clock.advance(const Duration(minutes: 4));
        expect(
            (await rig.postPair(code: code, attemptId: attempt)).status, 200);
        rig.clock.advance(const Duration(minutes: 2));
        expect(
            (await rig.postPair(code: code, attemptId: attempt)).status, 403);
      });

      test('it does not depend on the code\'s own expiry', () async {
        final (rig, code, token) =
            await paired(ttl: const Duration(seconds: 30));
        rig.clock.advance(const Duration(minutes: 2));
        final again = await rig.postPair(code: code, attemptId: attempt);
        expect(again.status, 200, reason: again.text);
        expect(PairResponse.fromJson(again.json).token, token);
      });

      test('the window is from the use, not from when the code was issued',
          () async {
        final rig = await ServeRig.start();
        rig.clock.advance(const Duration(minutes: 9));
        final code = rig.server.currentPairingCode;
        final token = PairResponse.fromJson(
                (await rig.postPair(code: code, attemptId: attempt)).json)
            .token;
        rig.clock.advance(const Duration(minutes: 3));
        expect(
          PairResponse.fromJson(
                  (await rig.postPair(code: code, attemptId: attempt)).json)
              .token,
          token,
        );
      });
    });

    group('tries and lockout', () {
      Future<void> wrong(ServeRig rig, int times) async {
        final bad =
            rig.server.currentPairingCode == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';
        for (var i = 0; i < times; i++) {
          expect((await rig.postPair(code: bad)).status, 403);
        }
      }

      test('a replay is not a wrong try', () async {
        final (rig, code, _) = await paired();
        await wrong(rig, 4);
        for (var i = 0; i < 3; i++) {
          expect(
              (await rig.postPair(code: code, attemptId: attempt)).status, 200);
        }
        await wrong(rig, 1); // the fifth wrong try, not the eighth
        expect((await rig.postPair()).status, 429,
            reason: 'locked after five wrong tries, replays not counted');
      });

      test(
          'after the lockout a replay still works, a try with the new code does not',
          () async {
        final (rig, code, token) = await paired();
        await wrong(rig, 5);
        expect((await rig.postPair()).status, 429);
        final again = await rig.postPair(code: code, attemptId: attempt);
        expect(again.status, 200, reason: again.text);
        expect(PairResponse.fromJson(again.json).token, token);
      });

      test('wrong codes still count and lock as before', () async {
        final rig = await ServeRig.start();
        await wrong(rig, 5);
        final response = await rig.postPair();
        expect(response.status, 429);
        expect(response.error, 'locked');
      });

      test('a request for a used code that is no replay counts as a wrong try',
          () async {
        final (rig, code, _) = await paired();
        for (var i = 0; i < 5; i++) {
          final r = await rig.postPair(
              code: code, attemptId: 'stranger-attempt-000$i');
          expect(r.status, 403, reason: 'try $i');
        }
        expect((await rig.postPair()).status, 429);
      });
    });

    group('the attempt id', () {
      test('a missing, short, long or odd one is a bad request, not a try',
          () async {
        final rig = await ServeRig.start();
        for (final id in <Object?>[
          null,
          '',
          'short',
          'a' * 15,
          'a' * 65,
          'attempt 0123456789ab',
          'attempt/0123456789ab',
          7,
        ]) {
          final json = rig.pairRequest().toJson();
          if (id == null) {
            json.remove('attemptId');
          } else {
            json['attemptId'] = id;
          }
          final response =
              await rig.send('POST', rig.main('/v1/pair'), json: json);
          expect(response.status, 400, reason: '$id');
          expect(response.error, 'bad_request');
          expect(response.map['message'], contains('attemptId'));
        }
        expect((await rig.postPair()).status, 200,
            reason: 'no try was counted');
      });

      test('it is never in /control/devices', () async {
        final (rig, _, _) = await paired();
        final text = (await rig.send(
          'GET',
          rig.control('/control/devices'),
          headers: rig.secret,
        ))
            .text;
        expect(text, isNot(contains(attempt)));
        expect(text.toLowerCase(), isNot(contains('attempt')));
      });

      test('it is never logged, nor the token', () async {
        final (rig, code, token) = await paired();
        await rig.postPair(code: code, attemptId: attempt);
        await rig.postPair(code: code, attemptId: 'stranger-attempt-0099');
        final all = rig.logs.join('\n');
        expect(all, isNot(contains(attempt)));
        expect(all, isNot(contains('stranger-attempt-0099')));
        expect(all, isNot(contains(token)));
      });

      test('it is never in a landing page', () async {
        final (rig, _, _) = await paired();
        final page = await rig.send(
            'GET', rig.main('/c/${rig.server.currentPairingCode}'));
        expect(page.text, isNot(contains(attempt)));
      });
    });
  });
}
