import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// `perch serve` and project shells.
///
/// - `POST /control/publish` takes optional `shellKind` (`generic` default,
///   `project`), `flavor` and `appId` (the last two only with `project`); they
///   go into the manifest; invalid ones are 400 naming the field;
/// - `GET /control/session` is `{rev}` before anything is published, then
///   `{rev, engineRev, shellKey, shellKind}` and `appId` of a project session;
/// - the landing page always has the generic shell's link; while the published
///   session is a project's with an `appId`, it also has `Open <projectName>`
///   with `package=<appId>`.
/// The bootstrap: a project app can't pair before the landing page offers it,
/// and nothing is published before a phone with it is paired. So:
/// - `POST /control/app` `{appId, projectName}` (control secret as the other
///   control calls) -> 200 `{}`: the landing page offers that app. It publishes
///   nothing (the revision and the session stay). A missing or invalid field is
///   400 naming it;
/// - serve offers one app at a time: the latest registration or project publish
///   with an `appId`; a generic publish withdraws it;
/// - it is kept in memory only: a restarted serve offers no app until the next
///   `perch wifi install` (a stale button for an app of another day is worse
///   than registering again, which every install does).
Map<String, Object?> projectBody(ServeRig rig, {String name = 'hello_app'}) =>
    rig.publishBody(projectName: name)
      ..['shellKind'] = 'project'
      ..['flavor'] = 'dev'
      ..['appId'] = 'com.example.app.dev';

String link(ServeRig rig, String package) =>
    'intent://connect?host=127.0.0.1&port=${rig.server.port}'
    '&code=${rig.server.currentPairingCode}'
    '#Intent;scheme=perch;package=$package;end';

Future<String> landing(ServeRig rig) async =>
    (await rig.send('GET', rig.main('/c/${rig.server.currentPairingCode}')))
        .text;

