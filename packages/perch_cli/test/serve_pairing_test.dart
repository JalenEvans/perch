import 'dart:convert';
import 'dart:math';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// S1, S2 and the landing page of `perch serve` (PerchServer, see
/// support/serve_rig.dart for the API).
///
/// Pairing, `POST /v1/pair` with a `PairRequest`:
/// - the right code: 200 with a `PairResponse` (a fresh well-formed token, the
///   configured server name), JSON. The code is consumed: the server issues a
///   new one (`currentPairingCode` changes) and the old one is just wrong;
/// - wrong code: 403 `{"error": "wrong_code"}`; more than `maxPairingAttempts`
///   (5) wrong tries since the code was issued: 429 `{"error": "locked"}` for
///   every later try, the right code included, until `issuePairingCode()`;
/// - a code older than `pairingTtl` (10 min, by the injected clock): 410
///   `{"error": "expired"}`;
/// - the code is read like `parsePairingCode` does (lower case, hyphen);
/// - bad JSON, a wrong protocolVersion, a missing field: 400
///   `{"error": "bad_request", "message": ...}`; a body over 64 KiB: 413; GET:
///   405.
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

    test('issuing a new code unlocks', () async {
      final rig = await ServeRig.start();
      await wrong(rig, 5);
      final code = rig.server.issuePairingCode();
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
}
