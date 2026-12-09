import 'dart:async';
import 'dart:io';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// S3/S4: publishing a bundle, the session manifest, and the files.
///
/// `POST /control/publish` (on the control listener, with the secret) takes
/// `{projectId, projectName, engineRev, shellKey, kernelPath, assetsDir}`
/// (`shellKey`: the 8 lower-case hex characters of the generic shell the
/// project needs, required: a missing or invalid one is a 400 naming it; it
/// goes into the manifest as `SessionManifest.shellKey`); both paths
/// must be absolute and exist, `projectId` a safe id. The server SNAPSHOTS the
/// files (their bytes at that moment are what it serves, whatever happens to
/// the originals), hashes them (SHA-256), and in one step makes the new
/// manifest current and bumps the revision (1 for the first publish, then +1,
/// even for identical content). Answer: 200 `{"rev": <n>}`. A failed publish
/// changes nothing (`rev` stays). Errors are 400 `{"error": "bad_request",
/// "message": ...}` (the message names the field or path at fault); GET: 405.
/// The assets are every file under `assetsDir`, as `/`-separated relative
/// paths, sorted by path.
///
/// `GET /v1/session?since=<rev>` (Bearer): the manifest as JSON (a
/// `SessionManifest`) when the current revision differs from `since` (so
/// also when the server restarted and the client is ahead) and there is one;
/// otherwise the request is held for `longPollTimeout` (400 ms in these tests),
/// returning the new manifest the moment a publish happens, or 204 with no
/// body. No `since` is `since=0`. A bad `since` (not a non-negative int): 400.
/// A client that goes away while waiting is harmless.
///
/// `GET /v1/files/<sha256>` (Bearer): the bytes of that file when it belongs
/// to the CURRENT manifest (the kernel or an asset), as
/// `application/octet-stream` with a Content-Length; 404 when it does not
/// (an older revision's file included); 400 for something that is not a
/// lowercase SHA-256. Nothing outside the snapshot can be reached by any URL.
void main() {
  group('publish', () {
    test('the first publish is revision 1, then 2, 3', () async {
      final rig = await ServeRig.start();
      for (var n = 1; n <= 3; n++) {
        final response = await rig.publish();
        expect(response.status, 200, reason: response.text);
        expect(response.map['rev'], n);
        expect(rig.server.rev, n);
      }
    });

    test('identical content still bumps the revision', () async {
      final rig = await ServeRig.start();
      final body = rig.publishBody();
      expect((await rig.publish(body)).map['rev'], 1);
      expect((await rig.publish(body)).map['rev'], 2);
    });

    test('the shellKey goes into the manifest, revision by revision', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(shellKey: '49e1d99b'));
      expect((await rig.manifest(token)).shellKey, '49e1d99b');
      final raw = await rig.send('GET', rig.main('/v1/session'),
          headers: rig.bearer(token));
      expect(raw.map['shellKey'], '49e1d99b');
      await rig.publish(rig.publishBody(shellKey: '00ff00ff'));
      expect((await rig.manifest(token)).shellKey, '00ff00ff');
    });

    test('the manifest says what was published', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(
        projectId: 'abc12345',
        projectName: 'my_app',
        engineRev: 'deadbeef0001',
        kernel: 'abc',
        assets: <String, String>{'x.txt': 'hello'},
      ));
      final manifest = await rig.manifest(token);
      expect(manifest.rev, 1);
      expect(manifest.projectId, 'abc12345');
      expect(manifest.projectName, 'my_app');
      expect(manifest.engineRev, 'deadbeef0001');
      expect(manifest.kernel.sha256, sha256Of['abc']);
      expect(manifest.kernel.size, 3);
      expect(manifest.assets.single.path, 'x.txt');
      expect(manifest.assets.single.sha256, sha256Of['hello']);
      expect(manifest.assets.single.size, 5);
    });

    test('assets are sorted by path, with / separators, nested', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(assets: <String, String>{
        'z.txt': 'a',
        'fonts/b.ttf': 'foo',
        'a/b/c/deep.bin': 'bar',
        'AssetManifest.bin': 'hello',
        'a b/with space.png': 'hello world',
      }));
      final manifest = await rig.manifest(token);
      expect(manifest.assets.map((a) => a.path).toList(), <String>[
        'AssetManifest.bin',
        'a b/with space.png',
        'a/b/c/deep.bin',
        'fonts/b.ttf',
        'z.txt',
      ]);
      for (final asset in manifest.assets) {
        expect(isSafeAssetPath(asset.path), isTrue);
      }
    });

    test('an empty asset and an empty directory of assets', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(assets: <String, String>{'empty': ''}));
      final manifest = await rig.manifest(token);
      expect(manifest.assets.single.size, 0);
      expect(manifest.assets.single.sha256, sha256Of['']);

      await rig.publish(rig.publishBody(assets: const <String, String>{}));
      expect((await rig.manifest(token)).assets, isEmpty);
    });

    test('the manifest of the latest publish is the current one', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(projectName: 'first'));
      await rig.publish(rig.publishBody(projectName: 'second'));
      final manifest = await rig.manifest(token);
      expect(manifest.rev, 2);
      expect(manifest.projectName, 'second');
    });

    test('the originals may change or vanish: the snapshot is what is served',
        () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final body = rig.publishBody(
        kernel: 'abc',
        assets: <String, String>{'x.txt': 'hello'},
      );
      await rig.publish(body);

      File(body['kernelPath']! as String).writeAsStringSync('changed');
      File('${body['assetsDir']}/x.txt').deleteSync();
      Directory(body['assetsDir']! as String).deleteSync(recursive: true);

      final kernel = await rig.send(
        'GET',
        rig.main('/v1/files/${sha256Of['abc']}'),
        headers: rig.bearer(token),
      );
      final asset = await rig.send(
        'GET',
        rig.main('/v1/files/${sha256Of['hello']}'),
        headers: rig.bearer(token),
      );
      expect(kernel.text, 'abc');
      expect(asset.text, 'hello');
    });

    group('refused', () {
      Future<void> refused(
        ServeRig rig,
        Map<String, Object?> body,
        String mention,
      ) async {
        final response = await rig.publish(body);
        expect(response.status, 400, reason: response.text);
        expect(response.error, 'bad_request');
        expect(response.map['message'], contains(mention));
        expect(rig.server.rev, 0, reason: 'a failed publish changes nothing');
      }

      test('a missing kernel file names kernelPath', () async {
        final rig = await ServeRig.start();
        final body = rig.publishBody()
          ..['kernelPath'] = '${rig.tmp.path}/nowhere/kernel_blob.bin';
        await refused(rig, body, 'kernelPath');
      });

      test('a missing assets directory names assetsDir', () async {
        final rig = await ServeRig.start();
        final body = rig.publishBody()
          ..['assetsDir'] = '${rig.tmp.path}/nowhere';
        await refused(rig, body, 'assetsDir');
      });

      test('a kernel that is a directory', () async {
        final rig = await ServeRig.start();
        final body = rig.publishBody()..['kernelPath'] = rig.tmp.path;
        await refused(rig, body, 'kernelPath');
      });

      test('relative paths', () async {
        final rig = await ServeRig.start();
        await refused(
          rig,
          rig.publishBody()..['kernelPath'] = 'kernel_blob.bin',
          'kernelPath',
        );
        await refused(
          rig,
          rig.publishBody()..['assetsDir'] = 'flutter_assets',
          'assetsDir',
        );
      });

      test('an unsafe project id', () async {
        final rig = await ServeRig.start();
        for (final id in <String>['../x', 'a/b', '', '..', 'a b']) {
          await refused(rig, rig.publishBody(projectId: id), 'projectId');
        }
      });

      test('missing or mistyped fields', () async {
        final rig = await ServeRig.start();
        for (final field in <String>[
          'projectId',
          'projectName',
          'engineRev',
          'shellKey',
          'kernelPath',
          'assetsDir',
        ]) {
          await refused(rig, rig.publishBody()..remove(field), field);
          await refused(rig, rig.publishBody()..[field] = 5, field);
        }
      });

      test('a shellKey that is not 8 lower-case hex characters', () async {
        final rig = await ServeRig.start();
        for (final key in <String>[
          '',
          'abc',
          'a1b2c3d',
          'a1b2c3d45',
          'A1B2C3D4',
          'g1b2c3d4',
          '../../x',
          'a1b2c3d4 ',
        ]) {
          await refused(rig, rig.publishBody(shellKey: key), 'shellKey');
        }
      });

      test('not JSON, not an object', () async {
        final rig = await ServeRig.start();
        for (final text in <String>['nope', '[]', '"x"', '']) {
          final response = await rig.send(
            'POST',
            rig.control('/control/publish'),
            bodyText: text,
            headers: rig.secret,
          );
          expect(response.status, 400, reason: text);
          expect(response.error, 'bad_request');
        }
        expect(rig.server.rev, 0);
      });

      test('GET is not allowed', () async {
        final rig = await ServeRig.start();
        final response = await rig.send(
          'GET',
          rig.control('/control/publish'),
          headers: rig.secret,
        );
        expect(response.status, 405);
      });

      test('a failed publish keeps the previous session', () async {
        final rig = await ServeRig.start();
        final token = await rig.pair();
        await rig.publish();
        await rig.publish(rig.publishBody()..remove('engineRev'));
        expect((await rig.manifest(token)).rev, 1);
      });
    });

    group('the control secret', () {
      test('missing: 401, wrong: 403, nothing published either way', () async {
        final rig = await ServeRig.start();
        final body = rig.publishBody();
        final none =
            await rig.send('POST', rig.control('/control/publish'), json: body);
        expect(none.status, 401);
        expect(none.error, 'unauthorized');
        final wrong = await rig.send(
          'POST',
          rig.control('/control/publish'),
          json: body,
          headers: <String, String>{'x-perch-secret': 'nope'},
        );
        expect(wrong.status, 403);
        expect(wrong.error, 'forbidden');
        expect(rig.server.rev, 0);
      });

      test('the header name is case-insensitive', () async {
        final rig = await ServeRig.start();
        final response = await rig.send(
          'POST',
          rig.control('/control/publish'),
          json: rig.publishBody(),
          headers: <String, String>{
            'X-PERCH-SECRET': rig.server.controlSecret,
          },
        );
        expect(response.status, 200);
      });

      test('the secret is well-formed like a token', () async {
        final rig = await ServeRig.start();
        expect(isWellFormedToken(rig.server.controlSecret), isTrue);
      });

      test('the control routes do not exist on the device port', () async {
        final rig = await ServeRig.start();
        final response = await rig.send(
          'POST',
          rig.main('/control/publish'),
          json: rig.publishBody(),
          headers: rig.secret,
        );
        expect(response.status, 404);
        expect(rig.server.rev, 0);
      });

      test('the /v1 routes do not exist on the control port', () async {
        final rig = await ServeRig.start();
        final token = await rig.pair();
        final response = await rig.send(
          'GET',
          rig.control('/v1/session'),
          headers: rig.bearer(token),
        );
        expect(response.status, 404);
      });
    });
  });

  group('GET /v1/session', () {
    test('nothing published: held, then 204 with no body', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(milliseconds: 300),
      );
      final token = await rig.pair();
      final watch = Stopwatch()..start();
      final response = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '0'}),
        headers: rig.bearer(token),
      );
      expect(response.status, 204);
      expect(response.bytes, isEmpty);
      expect(watch.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 250)));
    });

    test('a published session comes at once when the client is behind',
        () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final watch = Stopwatch()..start();
      final response = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '0'}),
        headers: rig.bearer(token),
      );
      expect(response.status, 200);
      expect(SessionManifest.fromJson(response.json).rev, 1);
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 300)));
    });

    test('no since is since=0', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      expect((await rig.manifest(token)).rev, 1);
    });

    test('the same revision is held, then 204', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(milliseconds: 300),
      );
      final token = await rig.pair();
      await rig.publish();
      final response = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '1'}),
        headers: rig.bearer(token),
      );
      expect(response.status, 204);
    });

    test('a publish during the wait releases it with the new manifest',
        () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(seconds: 5),
      );
      final token = await rig.pair();
      await rig.publish();
      final waiting = rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '1'}),
        headers: rig.bearer(token),
      );
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await rig.publish(rig.publishBody(projectName: 'second'));
      final response = await waiting.timeout(const Duration(seconds: 3));
      expect(response.status, 200);
      final manifest = SessionManifest.fromJson(response.json);
      expect(manifest.rev, 2);
      expect(manifest.projectName, 'second');
    });

    test('several waiting clients are all released', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(seconds: 5),
      );
      final tokens = <String>[await rig.pair(), await rig.pair(model: 'b')];
      await rig.publish();
      final waiting = <Future<Resp>>[
        for (final token in tokens)
          rig.send(
            'GET',
            rig.main('/v1/session', <String, String>{'since': '1'}),
            headers: rig.bearer(token),
          ),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await rig.publish();
      for (final response in await Future.wait(waiting)) {
        expect(response.status, 200);
        expect(SessionManifest.fromJson(response.json).rev, 2);
      }
    });

    test('a client that is ahead (the server restarted) gets the manifest',
        () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final response = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '7'}),
        headers: rig.bearer(token),
      );
      expect(response.status, 200);
      expect(SessionManifest.fromJson(response.json).rev, 1);
    });

    group('wait: how long this poll may be held, in seconds', () {
      // `GET /v1/session?since=<rev>&wait=<s>`: held at most `min(s,
      // longPollTimeout)` (a phone that still has a status to send asks for a
      // short one); without it, the long poll timeout as before. Not a
      // non-negative integer: 400.
      Future<(Resp, Duration)> timed(
          ServeRig rig, String token, Map<String, String> query) async {
        final watch = Stopwatch()..start();
        final response = await rig.send(
          'GET',
          rig.main('/v1/session', query),
          headers: rig.bearer(token),
        );
        return (response, watch.elapsed);
      }

      test('shortens the hold', () async {
        final rig =
            await ServeRig.start(longPollTimeout: const Duration(seconds: 15));
        final token = await rig.pair();
        final (response, took) = await timed(
            rig, token, <String, String>{'since': '0', 'wait': '1'});
        expect(response.status, 204);
        expect(took, greaterThan(const Duration(milliseconds: 800)));
        expect(took, lessThan(const Duration(seconds: 6)));
        final (now, atOnce) = await timed(
            rig, token, <String, String>{'since': '0', 'wait': '0'});
        expect(now.status, 204);
        expect(atOnce, lessThan(const Duration(seconds: 3)));
      });

      test('never lengthens it', () async {
        final rig = await ServeRig.start(
            longPollTimeout: const Duration(milliseconds: 300));
        final token = await rig.pair();
        final (response, took) = await timed(
            rig, token, <String, String>{'since': '0', 'wait': '60'});
        expect(response.status, 204);
        expect(took, lessThan(const Duration(seconds: 6)));
      });

      test('a publish still answers a short poll at once', () async {
        final rig =
            await ServeRig.start(longPollTimeout: const Duration(seconds: 15));
        final token = await rig.pair();
        final pending =
            timed(rig, token, <String, String>{'since': '0', 'wait': '10'});
        await Future<void>.delayed(const Duration(milliseconds: 200));
        await rig.publish();
        final (response, took) = await pending;
        expect(response.status, 200);
        expect(took, lessThan(const Duration(seconds: 6)));
      });

      test('a bad wait: 400', () async {
        final rig = await ServeRig.start();
        final token = await rig.pair();
        for (final wait in <String>['abc', '-1', '1.5', '', '1e3']) {
          final (response, _) = await timed(
              rig, token, <String, String>{'since': '0', 'wait': wait});
          expect(response.status, 400, reason: 'wait="$wait"');
          expect(response.text, contains('wait'));
        }
      });
    });

    test('a bad since: 400', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      for (final since in <String>['abc', '-1', '1.5', '', ' ', '1e3', '0x1']) {
        final response = await rig.send(
          'GET',
          rig.main('/v1/session', <String, String>{'since': since}),
          headers: rig.bearer(token),
        );
        expect(response.status, 400, reason: 'since="$since"');
        expect(response.error, 'bad_request');
      }
    });

    test('a client that goes away while waiting is harmless', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(seconds: 5),
      );
      final token = await rig.pair();
      await rig.publish();
      final client = HttpClient();
      final request = await client.getUrl(
        rig.main('/v1/session', <String, String>{'since': '1'}),
      );
      request.headers.set('authorization', 'Bearer $token');
      final response = request.close();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      client.close(force: true);
      await response.then<void>((_) {}, onError: (Object _) {});

      await rig.publish();
      expect((await rig.manifest(token)).rev, 2);
    });

    test('POST is not allowed', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final response = await rig.send(
        'POST',
        rig.main('/v1/session'),
        headers: rig.bearer(token),
      );
      expect(response.status, 405);
    });

    test('the manifest is JSON', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final response = await rig.send(
        'GET',
        rig.main('/v1/session'),
        headers: rig.bearer(token),
      );
      expect(response.headers['content-type'], contains('application/json'));
    });
  });

  group('GET /v1/files/<sha256>', () {
    Future<Resp> file(ServeRig rig, String token, String name) => rig.send(
          'GET',
          rig.main('/v1/files/$name'),
          headers: rig.bearer(token),
        );

    test('the kernel and every asset, byte for byte', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(
        kernel: 'abc',
        assets: <String, String>{'a.txt': 'hello', 'b/c.txt': 'foo'},
      ));
      for (final text in <String>['abc', 'hello', 'foo']) {
        final response = await file(rig, token, sha256Of[text]!);
        expect(response.status, 200, reason: text);
        expect(response.text, text);
        expect(response.headers['content-type'],
            contains('application/octet-stream'));
        expect(response.headers['content-length'], '${text.length}');
      }
    });

    test('an empty file', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(assets: <String, String>{'e': ''}));
      final response = await file(rig, token, sha256Of['']!);
      expect(response.status, 200);
      expect(response.bytes, isEmpty);
    });

    test('a few megabytes arrive whole', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final body = rig.publishBody(assets: const <String, String>{});
      final big = List<int>.generate(3 * 1024 * 1024, (i) => (i * 31) % 251);
      File(body['kernelPath']! as String).writeAsBytesSync(big);
      await rig.publish(body);
      final manifest = await rig.manifest(token);
      final response = await file(rig, token, manifest.kernel.sha256);
      expect(response.status, 200);
      expect(response.bytes.length, big.length);
      expect(response.bytes, big);
    });

    test('two files with one content are one hash, served for both', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(
        assets: <String, String>{'one': 'hello', 'two': 'hello'},
      ));
      final manifest = await rig.manifest(token);
      expect(manifest.assets.map((a) => a.sha256).toSet(), hasLength(1));
      expect((await file(rig, token, sha256Of['hello']!)).text, 'hello');
    });

    test('a hash that is not in the session: 404', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final response = await file(rig, token, sha256Of['hello world']!);
      expect(response.status, 404);
      expect(response.error, 'not_found');
    });

    test('before anything is published: 404', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      expect((await file(rig, token, sha256Of['abc']!)).status, 404);
    });

    test('only the current manifest: a dropped file is gone', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(
        assets: <String, String>{'keep': 'hello', 'drop': 'foo'},
      ));
      expect((await file(rig, token, sha256Of['foo']!)).status, 200);
      await rig.publish(rig.publishBody(
        assets: <String, String>{'keep': 'hello'},
      ));
      expect((await file(rig, token, sha256Of['foo']!)).status, 404);
      expect((await file(rig, token, sha256Of['hello']!)).status, 200);
    });

    test('a file of an older revision that the new one does not use: 404',
        () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(kernel: 'abc'));
      await rig.publish(rig.publishBody(kernel: 'hello world'));
      expect((await file(rig, token, sha256Of['abc']!)).status, 404);
      expect((await file(rig, token, sha256Of['hello world']!)).status, 200);
    });

    test('a malformed hash: 400', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final upper = sha256Of['abc']!.toUpperCase();
      for (final name in <String>[
        'x',
        'abc',
        upper,
        '${sha256Of['abc']}0',
        sha256Of['abc']!.substring(1),
        'g${sha256Of['abc']!.substring(1)}',
      ]) {
        final response = await file(rig, token, name);
        expect(response.status, 400, reason: name);
        expect(response.error, 'bad_request');
      }
    });

    test('no path trick reaches anything outside the snapshot', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final body = rig.publishBody(assets: <String, String>{'x': 'hello'});
      await rig.publish(body);
      final secret = File('${rig.tmp.path}/outside.txt')
        ..writeAsStringSync('SECRET-OUTSIDE');
      final kernelPath = body['kernelPath']! as String;
      final attempts = <String>[
        '/v1/files/../../outside.txt',
        '/v1/files/%2e%2e%2f%2e%2e%2foutside.txt',
        '/v1/files/..%2foutside.txt',
        '/v1/files/${Uri.encodeComponent(secret.path)}',
        '/v1/files/${Uri.encodeComponent(kernelPath)}',
        '/v1/files//etc/passwd',
        '/v1/files/${sha256Of['abc']}/',
        '/v1/files/${sha256Of['abc']}/extra',
        '/v1/files',
        '/v1/files/',
      ];
      for (final path in attempts) {
        final client = HttpClient();
        try {
          final request = await client.openUrl(
            'GET',
            Uri.parse('http://127.0.0.1:${rig.server.port}$path'),
          );
          request.headers.set('authorization', 'Bearer $token');
          final response = await request.close();
          final bytes = <int>[];
          await for (final chunk in response) {
            bytes.addAll(chunk);
          }
          expect(String.fromCharCodes(bytes), isNot(contains('SECRET-OUTSIDE')),
              reason: path);
          expect(String.fromCharCodes(bytes), isNot(contains('root:')),
              reason: path);
          expect(response.statusCode, anyOf(400, 404), reason: path);
        } finally {
          client.close(force: true);
        }
      }
    });

    test('POST is not allowed', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final response = await rig.send(
        'POST',
        rig.main('/v1/files/${sha256Of['abc']}'),
        headers: rig.bearer(token),
      );
      expect(response.status, 405);
    });
  });

  group('a publish while a client fetches', () {
    test('the manifest a client got never mixes two revisions', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish(rig.publishBody(
        kernel: 'abc',
        assets: <String, String>{'a': 'hello', 'b': 'foo'},
      ));
      final seen = <SessionManifest>[];
      final reader = Future<void>(() async {
        for (var i = 0; i < 40; i++) {
          seen.add(await rig.manifest(token));
        }
      });
      for (var i = 0; i < 6; i++) {
        await rig.publish(rig.publishBody(
          kernel: i.isEven ? 'hello world' : 'abc',
          assets: i.isEven
              ? <String, String>{'a': 'bar', 'b': 'foo', 'c': 'hello'}
              : <String, String>{'a': 'hello', 'b': 'foo'},
        ));
      }
      await reader;

      for (final manifest in seen) {
        final kernelIsFirst = manifest.kernel.sha256 == sha256Of['abc'];
        final assetShas = manifest.assets.map((a) => a.sha256).toList();
        if (kernelIsFirst) {
          expect(assetShas, <String>[sha256Of['hello']!, sha256Of['foo']!],
              reason: 'rev ${manifest.rev}');
        } else {
          expect(assetShas,
              <String>[sha256Of['bar']!, sha256Of['foo']!, sha256Of['hello']!],
              reason: 'rev ${manifest.rev}');
        }
      }
    });
  });
}
