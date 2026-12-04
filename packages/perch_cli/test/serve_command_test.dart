import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/qr.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/serve_rig.dart';
import 'support/shell_rig.dart' show noDirectories, noFiles;
import 'support/wifi_rig.dart' show phoneStatus, waitFor;

/// `perch serve [--host <ip>] [--port <n>]` (lib/src/serve_command.dart).
///
/// Long running (`isLongRunningCommand`): it starts a `PerchServer` and prints,
/// to stdout,
/// - the landing URL `http://<host>:<port>/c/<CODE>` on a line of its own;
/// - the pairing code as `ABC-234` (`formatPairingCode`);
/// - a QR code of the landing URL: `renderQr(url, ansi: <ansi>)`
///   (lib/src/serve/qr.dart), through the `String Function(String data, {bool
///   ansi})? renderQr` seam of `run()`, written verbatim. `ansi` is true when
///   stdout is a terminal (the `bool? stdoutIsTerminal` seam of `run()`;
///   default `stdout.hasTerminal`) AND the `NO_COLOR` variable of `environment`
///   is unset or empty (any non-empty value turns colors off, no-color.org);
///   otherwise false (plain blocks, for copy and paste). The URL and the code
///   are always printed as text as well, in both modes;
/// then one status line per event, from the devices (polled every
/// `serveStatusInterval`, 1 s by default): `Phone paired: <model>` when a phone
/// pairs, and `<model>: <state>` plus ` - <message>` (when it has one) when
/// its status changes. A token or the control secret is never printed.
/// A pairing uses up the code, so after each one the banner (landing URL, code
/// and QR code) is printed again with the new code, for the next phone.
/// `serve.json` is written under `<HOME>/.perch/` and removed at the end.
/// When `terminate` completes the server is closed and the exit code is 130
/// (like `prepare`).
///
/// Options: `--host <ip>` (default: `resolveServeHost` over the
/// `networkInterfaces` seam, which defaults to the machine's interfaces),
/// `--port <n>` 0..65535 (default 8787; 0 is any free port). A bad option, an
/// unknown argument, or a host that cannot be used (`0.0.0.0`, empty) is a
/// usage error (64). No address and no `--host`: exit 1, stderr says `--host`.
/// A port in use: exit 1, stderr says it is in use and suggests `--port`.
///
/// Seams of `run()` for it: `Random? random`, `Duration? serveStatusInterval`,
/// `Future<List<LanInterface>> Function()? networkInterfaces`,
/// `String Function(String, {bool ansi})? renderQr`, `bool? stdoutIsTerminal`,
/// plus the existing `environment`,
/// `terminate`, `clock`.
class ServeCli {
  ServeCli._(this.tmp);

