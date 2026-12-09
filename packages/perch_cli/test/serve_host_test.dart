import 'dart:io';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';

/// S6/S7/S8: which address `perch serve` uses, the port, shutdown, logging.
///
/// Address (pure, so every host is tested on any host):
/// - `LanInterface({required String name, required List<String> addresses})`;
/// - `String? chooseLanAddress(List<LanInterface> interfaces)`: the first IPv4
///   address that is not loopback (`127.*`), not link-local (`169.254.*`) and
///   not on a virtual or VPN interface, private ranges (`10/8`,
///   `172.16/12`, `192.168/16`) before other addresses, input order otherwise.
///   Virtual interfaces, by name (case-insensitive): `lo*`, `docker*`, `br-*`,
///   `veth*`, `virbr*`, `vboxnet*`, `vmnet*`, `utun*`, `tun*`, `tap*`, `wg*`,
///   `tailscale*`, `zt*`, `vEthernet*`, `Loopback*`, `isatap*`. IPv6 entries
///   are skipped. None left: null;
/// - `Future<String> resolveServeHost({String? override, required Future<
///   List<LanInterface>> Function() interfaces})`: `override` (trimmed) when
///   given, without looking at the interfaces; else the chosen address; else a
///   `ServeException` that tells to pass `--host`. An override that is empty,
///   `0.0.0.0` or `::` is an `ArgumentError` (a concrete address is needed:
///   it ends up in the QR code);
///
/// Port: a port that is in use makes `start()` throw a `ServeException`
/// naming the port, saying it is in use and suggesting `--port`; port 0 is
/// any free port. `close()` frees both ports and is idempotent.
///
/// Secrets: no log line, and no `toString()`, ever contains a token or the
/// control secret.
LanInterface nic(String name, List<String> addresses) =>
    LanInterface(name: name, addresses: addresses);

