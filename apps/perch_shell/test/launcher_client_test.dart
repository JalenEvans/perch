import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:perch_shell/src/launcher_client.dart';

import 'support/fake_host.dart';

/// `LauncherClient` (`lib/src/launcher_client.dart`): Dart's end of the
/// `dev.perch/launcher` channel (the contract is in support/fake_host.dart).
///
/// Pinned API:
/// - `const String kLauncherChannelName = 'dev.perch/launcher'`;
/// - value classes with `==`/`hashCode`:
///   `LauncherServer({required String host, required int port, required String
///   name})`, `RecentProject({required id, required name, required server,
///   required int lastUsed, bool compatible = true, String? reason})`
///   (`compatible` is false only when the map says `false`: a missing or
///   mistyped one is true, as is a recent from an older host; `reason` is
///   the String the host sent, else null), `PairResult({required bool ok, String? error})`,
///   `LauncherState({bool paired = false, LauncherServer? server, List<
///   RecentProject> recents = const [], String shellVersion = '', String
///   engineRev = '', String? lastError, String? link})` with `factory
///   LauncherState.fromMap(Object? map)`: tolerant, never throws (anything that
///   is not a map is the default state; a missing key is its default; a
///   malformed recent or server is skipped / null; numbers may arrive as
///   `int` or `double`);
/// - `LauncherClient({MethodChannel? channel})` (default: the channel above,
///   standard codec) with
///   - `Future<LauncherState> getState()`: never throws (a platform error, a
///     missing plugin or a null answer is the default state);
///   - `Future<PairResult> pair({required String host, required int port,
///     required String code})`: never throws; a platform error is
///     `PairResult(ok: false, error: <the exception's code>)`; an answer
///     without `ok` is not ok;
///   - `Future<void> openProject(String id)`, `forget(String id)`,
///     `clearCache()`, `disconnect()`: complete when the host answers; a
///     `PlatformException` is rethrown;
///   - `Stream<LauncherState> get states` (every `onState` call) and
///     `Stream<String> get links` (the `url` of every `onLink` call), both
///     broadcast, nothing is lost between the first listener and the last;
///   - `void dispose()`: the channel's handler is removed and the streams are
///     closed.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeHost host;
  late LauncherClient client;

  setUp(() {
    host = FakeHost()..install();
    client = LauncherClient();
    addTearDown(client.dispose);
  });

  test('the channel is dev.perch/launcher', () {
    expect(kLauncherChannelName, 'dev.perch/launcher');
    expect(FakeHost.channelName, kLauncherChannelName);
  });

  group('getState', () {
    test('calls getState with no arguments', () async {
      await client.getState();
      expect(host.calls.single.method, 'getState');
      expect(host.calls.single.arguments, isNull);
    });

    test('reads the whole state', () async {
      host.state = stateWith(<String, Object?>{
        'paired': true,
        'server': laptop,
        'recents': <Object?>[
          recent('a1',
              name: 'Alpha', server: 'dev-laptop', lastUsed: 1700000000000),
          recent('b2', name: 'Beta', server: 'other', lastUsed: 5),
        ],
        'lastError': 'Download failed',
        'link': 'perch://connect?host=h&port=1&code=K7MQ3X',
      });
      final state = await client.getState();
      expect(state.paired, isTrue);
      expect(
        state.server,
        const LauncherServer(
            host: '192.168.1.50', port: 8787, name: 'dev-laptop'),
      );
      expect(state.recents, const <RecentProject>[
        RecentProject(
            id: 'a1',
            name: 'Alpha',
            server: 'dev-laptop',
            lastUsed: 1700000000000),
        RecentProject(id: 'b2', name: 'Beta', server: 'other', lastUsed: 5),
      ]);
      expect(state.shellVersion, '3.50.0-perch-371f77202a73-t65d7b7ea');
      expect(state.engineRev, '371f77202a73');
      expect(state.lastError, 'Download failed');
      expect(state.link, 'perch://connect?host=h&port=1&code=K7MQ3X');
    });

    test('the plain state: unpaired, nothing else', () async {
      final state = await client.getState();
      expect(state.paired, isFalse);
      expect(state.server, isNull);
      expect(state.recents, isEmpty);
      expect(state.lastError, isNull);
      expect(state.link, isNull);
    });

    test('keeps the order of the recents', () async {
      host.state = stateWith(<String, Object?>{
        'recents': <Object?>[recent('z'), recent('a'), recent('m')],
      });
      expect((await client.getState()).recents.map((r) => r.id),
          <String>['z', 'a', 'm']);
    });

    test('a missing key is its default; extra keys are ignored', () async {
      host.state = <String, Object?>{'paired': true, 'somethingNew': 1};
      final state = await client.getState();
      expect(state.paired, isTrue);
      expect(state.recents, isEmpty);
      expect(state.shellVersion, '');
      expect(state.engineRev, '');
      expect(state.server, isNull);
    });

    test('numbers may come as doubles', () async {
      host.state = stateWith(<String, Object?>{
        'server': <String, Object?>{'host': 'h', 'port': 8787.0, 'name': 'n'},
        'recents': <Object?>[
          <String, Object?>{...recent('a'), 'lastUsed': 12.0},
        ],
      });
      final state = await client.getState();
      expect(state.server!.port, 8787);
      expect(state.recents.single.lastUsed, 12);
    });

    test('a malformed server or recent is skipped, not fatal', () async {
      host.state = stateWith(<String, Object?>{
        'server': 'nonsense',
        'recents': <Object?>[
          recent('good'),
          'junk',
          <String, Object?>{'id': 3},
          <String, Object?>{'name': 'no id'},
        ],
      });
      final state = await client.getState();
      expect(state.server, isNull);
      expect(state.recents.map((r) => r.id), <String>['good']);
    });

    test('an answer that is not a map, or null, is the default state',
        () async {
      for (final answer in <Object?>[null, 'x', 5, <Object?>[]]) {
        host.overrides['getState'] = (_) => answer;
        expect(await client.getState(), const LauncherState(),
            reason: '$answer');
      }
    });

    test('a platform error is the default state, not an exception', () async {
      host.overrides['getState'] =
          (_) => throw PlatformException(code: 'boom', message: 'x');
      expect(await client.getState(), const LauncherState());
    });

    test('no host at all (a missing plugin) is the default state', () async {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(FakeHost.channel, null);
      expect(await client.getState(), const LauncherState());
    });
  });

  group('the value classes', () {
    test('equality covers every field', () {
      const base = LauncherState(
        paired: true,
        server: LauncherServer(host: 'h', port: 1, name: 'n'),
        recents: <RecentProject>[
          RecentProject(id: 'a', name: 'A', server: 's', lastUsed: 1),
        ],
        shellVersion: 'v',
        engineRev: 'e',
        lastError: 'x',
        link: 'l',
      );
      expect(base, base);
      expect(base.hashCode, base.hashCode);
      expect(
        LauncherState.fromMap(<String, Object?>{
          'paired': true,
          'server': <String, Object?>{'host': 'h', 'port': 1, 'name': 'n'},
          'recents': <Object?>[
            recent('a', name: 'A', server: 's', lastUsed: 1)
          ],
          'shellVersion': 'v',
          'engineRev': 'e',
          'lastError': 'x',
          'link': 'l',
        }),
        base,
      );
      expect(const LauncherState(paired: true), isNot(const LauncherState()));
      expect(
        const LauncherState(shellVersion: 'a'),
        isNot(const LauncherState(shellVersion: 'b')),
      );
      expect(
        const PairResult(ok: false, error: 'x'),
        isNot(const PairResult(ok: false, error: 'y')),
      );
      expect(const PairResult(ok: true), const PairResult(ok: true));
    });

    test('a recent that needs another shell, and its reason', () {
      final state = LauncherState.fromMap(<String, Object?>{
        'recents': <Object?>[
          recent('a',
              compatible: false, reason: 'Run flutter run -d perch once'),
          recent('b'),
        ],
      });
      expect(state.recents[0].compatible, isFalse);
      expect(state.recents[0].reason, 'Run flutter run -d perch once');
      expect(state.recents[1].compatible, isTrue);
      expect(state.recents[1].reason, isNull);
      expect(
        state.recents[0],
        const RecentProject(
          id: 'a',
          name: 'hello_app',
          server: 'dev-laptop',
          lastUsed: 0,
          compatible: false,
          reason: 'Run flutter run -d perch once',
        ),
      );
    });

    test('a recent without compatible (an older host) is compatible', () {
      final map = recent('a')..remove('compatible');
      map.remove('reason');
      final r = LauncherState.fromMap(<String, Object?>{
        'recents': <Object?>[map],
      }).recents.single;
      expect(r.compatible, isTrue);
      expect(r.reason, isNull);
    });

    test('a mistyped compatible is true and a mistyped reason is null', () {
      final r = LauncherState.fromMap(<String, Object?>{
        'recents': <Object?>[
          <String, Object?>{...recent('a'), 'compatible': 'no', 'reason': 7},
        ],
      }).recents.single;
      expect(r.compatible, isTrue);
      expect(r.reason, isNull);
    });

    test('compatible and reason are part of the equality', () {
      const a = RecentProject(id: 'a', name: 'A', server: 's', lastUsed: 1);
      expect(
        a,
        isNot(const RecentProject(
            id: 'a', name: 'A', server: 's', lastUsed: 1, compatible: false)),
      );
      expect(
        const RecentProject(
            id: 'a',
            name: 'A',
            server: 's',
            lastUsed: 1,
            compatible: false,
            reason: 'x'),
        isNot(const RecentProject(
            id: 'a',
            name: 'A',
            server: 's',
            lastUsed: 1,
            compatible: false,
            reason: 'y')),
      );
    });

    test('fromMap of anything that is not a map is the default state', () {
      for (final input in <Object?>[null, 'x', 1, <Object?>[]]) {
        expect(LauncherState.fromMap(input), const LauncherState());
      }
    });
  });

  group('pair', () {
    test('sends host, port (an int) and the code', () async {
      await client.pair(host: '192.168.1.50', port: 8787, code: 'K7MQ3X');
      final call = host.calls.single;
      expect(call.method, 'pair');
      expect(call.arguments, <String, Object?>{
        'host': '192.168.1.50',
        'port': 8787,
        'code': 'K7MQ3X',
      });
      expect((call.arguments as Map)['port'], isA<int>());
    });

    test('ok', () async {
      expect(
        await client.pair(host: 'h', port: 1, code: 'K7MQ3X'),
        const PairResult(ok: true),
      );
    });

    test('an error code comes through', () async {
      host.pairResult = <String, Object?>{'ok': false, 'error': 'wrong_code'};
      expect(
        await client.pair(host: 'h', port: 1, code: 'K7MQ3X'),
        const PairResult(ok: false, error: 'wrong_code'),
      );
    });

    test('an answer without ok is not ok', () async {
      host.pairResult = <String, Object?>{};
      expect(
          (await client.pair(host: 'h', port: 1, code: 'K7MQ3X')).ok, isFalse);
      host.overrides['pair'] = (_) => null;
      expect(
          (await client.pair(host: 'h', port: 1, code: 'K7MQ3X')).ok, isFalse);
    });

    test('a platform error is not ok, with the code as the error', () async {
      host.overrides['pair'] =
          (_) => throw PlatformException(code: 'unreachable', message: 'm');
      expect(
        await client.pair(host: 'h', port: 1, code: 'K7MQ3X'),
        const PairResult(ok: false, error: 'unreachable'),
      );
    });
  });

  group('the other calls', () {
    test('openProject sends the id', () async {
      await client.openProject('a1');
      expect(host.calls.single.method, 'openProject');
      expect(host.calls.single.arguments, <String, Object?>{'id': 'a1'});
    });

    test('forget sends the id', () async {
      await client.forget('a1');
      expect(host.calls.single.method, 'forget');
      expect(host.calls.single.arguments, <String, Object?>{'id': 'a1'});
    });

    test('clearCache and disconnect send nothing', () async {
      await client.clearCache();
      await client.disconnect();
      expect(host.names, <String>['clearCache', 'disconnect']);
      expect(host.calls[0].arguments, isNull);
      expect(host.calls[1].arguments, isNull);
    });

    test('a platform error is rethrown', () async {
      for (final m in <String>[
        'openProject',
        'forget',
        'clearCache',
        'disconnect'
      ]) {
        host.overrides[m] =
            (_) => throw PlatformException(code: 'x', message: 'nope');
      }
      final calls = <Future<void> Function()>[
        () => client.openProject('a'),
        () => client.forget('a'),
        () => client.clearCache(),
        () => client.disconnect(),
      ];
      for (final call in calls) {
        await expectLater(call(), throwsA(isA<PlatformException>()));
      }
    });
  });

  group('events from the host', () {
    test('onState reaches the states stream', () async {
      final seen = <LauncherState>[];
      final sub = client.states.listen(seen.add);
      addTearDown(sub.cancel);
      await host.pushState(stateWith(<String, Object?>{
        'paired': true,
        'server': laptop,
        'recents': <Object?>[recent('a1')],
      }));
      await Future<void>.delayed(Duration.zero);
      expect(seen, hasLength(1));
      expect(seen.single.paired, isTrue);
      expect(seen.single.server!.name, 'dev-laptop');
      expect(seen.single.recents.single.id, 'a1');
    });

    test('every event arrives, in order', () async {
      final seen = <String?>[];
      final sub = client.states.listen((s) => seen.add(s.lastError));
      addTearDown(sub.cancel);
      for (final e in <String>['one', 'two', 'three']) {
        await host.pushState(stateWith(<String, Object?>{'lastError': e}));
      }
      await Future<void>.delayed(Duration.zero);
      expect(seen, <String?>['one', 'two', 'three']);
    });

    test('onLink reaches the links stream', () async {
      final seen = <String>[];
      final sub = client.links.listen(seen.add);
      addTearDown(sub.cancel);
      await host.pushLink('perch://connect?host=h&port=1&code=K7MQ3X');
      await host.pushLink('http://h:1/c/K7MQ3X');
      await Future<void>.delayed(Duration.zero);
      expect(seen, <String>[
        'perch://connect?host=h&port=1&code=K7MQ3X',
        'http://h:1/c/K7MQ3X',
      ]);
    });

    test('the streams are broadcast: two listeners both hear', () async {
      final a = <LauncherState>[];
      final b = <LauncherState>[];
      final s1 = client.states.listen(a.add);
      final s2 = client.states.listen(b.add);
      addTearDown(s1.cancel);
      addTearDown(s2.cancel);
      await host.pushState(stateWith(<String, Object?>{'paired': true}));
      await Future<void>.delayed(Duration.zero);
      expect(a, hasLength(1));
      expect(b, hasLength(1));
    });

    test('a state event of garbage is the default state, not a crash',
        () async {
      final seen = <LauncherState>[];
      final sub = client.states.listen(seen.add);
      addTearDown(sub.cancel);
      await host.push('onState', 'garbage');
      await Future<void>.delayed(Duration.zero);
      expect(seen, <LauncherState>[const LauncherState()]);
    });

    test('a link event without a url is ignored', () async {
      final seen = <String>[];
      final sub = client.links.listen(seen.add);
      addTearDown(sub.cancel);
      await host.push('onLink', <String, Object?>{'nope': 1});
      await host.push('onLink', null);
      await Future<void>.delayed(Duration.zero);
      expect(seen, isEmpty);
    });

    test('an unknown method from the host is ignored', () async {
      await host.push('somethingNew', <String, Object?>{'a': 1});
    });

    test('dispose closes the streams and removes the handler', () async {
      final fresh = LauncherClient();
      var done = false;
      fresh.states.listen((_) {}, onDone: () => done = true);
      fresh.dispose();
      await Future<void>.delayed(Duration.zero);
      expect(done, isTrue);
      // After dispose the host's events find no handler (no exception here).
      await host.pushState(stateWith(<String, Object?>{'paired': true}));
    });

    test('dispose twice is fine', () {
      final fresh = LauncherClient();
      fresh.dispose();
      fresh.dispose();
    });
  });

  group('a client on another channel', () {
    test('uses that channel', () async {
      const other = MethodChannel('some.other/channel');
      final calls = <String>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(other, (call) async {
        calls.add(call.method);
        return <String, Object?>{'paired': true};
      });
      addTearDown(() => TestDefaultBinaryMessengerBinding
          .instance.defaultBinaryMessenger
          .setMockMethodCallHandler(other, null));
      final custom = LauncherClient(channel: other);
      addTearDown(custom.dispose);
      expect((await custom.getState()).paired, isTrue);
      expect(calls, <String>['getState']);
      expect(host.calls, isEmpty);
    });
  });

  test('calls can overlap', () async {
    final gate = Completer<Object?>();
    host.overrides['pair'] = (_) => gate.future;
    final pending = client.pair(host: 'h', port: 1, code: 'K7MQ3X');
    final state = await client.getState();
    expect(state.paired, isFalse);
    gate.complete(<String, Object?>{'ok': true});
    expect((await pending).ok, isTrue);
  });
}