  static ServeCli create() {
    final tmp = Directory.systemTemp.createTempSync('perch_serve_cli_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    return ServeCli._(tmp);
  }

  final Directory tmp;
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final Completer<void> stop = Completer<void>();
  final List<String> qrCalls = <String>[];
  final List<bool> ansiCalls = <bool>[];
  bool terminal = true;
  Map<String, String> extraEnv = const <String, String>{};
  Future<int>? _result;

  String get home => '${tmp.path}/home';
  String get statePath => '$home/.perch/serve.json';
  String get outText => out.toString();
  String get errText => err.toString();

  Future<int> start(
    List<String> args, {
    bool fakeQr = true,
    Future<List<LanInterface>> Function()? networkInterfaces,
  }) {
    Directory(home).createSync(recursive: true);
    return _result = run(
      args,
      runner: (e, a) async => ProcessResult(0, 1, '', 'not available'),
      out: out,
      err: err,
      operatingSystem: 'macos',
      listDir: noDirectories,
      fileExists: noFiles,
      environment: <String, String>{'HOME': home, ...extraEnv},
      stdoutIsTerminal: terminal,
      terminate: stop.future,
      serveStatusInterval: const Duration(milliseconds: 50),
      networkInterfaces: networkInterfaces,
      renderQr: fakeQr
          ? (data, {bool ansi = true}) {
              qrCalls.add(data);
              ansiCalls.add(ansi);
              return 'QR-ART<$data|${ansi ? 'ansi' : 'plain'}>';
            }
          : null,
    ).timeout(const Duration(seconds: 20));
  }

  /// Starts `perch serve` on loopback and waits for its banner.
  Future<void> serve([List<String> extra = const <String>[]]) async {
    unawaited(
        start(<String>['serve', '--host', '127.0.0.1', '--port', '0', ...extra])
            .then<void>((_) {}, onError: (Object _) {}));
    await waitFor(() => _landing != null, reason: 'the landing URL');
  }

  RegExpMatch? get _landing =>
      RegExp(r'http://127\.0\.0\.1:(\d+)/c/([A-Z2-9]{6})').firstMatch(outText);

  int get port => int.parse(_landing![1]!);
  String get code => _landing![2]!;
  String get landing => _landing![0]!;

  /// How many banners were printed (landing URLs alone on their line).
  int get banners => outText
      .split('\n')
      .where((l) =>
          RegExp(r'^http://127\.0\.0\.1:\d+/c/[A-Z2-9]{6}$').hasMatch(l.trim()))
      .length;

  /// The newest banner: after each pairing `perch serve` prints the landing
  /// URL, the code and the QR code again, for the next phone.
  RegExpMatch get newest => RegExp(r'http://127\.0\.0\.1:(\d+)/c/([A-Z2-9]{6})')
      .allMatches(outText)
      .last;

  Uri main(String path) => Uri.parse('http://127.0.0.1:$port$path');

  static int _attempts = 0;

  Future<String> pair({
    String model = 'SM-S936U',
    String? code,
    String? attemptId,
  }) async {
    final response = await sendHttp(
      'POST',
      main('/v1/pair'),
      json: PairRequest(
        code: code ?? newest[2]!,
        attemptId: attemptId ??
            'cli-attempt-${(_attempts++).toString().padLeft(8, '0')}',
        device: DeviceInfo(
          model: model,
          androidSdk: 36,
          shellVersionName: '3.50.0-perch-371f77202a73-t65d7b7ea',
        ),
      ).toJson(),
    );
    expect(response.status, 200, reason: response.text);
    return PairResponse.fromJson(response.json).token;
  }

  Future<void> status(String token, DeviceStatus status) async {
    final response = await sendHttp(
      'POST',
      main('/v1/status'),
      json: status.toJson(),
      headers: <String, String>{'authorization': 'Bearer $token'},
    );
    expect(response.status, 204);
  }

  Future<int> finish() {
    if (!stop.isCompleted) stop.complete();
    return _result!;
  }
}

Future<List<LanInterface>> noInterfaces() async => const <LanInterface>[];

void main() {
  group('isLongRunningCommand', () {
    test('serve is long running, with any options', () {
      for (final args in <List<String>>[
        <String>['serve'],
        <String>['serve', '--host', '10.0.0.2'],
        <String>['serve', '--port', '0'],
        <String>['serve', '--host=10.0.0.2', '--port=8787'],
      ]) {
        expect(isLongRunningCommand(args), isTrue, reason: '$args');
      }
    });

    test('wifi run is, and the other wifi commands are not', () {
      expect(isLongRunningCommand(<String>['wifi', 'run']), isTrue);
      for (final sub in <String>['ping', 'uninstall']) {
        expect(isLongRunningCommand(<String>['wifi', sub]), isFalse,
            reason: sub);
      }
      expect(
          isLongRunningCommand(<String>['wifi', 'install', '/tmp/b']), isFalse);
      expect(isLongRunningCommand(<String>['wifi', 'install', 'run']), isFalse);
    });

    test('look-alikes are not', () {
      for (final args in <List<String>>[
        <String>['served'],
        <String>['serve-all'],
        <String>['android', 'serve'],
        <String>['shell', 'serve'],
        <String>['setup', '--wifi'],
        <String>['wifi'],
        <String>['run'],
        <String>['doctor', 'serve'],
      ]) {
        expect(isLongRunningCommand(args), isFalse, reason: '$args');
      }
    });
  });

  group('the banner', () {
    test('landing URL, formatted code and QR code', () async {
      final cli = ServeCli.create();
      await cli.serve();
      expect(cli.landing, 'http://127.0.0.1:${cli.port}/c/${cli.code}');
      expect(cli.outText, contains(formatPairingCode(cli.code)));
      expect(cli.qrCalls, <String>[cli.landing]);
      expect(cli.outText, contains('QR-ART<${cli.landing}|ansi>'));
      expect(await cli.finish(), 130);
    });

    test('the landing URL is on a line of its own', () async {
      final cli = ServeCli.create();
      await cli.serve();
      expect(
        cli.outText.split('\n').map((l) => l.trim()),
        contains(cli.landing),
      );
      await cli.finish();
    });

    test('the QR code is the real renderQr by default (a terminal: ansi)',
        () async {
      final cli = ServeCli.create();
      unawaited(cli.start(
          <String>['serve', '--host', '127.0.0.1', '--port', '0'],
          fakeQr: false).then<void>((_) {}, onError: (Object _) {}));
      await waitFor(() => cli._landing != null);
      expect(cli.outText, contains(renderQr(cli.landing)));
      expect(cli.outText, contains(renderQr(cli.landing, ansi: true)));
      expect(cli.outText, contains(cli.landing), reason: 'also as text');
      expect(cli.outText, contains(formatPairingCode(cli.code)));
      await cli.finish();
    });

    test('not a terminal: plain blocks, no escapes anywhere', () async {
      final cli = ServeCli.create()..terminal = false;
      unawaited(cli.start(
          <String>['serve', '--host', '127.0.0.1', '--port', '0'],
          fakeQr: false).then<void>((_) {}, onError: (Object _) {}));
      await waitFor(() => cli._landing != null);
      expect(cli.outText, contains(renderQr(cli.landing, ansi: false)));
      expect(cli.outText, isNot(contains('\x1b')));
      expect(cli.outText, contains(cli.landing), reason: 'also as text');
      expect(cli.outText, contains(formatPairingCode(cli.code)));
      await cli.finish();
    });

    group('ansi or plain', () {
      Future<ServeCli> served({
        bool terminal = true,
        Map<String, String> env = const <String, String>{},
      }) async {
        final cli = ServeCli.create()
          ..terminal = terminal
          ..extraEnv = env;
        await cli.serve();
        return cli;
      }

      test('a terminal, NO_COLOR unset: ansi', () async {
        final cli = await served();
        expect(cli.ansiCalls, <bool>[true]);
        await cli.finish();
      });

      test('not a terminal: plain', () async {
        final cli = await served(terminal: false);
        expect(cli.ansiCalls, <bool>[false]);
        expect(cli.outText, contains('QR-ART<${cli.landing}|plain>'));
        await cli.finish();
      });

      test('a terminal but NO_COLOR set: plain', () async {
        for (final value in <String>['1', 'true', 'anything']) {
          final cli = await served(env: <String, String>{'NO_COLOR': value});
          expect(cli.ansiCalls, <bool>[false], reason: 'NO_COLOR=$value');
          await cli.finish();
        }
      });

      test('an empty NO_COLOR is as good as unset', () async {
        final cli = await served(env: <String, String>{'NO_COLOR': ''});
        expect(cli.ansiCalls, <bool>[true]);
        await cli.finish();
      });

      test('not a terminal and NO_COLOR: plain', () async {
        final cli = await served(
            terminal: false, env: <String, String>{'NO_COLOR': '1'});
        expect(cli.ansiCalls, <bool>[false]);
        await cli.finish();
      });

      test('the URL and the code are text in every mode', () async {
        for (final terminal in <bool>[true, false]) {
          final cli = await served(terminal: terminal);
          expect(
            cli.outText.split('\n').map((l) => l.trim()),
            contains(cli.landing),
            reason: 'terminal: $terminal',
          );
          expect(cli.outText, contains(formatPairingCode(cli.code)));
          await cli.finish();
        }
      });

      test('the next banner, after a pairing, uses the same mode', () async {
        final cli = await served(terminal: false);
        await cli.pair();
        await waitFor(() => cli.banners >= 2, reason: 'the second banner');
        expect(cli.ansiCalls, <bool>[false, false]);
        await cli.finish();
      });
    });

    test('goes to stdout, nothing to stderr', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await cli.finish();
      expect(cli.errText, isEmpty);
    });

    test('the code in the banner pairs a phone', () async {
      final cli = ServeCli.create();
      await cli.serve();
      expect(isWellFormedToken(await cli.pair()), isTrue);
      await cli.finish();
    });

    test('after a phone pairs the banner is printed again, with a new code',
        () async {
      final cli = ServeCli.create();
      await cli.serve();
      final first = cli.code;
      await cli.pair();
      await waitFor(() => cli.banners >= 2, reason: 'the second banner');
      final second = cli.newest[2]!;
      expect(second, isNot(first));
      expect(cli.outText, contains(formatPairingCode(second)));
      expect(cli.qrCalls, hasLength(2));
      expect(cli.qrCalls.last, 'http://127.0.0.1:${cli.port}/c/$second');
      expect(cli.outText, contains('QR-ART<${cli.qrCalls.last}|ansi>'));
      expect(cli.ansiCalls, <bool>[true, true]);
      // The new code pairs the next phone.
      await cli.pair(model: 'second phone');
      await cli.finish();
    });

    test('the landing page is served', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final page = await sendHttp('GET', Uri.parse(cli.landing));
      expect(page.status, 200);
      expect(page.text, contains('intent://connect?host=127.0.0.1'));
      await cli.finish();
    });
  });

  group('serve.json', () {
    test('exists while it runs and is gone after the exit', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final state = await readServeState(cli.statePath);
      expect(state, isNotNull);
      expect(state!.port, isNot(cli.port));
      await cli.finish();
      expect(File(cli.statePath).existsSync(), isFalse);
    });

    test('is owner-only on POSIX', () async {
      final cli = ServeCli.create();
      await cli.serve();
      expect(File(cli.statePath).statSync().mode & 511, 384);
      await cli.finish();
    }, skip: chmodSkip);

    test('its control port answers with its secret', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final state = (await readServeState(cli.statePath))!;
      final response = await sendHttp(
        'GET',
        Uri.parse('http://127.0.0.1:${state.port}/control/devices'),
        headers: <String, String>{'x-perch-secret': state.secret},
      );
      expect(response.status, 200);
      await cli.finish();
    });
  });

  group('the end', () {
    test('terminate: exit 130, the ports are free', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final port = cli.port;
      final state = (await readServeState(cli.statePath))!;
      expect(await cli.finish(), 130);
      for (final p in <int>[port, state.port]) {
        final socket = await ServerSocket.bind('127.0.0.1', p);
        await socket.close();
      }
    });

    test('a phone that polls is not left hanging', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair();
      final waiting = sendHttp(
        'GET',
        cli.main('/v1/session?since=0'),
        headers: <String, String>{'authorization': 'Bearer $token'},
      ).then<void>((_) {}, onError: (Object _) {});
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(await cli.finish(), 130);
      await waiting.timeout(const Duration(seconds: 5));
    });
  });

  group('status lines', () {
    test('a phone that pairs', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await cli.pair(model: 'SM-S936U');
      await waitFor(() => cli.outText.contains('Phone paired: SM-S936U'),
          reason: 'the pairing line');
      await cli.finish();
    });

    test('each pairing is reported once', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await cli.pair(model: 'SM-S936U');
      await waitFor(() => cli.outText.contains('Phone paired: SM-S936U'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect('Phone paired: SM-S936U'.allMatches(cli.outText), hasLength(1));
      await cli.finish();
    });

    test('syncing, running and error, with the message', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair(model: 'SM-S936U');

      await cli.status(
        token,
        phoneStatus(
            state: DeviceState.syncing,
            vm: null,
            message: 'Downloading 12 of 40 files'),
      );
      await waitFor(() => cli.outText.contains('Downloading 12 of 40 files'));
      final syncing = cli.outText
          .split('\n')
          .firstWhere((l) => l.contains('Downloading 12 of 40 files'));
      expect(syncing, contains('SM-S936U'));
      expect(syncing, contains('syncing'));

      await cli.status(token, phoneStatus());
      await waitFor(() => cli.outText.contains('SM-S936U: running'));

      await cli.status(
        token,
        phoneStatus(
            state: DeviceState.error,
            vm: null,
            message: 'Download failed: connection reset'),
      );
      await waitFor(
          () => cli.outText.contains('Download failed: connection reset'));
      final error = cli.outText
          .split('\n')
          .firstWhere((l) => l.contains('Download failed'));
      expect(error, contains('error'));
      await cli.finish();
    });

    test('an unchanged status is not repeated', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair(model: 'SM-S936U');
      for (var i = 0; i < 3; i++) {
        await cli.status(token, phoneStatus());
      }
      await waitFor(() => cli.outText.contains('SM-S936U: running'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect('SM-S936U: running'.allMatches(cli.outText), hasLength(1));
      await cli.finish();
    });

    test('two phones are told apart', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final a = await cli.pair(model: 'phone-a');
      await waitFor(() => cli.banners >= 2);
      final b = await cli.pair(model: 'phone-b');
      await cli.status(a, phoneStatus(state: DeviceState.syncing, vm: null));
      await cli.status(b, phoneStatus());
      await waitFor(() =>
          cli.outText.contains('phone-a: syncing') &&
          cli.outText.contains('phone-b: running'));
      await cli.finish();
    });

    test('never a token or the control secret', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair();
      await cli.status(token, phoneStatus());
      await waitFor(() => cli.outText.contains('running'));
      final secret = (await readServeState(cli.statePath))!.secret;
      await cli.finish();
      final all = '${cli.outText}${cli.errText}';
      expect(all, isNot(contains(token)));
      expect(all, isNot(contains(secret)));
    });
  });

  group('a pairing whose answer was lost', () {
    const attempt = 'cli-lost-answer-0001';

    test('the phone is announced once, however often it asks', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final code = cli.code;
      final token =
          await cli.pair(model: 'SM-S936U', code: code, attemptId: attempt);
      await waitFor(() => cli.outText.contains('Phone paired: SM-S936U'));
      final again =
          await cli.pair(model: 'SM-S936U', code: code, attemptId: attempt);
      expect(again, token);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect('Phone paired: SM-S936U'.allMatches(cli.outText), hasLength(1));
      await cli.finish();
    });

    test('no second banner, and the code stays the new one', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final code = cli.code;
      await cli.pair(code: code, attemptId: attempt);
      await waitFor(() => cli.banners >= 2);
      final next = cli.newest[2]!;
      await cli.pair(code: code, attemptId: attempt);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(cli.banners, 2);
      expect(cli.newest[2], next);
      expect(cli.qrCalls, hasLength(2));
      await cli.finish();
    });

    test('the replayed token is never printed', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final code = cli.code;
      final token = await cli.pair(code: code, attemptId: attempt);
      await cli.pair(code: code, attemptId: attempt);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect('${cli.outText}${cli.errText}', isNot(contains(token)));
      expect('${cli.outText}${cli.errText}', isNot(contains(attempt)));
      await cli.finish();
    });
  });

  group('options and errors', () {
    Future<int> go(ServeCli cli, List<String> args,
            {Future<List<LanInterface>> Function()? interfaces}) =>
        cli.start(args, networkInterfaces: interfaces ?? noInterfaces);

    test('a bad --port is a usage error', () async {
      for (final port in <String>['abc', '-1', '65536', '', '1.5']) {
        final cli = ServeCli.create();
        expect(
            await go(
                cli, <String>['serve', '--host', '127.0.0.1', '--port', port]),
            64,
            reason: port);
        expect(cli.errText, contains('--port'));
      }
    });

    test('an unknown option or argument is a usage error', () async {
      for (final args in <List<String>>[
        <String>['serve', '--bogus'],
        <String>['serve', 'extra'],
        <String>['serve', '--host'],
        <String>['serve', '--port'],
      ]) {
        final cli = ServeCli.create();
        expect(await go(cli, <String>[...args]), 64, reason: '$args');
      }
    });

    test('--host 0.0.0.0, ::, empty: a usage error naming --host', () async {
      for (final host in <String>['0.0.0.0', '::', '', ' ']) {
        final cli = ServeCli.create();
        expect(
            await go(cli, <String>['serve', '--host', host, '--port', '0']), 64,
            reason: '"$host"');
        expect(cli.errText, contains('--host'));
      }
    });

    test('no LAN address and no --host: exit 1, pass --host', () async {
      final cli = ServeCli.create();
      expect(await go(cli, <String>['serve', '--port', '0']), 1);
      expect(cli.errText, contains('--host'));
      expect(cli.outText, isNot(contains('/c/')));
    });

    test('only virtual interfaces: the same', () async {
      final cli = ServeCli.create();
      expect(
        await go(
          cli,
          <String>['serve', '--port', '0'],
          interfaces: () async => <LanInterface>[
            LanInterface(name: 'docker0', addresses: <String>['172.17.0.1']),
          ],
        ),
        1,
      );
      expect(cli.errText, contains('--host'));
    });

    test('--host is used without looking at the interfaces', () async {
      final cli = ServeCli.create();
      var asked = false;
      unawaited(cli.start(
        <String>['serve', '--host', '127.0.0.1', '--port', '0'],
        networkInterfaces: () async {
          asked = true;
          return const <LanInterface>[];
        },
      ).then<void>((_) {}, onError: (Object _) {}));
      await waitFor(() => cli._landing != null);
      expect(asked, isFalse);
      await cli.finish();
    });

    test('a port in use: exit 1, in use, try --port', () async {
      final taken = await ServerSocket.bind('127.0.0.1', 0);
      addTearDown(taken.close);
      final cli = ServeCli.create();
      expect(
        await go(cli, <String>[
          'serve',
          '--host',
          '127.0.0.1',
          '--port',
          '${taken.port}'
        ]),
        1,
      );
      expect(cli.errText, contains('${taken.port}'));
      expect(cli.errText, contains('in use'));
      expect(cli.errText, contains('--port'));
      expect(cli.outText, isNot(contains('/c/')));
      expect(File(cli.statePath).existsSync(), isFalse);
    });

    test('serve is in the top-level usage', () async {
      final cli = ServeCli.create();
      await go(cli, <String>['--help']);
      expect(cli.outText, contains('serve'));
    });
  });
}