void main() {
  group('publishing a project session', () {
    test('the manifest carries the kind, flavor and app id', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      expect((await rig.publish(projectBody(rig))).status, 200);
      final m = await rig.manifest(token);
      expect(m.shellKind, 'project');
      expect(m.flavor, 'dev');
      expect(m.appId, 'com.example.app.dev');
    });

    test('without them it is generic', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await rig.publish();
      final m = await rig.manifest(token);
      expect(m.shellKind, 'generic');
      expect(m.flavor, isNull);
      expect(m.appId, isNull);
    });

    test('invalid values are refused by name and publish nothing', () async {
      final rig = await ServeRig.start();
      for (final (field, value) in <(String, Object)>[
        ('shellKind', 'other'),
        ('shellKind', 1),
        ('flavor', 'a b'),
        ('appId', 'nodots'),
        ('appId', 'com.app;end'),
      ]) {
        final response = await rig.publish(projectBody(rig)..[field] = value);
        expect(response.status, 400, reason: '$field $value');
        expect(response.text, contains(field));
      }
      final generic =
          await rig.publish(rig.publishBody()..['appId'] = 'com.example.app');
      expect(generic.status, 400);
      expect(rig.server.rev, 0);
    });

    test('control/session says what a phone needs', () async {
      final rig = await ServeRig.start();
      Future<Map<String, Object?>> session() async =>
          (await rig.send('GET', rig.control('/control/session'),
                  headers: rig.secret))
              .map;
      expect(await session(), <String, Object?>{'rev': 0});
      await rig.publish(projectBody(rig));
      expect(await session(), <String, Object?>{
        'rev': 1,
        'engineRev': '371f77202a73',
        'shellKey': 'a1b2c3d4',
        'shellKind': 'project',
        'appId': 'com.example.app.dev',
      });
      await rig.publish();
      expect((await session())['shellKind'], 'generic');
    });
  });

  group('registering an app without publishing', () {
    Future<Resp> register(
      ServeRig rig, {
      Object? appId = 'com.example.app.dev',
      Object? name = 'hello_app',
      Map<String, String>? headers,
    }) =>
        rig.send(
          'POST',
          rig.control('/control/app'),
          json: <String, Object?>{
            if (appId != null) 'appId': appId,
            if (name != null) 'projectName': name,
          },
          headers: headers ?? rig.secret,
        );

    test('the landing page offers it next to the generic link', () async {
      final rig = await ServeRig.start();
      final response = await register(rig);
      expect(response.status, 200);
      expect(response.map, <String, Object?>{});
      final page = await landing(rig);
      expect(page, contains(link(rig, 'com.example.app.dev')));
      expect(page, contains('Open hello_app'));
      expect(page, contains(link(rig, 'dev.perch.shell')));
      expect('intent://'.allMatches(page), hasLength(2));
    });

    test('nothing is published', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      await register(rig);
      expect(rig.server.rev, 0);
      final response = await rig.send(
        'GET',
        rig.main('/v1/session', <String, String>{'since': '0'}),
        headers: rig.bearer(token),
      );
      expect(response.status, 204);
    });

    test('it needs the control secret, and is not on the device port',
        () async {
      final rig = await ServeRig.start();
      expect(
          (await register(rig, headers: const <String, String>{})).status, 401);
      final device = await rig.send('POST', rig.main('/control/app'),
          json: <String, Object?>{
            'appId': 'com.example.app',
            'projectName': 'x',
          },
          headers: rig.secret);
      expect(device.status, 404);
      expect(await landing(rig), isNot(contains('com.example.app')));
    });

    test('a bad or missing field is refused by name', () async {
      final rig = await ServeRig.start();
      for (final (field, appId, name) in <(String, Object?, Object?)>[
        ('appId', null, 'x'),
        ('appId', 'nodots', 'x'),
        ('appId', 'com.app;end', 'x'),
        ('appId', 7, 'x'),
        ('projectName', 'com.example.app', null),
        ('projectName', 'com.example.app', ''),
        ('projectName', 'com.example.app', 3),
      ]) {
        final response = await register(rig, appId: appId, name: name);
        expect(response.status, 400, reason: '$appId $name');
        expect(response.text, contains(field));
      }
      expect('intent://'.allMatches(await landing(rig)), hasLength(1));
    });

    test('the name is escaped', () async {
      final rig = await ServeRig.start();
      await register(rig, name: '<b>"x"</b>');
      expect(await landing(rig), isNot(contains('<b>"x"')));
    });

    test('the latest one is offered, and its publish keeps it', () async {
      final rig = await ServeRig.start();
      await register(rig, appId: 'com.example.old', name: 'old');
      await register(rig);
      expect(await landing(rig), isNot(contains('com.example.old')));
      await rig.publish(projectBody(rig));
      expect(await landing(rig), contains(link(rig, 'com.example.app.dev')));
    });

    test('a generic publish withdraws it', () async {
      final rig = await ServeRig.start();
      await register(rig);
      await rig.publish();
      expect(await landing(rig), isNot(contains('com.example.app.dev')));
    });

    test('a restarted serve offers no app', () async {
      final first = await ServeRig.start();
      await register(first);
      await first.server.close();
      final second = await ServeRig.start(devicesFile: first.devicesFile);
      expect('intent://'.allMatches(await landing(second)), hasLength(1));
    });
  });

  group('the landing page', () {
    test('nothing published: the generic shell only', () async {
      final rig = await ServeRig.start();
      final page = await landing(rig);
      expect(page, contains(link(rig, 'dev.perch.shell')));
      expect('intent://'.allMatches(page), hasLength(1));
    });

    test('a project session adds its app, and keeps the generic shell',
        () async {
      final rig = await ServeRig.start();
      await rig.publish(projectBody(rig));
      final page = await landing(rig);
      expect(page, contains(link(rig, 'com.example.app.dev')));
      expect(page, contains('Open hello_app'));
      expect(page, contains(link(rig, 'dev.perch.shell')));
      expect('intent://'.allMatches(page), hasLength(2));
    });

    test('the name is escaped', () async {
      final rig = await ServeRig.start();
      await rig.publish(projectBody(rig, name: '<b>"x"</b>'));
      expect(await landing(rig), isNot(contains('<b>"x"')));
    });

    test('a later generic session removes the app link', () async {
      final rig = await ServeRig.start();
      await rig.publish(projectBody(rig));
      await rig.publish();
      expect(await landing(rig), isNot(contains('com.example.app.dev')));
    });
  });
}