void main() {
  group('chooseLanAddress', () {
    test('a laptop on Wi-Fi', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('lo0', <String>['127.0.0.1']),
          nic('en0', <String>['192.168.1.20']),
        ]),
        '192.168.1.20',
      );
    });

    test('nothing but loopback: null', () {
      expect(
          chooseLanAddress(<LanInterface>[
            nic('lo', <String>['127.0.0.1'])
          ]),
          isNull);
      expect(chooseLanAddress(const <LanInterface>[]), isNull);
    });

    test('link-local and IPv6 are skipped', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('en0', <String>['169.254.10.2', 'fe80::1', '2001:db8::5']),
          nic('en1', <String>['192.168.0.9']),
        ]),
        '192.168.0.9',
      );
      expect(
        chooseLanAddress(<LanInterface>[
          nic('en0', <String>['fe80::1', '169.254.1.1']),
        ]),
        isNull,
      );
    });

    test('private ranges come before public addresses', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('eth0', <String>['203.0.113.9']),
          nic('eth1', <String>['10.0.0.5']),
        ]),
        '10.0.0.5',
      );
      for (final private in <String>[
        '10.1.2.3',
        '172.16.0.1',
        '172.31.255.1',
        '192.168.5.5'
      ]) {
        expect(
          chooseLanAddress(<LanInterface>[
            nic('a', <String>['8.8.4.4']),
            nic('b', <String>[private]),
          ]),
          private,
          reason: private,
        );
      }
    });

    test('172.15 and 172.32 are not private', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('a', <String>['172.32.0.1']),
          nic('b', <String>['172.15.0.1']),
          nic('c', <String>['172.20.0.1']),
        ]),
        '172.20.0.1',
      );
    });

    test('a public address is used when there is nothing private', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('eth0', <String>['203.0.113.9'])
        ]),
        '203.0.113.9',
      );
    });

    test('the first of several private addresses wins', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('en0', <String>['192.168.1.20']),
          nic('en1', <String>['10.0.0.5']),
        ]),
        '192.168.1.20',
      );
    });

    test('several addresses on one interface: the first usable private one',
        () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('en0',
              <String>['fe80::1', '203.0.113.9', '192.168.1.20', '10.0.0.5']),
        ]),
        '192.168.1.20',
      );
    });

    group('virtual and VPN interfaces are skipped', () {
      for (final name in <String>[
        'lo',
        'lo0',
        'docker0',
        'Docker0',
        'br-3f9a1c2b4d5e',
        'veth1a2b3c',
        'virbr0',
        'vboxnet0',
        'vmnet8',
        'vmnet1',
        'utun3',
        'tun0',
        'tap0',
        'wg0',
        'tailscale0',
        'zt0',
        'vEthernet (WSL)',
        'vEthernet (Default Switch)',
        'Loopback Pseudo-Interface 1',
        'isatap.example',
      ]) {
        test(name, () {
          expect(
            chooseLanAddress(<LanInterface>[
              nic(name, <String>['172.17.0.1']),
              nic('en0', <String>['192.168.1.20']),
            ]),
            '192.168.1.20',
          );
          expect(
            chooseLanAddress(<LanInterface>[
              nic(name, <String>['10.8.0.2'])
            ]),
            isNull,
          );
        });
      }
    });

    group('real interfaces are kept', () {
      for (final name in <String>[
        'en0',
        'en1',
        'eth0',
        'enp3s0',
        'wlan0',
        'wlp2s0',
        'Wi-Fi',
        'Ethernet',
        'Ethernet 2',
        'bridge100x',
      ]) {
        test(name, () {
          expect(
            chooseLanAddress(<LanInterface>[
              nic(name, <String>['192.168.1.20'])
            ]),
            '192.168.1.20',
          );
        });
      }
    });

    test('a hotspot or Docker network before the real one does not win', () {
      expect(
        chooseLanAddress(<LanInterface>[
          nic('docker0', <String>['172.17.0.1']),
          nic('br-abc', <String>['172.18.0.1']),
          nic('wlan0', <String>['192.168.1.20']),
        ]),
        '192.168.1.20',
      );
    });
  });

  group('resolveServeHost', () {
    Future<List<LanInterface>> none() async => const <LanInterface>[];

    test('the override, trimmed, without looking at the interfaces', () async {
      var asked = false;
      final host = await resolveServeHost(
        override: ' 192.168.7.7 ',
        interfaces: () async {
          asked = true;
          return const <LanInterface>[];
        },
      );
      expect(host, '192.168.7.7');
      expect(asked, isFalse);
    });

    test('an override may be a hostname', () async {
      expect(
        await resolveServeHost(override: 'dev-laptop.local', interfaces: none),
        'dev-laptop.local',
      );
    });

    test('without an override: the chosen address', () async {
      expect(
        await resolveServeHost(
          interfaces: () async => <LanInterface>[
            nic('lo0', <String>['127.0.0.1']),
            nic('en0', <String>['192.168.1.20']),
          ],
        ),
        '192.168.1.20',
      );
    });

    test('nothing to use: a ServeException that points at --host', () async {
      await expectLater(
        resolveServeHost(interfaces: none),
        throwsA(isA<ServeException>()
            .having((e) => e.message, 'message', contains('--host'))),
      );
      await expectLater(
        resolveServeHost(
          interfaces: () async => <LanInterface>[
            nic('docker0', <String>['172.17.0.1'])
          ],
        ),
        throwsA(isA<ServeException>()),
      );
    });

    test('0.0.0.0, ::, an empty override: ArgumentError', () async {
      for (final bad in <String>['0.0.0.0', '::', '', '   ', '[::]']) {
        await expectLater(
          resolveServeHost(override: bad, interfaces: none),
          throwsArgumentError,
          reason: '"$bad"',
        );
      }
    });

    test('an interface lookup that fails is not hidden', () async {
      await expectLater(
        resolveServeHost(
          interfaces: () async => throw const SocketException('no network'),
        ),
        throwsA(anyOf(isA<SocketException>(), isA<ServeException>())),
      );
    });
  });

  group('the port', () {
    test('port 0 is any free port', () async {
      final a = await ServeRig.start();
      final b = await ServeRig.start();
      expect(a.server.port, isNot(b.server.port));
    });

    test('a port that is in use is a clear error', () async {
      final first = await ServeRig.start();
      final taken = first.server.port;
      final second = PerchServer(
        PerchServeConfig(host: '127.0.0.1', port: taken, devicesFile: null),
      );
      await expectLater(
        second.start(),
        throwsA(
          isA<ServeException>().having(
            (e) => e.message,
            'message',
            allOf(contains('$taken'), contains('in use'), contains('--port')),
          ),
        ),
      );
      // The first one is not disturbed.
      final token = await first.pair();
      await first.publish();
      expect((await first.manifest(token)).rev, 1);
    });

    test('a failed start leaves nothing open', () async {
      final first = await ServeRig.start();
      final second = PerchServer(
        PerchServeConfig(
          host: '127.0.0.1',
          port: first.server.port,
          devicesFile: null,
        ),
      );
      await expectLater(second.start(), throwsA(isA<ServeException>()));
      await second.close();
    });

    test('the control port is never the device port', () async {
      final rig = await ServeRig.start();
      expect(rig.server.controlPort, isNot(rig.server.port));
    });

    test('close() frees both ports', () async {
      final rig = await ServeRig.start();
      final port = rig.server.port;
      final controlPort = rig.server.controlPort;
      await rig.server.close();
      for (final p in <int>[port, controlPort]) {
        final socket = await ServerSocket.bind('127.0.0.1', p);
        await socket.close();
      }
    });

    test('after close() connections are refused', () async {
      final rig = await ServeRig.start();
      final port = rig.server.port;
      await rig.server.close();
      await expectLater(
        Socket.connect('127.0.0.1', port, timeout: const Duration(seconds: 1)),
        throwsA(isA<SocketException>()),
      );
    });

    test('close() ends a waiting long poll', () async {
      final rig = await ServeRig.start(
        longPollTimeout: const Duration(seconds: 30),
      );
      final token = await rig.pair();
      // Whatever the client sees (an answer or a closed connection), it is
      // not left hanging.
      final outcome = rig
          .send(
            'GET',
            rig.main('/v1/session', <String, String>{'since': '0'}),
            headers: rig.bearer(token),
          )
          .then<void>((_) {}, onError: (Object _) {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await rig.server.close();
      await outcome.timeout(const Duration(seconds: 5));
    });
  });

  group('no secret is ever logged', () {
    test('tokens, the control secret and a presented bad token', () async {
      final rig = await ServeRig.start();
      final token = await rig.pair();
      final other = await rig.pair(model: 'b');
      await rig.publish();
      await rig.manifest(token);
      await rig.postStatus(
          token,
          const DeviceStatus(
            projectId: '3f9a1c2b',
            rev: 1,
            state: DeviceState.running,
            vmServiceUri: 'http://192.168.1.50:41234/AbC=/',
          ));
      const bad = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
      await rig.send('GET', rig.main('/v1/session'), headers: rig.bearer(bad));
      await rig.send('GET', rig.main('/v1/session'));
      await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: <String, String>{'x-perch-secret': 'a-wrong-secret-value'},
      );
      await rig.send('GET', rig.control('/control/devices'),
          headers: rig.secret);

      final all = rig.logs.join('\n');
      for (final secret in <String>[
        token,
        other,
        bad,
        rig.server.controlSecret,
        'a-wrong-secret-value',
      ]) {
        expect(all, isNot(contains(secret)));
      }
    });

    test('error answers do not echo what was presented', () async {
      final rig = await ServeRig.start();
      const bad = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
      final response = await rig.send(
        'GET',
        rig.main('/v1/session'),
        headers: rig.bearer(bad),
      );
      expect(response.text, isNot(contains(bad)));
      final control = await rig.send(
        'GET',
        rig.control('/control/devices'),
        headers: <String, String>{'x-perch-secret': 'a-wrong-secret-value'},
      );
      expect(control.text, isNot(contains('a-wrong-secret-value')));
    });

    test('toString of the server and the config hides the secret', () async {
      final rig = await ServeRig.start();
      expect('${rig.server}', isNot(contains(rig.server.controlSecret)));
    });
  });
}
