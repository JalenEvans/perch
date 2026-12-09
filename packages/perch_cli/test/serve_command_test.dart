import 'dart:async';
import 'dart:convert';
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

/// UPDATES (device acceptance):
/// - the code rotation: when the code EXPIRES (a code is `pairingTtl`, 10
///   minutes, old by the injected `clock`) and no phone paired, `perch serve`
///   prints exactly ONE line, `New pairing code: ABC-234 (http://<host>:<port>/
///   c/ABC234)`, not the banner and no QR code. The full banner (landing URL on
///   its own line, code, QR code) is printed at the start and after each
///   successful pairing (the code is used up);
/// - `--forget-devices`: deletes the file of remembered phones
///   (`<HOME>/.perch/serve-devices.json`, `serveDevicesPath(...)`) before
///   starting and prints that phones must pair again; without it a restarted
///   `perch serve` remembers its phones (their tokens still work) and says
///   `Remembered phones: <model>[, <model>...]` once at the start, and does not
///   announce them as `Phone paired`.
///
/// - the lockout: when pairing gets locked (5 wrong codes), `perch serve` prints
///   ONE line, `Pairing is locked after 5 wrong codes; a new code is shown
///   below (pairing reopens in 30 s)`, then issues a fresh code
///   (`PerchServer.issuePairingCode`) and prints the full banner for it
///   (landing URL, code, QR code), within a polling interval. The new code is
///   shown at once, but the server answers 429 `locked` until the escalating
///   cooldown (serve_cooldown_test.dart: 30 s x 2^(k-1), at most 10 min) is
///   over; the line says how long that is (`formatCooldown(Duration)`,
///   exported by perch_cli: whole seconds rounded up, `N s` under a minute and
///   whenever it is not a whole number of minutes, else `N min`: `30 s`, `1
///   min`, `2 min`, `4 min`...; it is the time left by the server's clock when
///   the line is printed). The line is plain text on stdout, printed once per
///   lock (not while polling, and a refused try is not a lock), and not for
///   fewer wrong tries. A pairing sets the count of locks back to zero.
///
/// - the same phone pairing again (the same `installId`, serve_install_id_test.dart)
///   replaces its entry: `perch serve` still says `Phone paired: <model>` at
///   every pairing, new phone or not (and the full banner for the next code), and
///   a restarted `perch serve` names it ONCE on `Remembered phones:`.
///
/// `perch serve [--host <ip>] [--port <n>] [--forget-devices]`
/// (lib/src/serve_command.dart).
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
  ServeCli._(this.tmp, this._home);

  /// A `perch serve` run; [sameHomeAs] shares the home directory (and so the
  /// remembered phones) with an earlier run.
  static ServeCli create({ServeCli? sameHomeAs}) {
    final tmp = Directory.systemTemp.createTempSync('perch_serve_cli_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    return ServeCli._(tmp, sameHomeAs?.home);
  }

  final Directory tmp;
  final String? _home;
  final FakeClock clock = FakeClock();
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final Completer<void> stop = Completer<void>();
  final List<String> qrCalls = <String>[];
  final List<bool> ansiCalls = <bool>[];
  bool terminal = true;
  Map<String, String> extraEnv = const <String, String>{};
  Future<int>? _result;

  String get home => _home ?? '${tmp.path}/home';
  String get devicesPath => '$home/.perch/serve-devices.json';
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
      clock: clock.call,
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
    String? installId,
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
          installId: installId,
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

  group('a locked pairing: one clear line and a new code', () {
    const lockStart = 'Pairing is locked after 5 wrong codes; a new code is '
        'shown below';
    String lockLine(String reopens) =>
        '$lockStart (pairing reopens in $reopens)';

    Future<int> wrongTry(ServeCli cli, String code, int n) async {
      final response = await sendHttp(
        'POST',
        cli.main('/v1/pair'),
        json: PairRequest(
          code: code,
          attemptId: 'cli-wrong-${n.toString().padLeft(8, '0')}',
          device: const DeviceInfo(
            model: 'SM-S936U',
            androidSdk: 36,
            shellVersionName: '3.50.0-perch-371f77202a73-t65d7b7ea',
          ),
        ).toJson(),
      );
      return response.status;
    }

    String wrongCode(ServeCli cli) =>
        cli.newest[2] == 'AAAAAA' ? 'BBBBBB' : 'AAAAAA';

    var counter = 0;

    Future<void> lock(ServeCli cli) async {
      final bad = wrongCode(cli);
      for (var i = 0; i < 5; i++) {
        expect(await wrongTry(cli, bad, counter++), 403, reason: 'try $i');
      }
    }

    int lockLines(ServeCli cli) => lockStart.allMatches(cli.outText).length;

    List<String> lockTexts(ServeCli cli) => cli.outText
        .split('\n')
        .where((l) => l.contains(lockStart))
        .map((l) => l.trim())
        .toList();

    test('five wrong codes print the line once and a new code', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final first = cli.code;
      await lock(cli);
      await waitFor(() => cli.outText.contains(lockStart), reason: 'the line');
      await waitFor(() => cli.banners == 2, reason: 'the new banner');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(lockLines(cli), 1, reason: 'once, not on every poll');
      expect(cli.newest[2], isNot(first));
      expect(cli.outText.indexOf(lockStart),
          lessThan(cli.outText.lastIndexOf('/c/${cli.newest[2]}')),
          reason: 'the line comes before the new code');
      expect(cli.errText, isEmpty);
      await cli.finish();
    });

    test('the line says when pairing reopens: 30 s the first time', () async {
      final cli = ServeCli.create()..terminal = true;
      await cli.serve();
      await lock(cli);
      await waitFor(() => cli.outText.contains(lockStart));
      expect(lockTexts(cli), <String>[lockLine('30 s')]);
      await cli.finish();
    });

    test('the new code is shown at once but pairs only after the cooldown',
        () async {
      final cli = ServeCli.create();
      await cli.serve();
      final first = cli.code;
      await lock(cli);
      await waitFor(() => cli.banners == 2);
      final fresh = cli.newest[2]!;
      expect(fresh, isNot(first));
      // During the cooldown: 429 whatever the code, and no count.
      for (var i = 0; i < 8; i++) {
        expect(await wrongTry(cli, first, counter++), 429);
        expect(await wrongTry(cli, fresh, counter++), 429);
      }
      cli.clock.advance(const Duration(seconds: 31));
      expect(await wrongTry(cli, first, counter++), 403,
          reason: 'old: just wrong, and counted from zero');
      expect(await cli.pair(), isNotEmpty);
      expect(lockLines(cli), 1, reason: 'the refusals are not locks');
      await cli.finish();
    });

    test('the line grows: 30 s, 1 min, 2 min, 4 min', () async {
      final cli = ServeCli.create();
      await cli.serve();
      var banners = 1;
      for (final (waitSeconds, text) in <(int, String)>[
        (31, '30 s'),
        (61, '1 min'),
        (121, '2 min'),
        (241, '4 min'),
      ]) {
        await lock(cli);
        banners++;
        await waitFor(() => cli.banners == banners, reason: 'banner $banners');
        expect(lockTexts(cli).last, lockLine(text));
        cli.clock.advance(Duration(seconds: waitSeconds));
        // The command may rotate an expired code meanwhile; wait for quiet.
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      expect(lockLines(cli), 4);
      await cli.finish();
    });

    test('a pairing starts the cooldown over', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await lock(cli);
      await waitFor(() => cli.banners == 2);
      cli.clock.advance(const Duration(seconds: 31));
      await lock(cli);
      await waitFor(() => cli.banners == 3);
      expect(lockTexts(cli).last, lockLine('1 min'));
      cli.clock.advance(const Duration(seconds: 61));
      expect(await cli.pair(), isNotEmpty);
      await waitFor(() => cli.banners == 4);
      await lock(cli);
      await waitFor(() => cli.banners == 5);
      expect(lockTexts(cli).last, lockLine('30 s'));
      await cli.finish();
    });

    test('the line is plain: no escape codes, nothing else on it', () async {
      final cli = ServeCli.create()..terminal = true;
      await cli.serve();
      await lock(cli);
      await waitFor(() => cli.outText.contains(lockStart));
      final line = lockTexts(cli).single;
      expect(line, lockLine('30 s'));
      expect(line, isNot(contains('\x1b')));
      await cli.finish();
    });

    test('four wrong codes print nothing', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final bad = wrongCode(cli);
      for (var i = 0; i < 4; i++) {
        await wrongTry(cli, bad, counter++);
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(lockLines(cli), 0);
      expect(cli.banners, 1);
      await cli.finish();
    });
  });

  group('formatCooldown', () {
    test('seconds under a minute, whole minutes from one', () {
      expect(formatCooldown(const Duration(seconds: 30)), '30 s');
      expect(formatCooldown(const Duration(seconds: 1)), '1 s');
      expect(formatCooldown(const Duration(seconds: 59)), '59 s');
      expect(formatCooldown(const Duration(seconds: 60)), '1 min');
      expect(formatCooldown(const Duration(minutes: 4)), '4 min');
      expect(formatCooldown(const Duration(minutes: 10)), '10 min');
    });

    test('anything between is whole seconds, rounded up', () {
      expect(formatCooldown(const Duration(seconds: 90)), '90 s');
      expect(formatCooldown(const Duration(milliseconds: 29500)), '30 s');
      expect(formatCooldown(const Duration(milliseconds: 100)), '1 s');
      expect(formatCooldown(const Duration(seconds: 61)), '61 s');
    });
  });

  group('two phones of one model: the quiet line is per device', () {
    int fronts(ServeCli cli) => 'bring the app to the front'
        .allMatches(cli.outText.toLowerCase())
        .length;
    Future<void> pause() =>
        Future<void>.delayed(const Duration(milliseconds: 400));

    test('one line each, however often it looks', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final a = await cli.pair(installId: 'install-aaaaaaaaaaaaaaaa');
      await waitFor(() => cli.banners == 2);
      final b = await cli.pair(installId: 'install-bbbbbbbbbbbbbbbb');
      // Staged by status posts (each sets that phone's last-seen to the clock
      // then), so no tick of serve can see the wrong phone as quiet.
      await cli.status(a, phoneStatus());
      cli.clock.advance(const Duration(seconds: 20));
      await cli.status(b, phoneStatus());
      cli.clock.advance(const Duration(seconds: 15)); // a: 35 s, b: 15 s
      await waitFor(() => fronts(cli) == 1);
      await pause();
      await pause();
      expect(fronts(cli), 1, reason: cli.outText);
      cli.clock.advance(const Duration(seconds: 20)); // now b: 35 s
      await waitFor(() => fronts(cli) == 2);
      await pause();
      expect(fronts(cli), 2, reason: 'b lapsed once; a is not repeated');
      await cli.finish();
    });
  });

  group('a computer with a new address (A9)', () {
    const line = 'this computer is now 127.0.0.1: scan the new QR code on '
        'each phone.';

    Future<ServeCli> restarted(
      void Function(List<Map<String, Object?>> phones) edit, {
      int phones = 1,
    }) async {
      final first = ServeCli.create();
      await first.serve();
      for (var i = 0; i < phones; i++) {
        if (i > 0) await waitFor(() => first.banners == i + 1);
        await first.pair(installId: 'install-${'abcdef'[i] * 16}');
      }
      await first.finish();
      final file = File(first.devicesPath);
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      edit((json['devices']! as List).cast<Map<String, Object?>>());
      file.writeAsStringSync(jsonEncode(json));
      final second = ServeCli.create(sameHomeAs: first);
      // The warning is printed in the same step as the banner serve() waits
      // for: nothing left to wait for.
      await second.serve();
      return second;
    }

    test('one line names the old host and the new one', () async {
      final cli = await restarted(
          (phones) => phones.single['pairedHost'] = '192.168.1.20');
      expect(
        cli.outText,
        contains('Remembered phones paired with 192.168.1.20; $line'),
      );
      expect('Remembered phones paired with'.allMatches(cli.outText),
          hasLength(1));
      expect(cli.outText, isNot(contains('install-')));
      await cli.finish();
    });

    test('several old hosts: sorted, once each', () async {
      final cli = await restarted((phones) {
        phones[0]['pairedHost'] = '192.168.1.20';
        phones[1]['pairedHost'] = '10.0.0.5';
        phones[2]['pairedHost'] = '192.168.1.20';
      }, phones: 3);
      expect(
        cli.outText,
        contains('Remembered phones paired with 10.0.0.5, 192.168.1.20; '
            '$line'),
      );
      await cli.finish();
    });

    test('phones that paired with this address are not counted', () async {
      final cli = await restarted((phones) {
        phones[0]['pairedHost'] = '192.168.1.20';
      }, phones: 2);
      expect(
        cli.outText,
        contains('Remembered phones paired with 192.168.1.20; $line'),
      );
      await cli.finish();
    });

    test('the same address: nothing', () async {
      final cli = await restarted((phones) {});
      expect(cli.outText, isNot(contains('Remembered phones paired with')));
      await cli.finish();
    });

    test('an old file without the field: nothing', () async {
      final cli =
          await restarted((phones) => phones.single.remove('pairedHost'));
      expect(cli.outText, isNot(contains('Remembered phones paired with')));
      await cli.finish();
    });
  });

  group('the devices file comes from the injected environment', () {
    test('perch serve writes <HOME>/.perch/serve-devices.json only', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await cli.pair();
      await cli.finish();
      final files = Directory(cli.tmp.path)
          .listSync(recursive: true)
          .whereType<File>()
          .map((f) =>
              f.path.replaceAll(r'\', '/').substring(cli.tmp.path.length))
          .toList();
      expect(files, contains('/home/.perch/serve-devices.json'));
      expect(files.where((f) => f.contains('serve-devices')),
          <String>['/home/.perch/serve-devices.json']);
    });
  });

  group('stopping perch serve (Ctrl-C)', () {
    test('saves when the phone was last seen', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair();
      cli.clock.advance(const Duration(hours: 3));
      await cli.status(
          token, phoneStatus(state: DeviceState.launcher, vm: null));
      final last = cli.clock.now;
      await cli.finish();
      final json = jsonDecode(File(cli.devicesPath).readAsStringSync()) as Map;
      final phone = (json['devices'] as List).single as Map;
      expect(DateTime.parse(phone['lastSeen'] as String), last);
    });
  });

  group('the same phone pairing again', () {
    const id = 'install-0123456789abcdef';

    /// Pairs and waits for the next banner (the next code).
    Future<void> pairOnce(ServeCli cli,
        {String model = 'SM-S936U', String? installId}) async {
      final before = cli.banners;
      await cli.pair(model: model, installId: installId);
      await waitFor(() => cli.banners == before + 1, reason: 'the next banner');
    }

    test('says Phone paired every time, remembers it once', () async {
      final first = ServeCli.create();
      await first.serve();
      for (var i = 0; i < 3; i++) {
        await pairOnce(first, installId: id);
        await waitFor(
          () =>
              'Phone paired: SM-S936U'.allMatches(first.outText).length ==
              i + 1,
          reason: 'Phone paired line ${i + 1}',
        );
      }
      await first.finish();

      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      expect('Remembered phones: SM-S936U'.allMatches(second.outText),
          hasLength(1));
      final remembered = second.outText
          .split('\n')
          .singleWhere((l) => l.startsWith('Remembered phones:'));
      expect('SM-S936U'.allMatches(remembered), hasLength(1));
      await second.finish();
    });

    test('phones without an installId are remembered each time, as before',
        () async {
      final first = ServeCli.create();
      await first.serve();
      await pairOnce(first);
      await pairOnce(first);
      await first.finish();
      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      expect(
        second.outText,
        matches(RegExp(
            r'Remembered phones: SM-S936U \(generic shell, seen [^)]*\), SM-S936U \(generic shell, seen [^)]*\)')),
      );
      await second.finish();
    });

    test('two phones with their own ids are two phones', () async {
      final first = ServeCli.create();
      await first.serve();
      await pairOnce(first,
          model: 'Pixel 9', installId: 'install-pixel-0123456789');
      await pairOnce(first, model: 'SM-S936U', installId: id);
      await pairOnce(first,
          model: 'Pixel 9', installId: 'install-pixel-0123456789');
      await first.finish();
      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      expect(
        second.outText,
        matches(RegExp(r'Remembered phones: Pixel 9 \([^)]*\), SM-S936U \(')),
      );
      await second.finish();
    });
  });

  group('a running phone that goes quiet', () {
    int times(ServeCli cli, String what) =>
        what.allMatches(cli.outText.toLowerCase()).length;
    const front = 'bring the app to the front';
    Future<void> pause() =>
        Future<void>.delayed(const Duration(milliseconds: 300));

    test('one line per lapse naming it, the rerun hint once', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair();
      await cli.status(token, phoneStatus());
      await pause();
      expect(times(cli, front), 0);

      cli.clock.advance(const Duration(seconds: 31));
      await waitFor(() => times(cli, front) == 1);
      await pause();
      expect(times(cli, front), 1);
      expect(times(cli, 'flutter attach'), 0);
      expect(times(cli, '--dart-define'), 1);
      expect(times(cli, 'flutter run -d perch-wifi'), 1);
      expect(
        cli.outText
            .split('\n')
            .singleWhere((l) => l.toLowerCase().contains(front)),
        contains('SM-S936U'),
      );

      await cli.status(token, phoneStatus());
      await pause();
      final recovered = cli.outText;
      await pause();
      expect(cli.outText, recovered);

      cli.clock.advance(const Duration(seconds: 31));
      await waitFor(() => times(cli, front) == 2);
      await pause();
      expect(times(cli, '--dart-define'), 1);
      expect(times(cli, 'flutter attach'), 0);
      await cli.finish();
    });

    test('a phone that runs nothing is not reported', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final token = await cli.pair();
      await cli.status(
          token, phoneStatus(state: DeviceState.launcher, vm: null));
      cli.clock.advance(const Duration(seconds: 90));
      await pause();
      expect(times(cli, front), 0);
      await cli.finish();
    });
  });

  group('the code expires: one quiet line', () {
    String rotationLine(ServeCli cli) => cli.outText
        .split('\n')
        .lastWhere((l) => l.contains('New pairing code:'));

    int lineCount(ServeCli cli) => cli.outText.split('\n').length;

    Future<void> expire(ServeCli cli,
        [Duration by = const Duration(minutes: 10, seconds: 1)]) async {
      cli.clock.advance(by);
    }

    test('a new code is one line with the code and its landing URL', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final first = cli.code;
      final before = lineCount(cli);
      await expire(cli);
      await waitFor(() => cli.outText.contains('New pairing code:'),
          reason: 'the rotation line');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      final next = cli.newest[2]!;
      expect(next, isNot(first));
      expect(
        rotationLine(cli).trim(),
        'New pairing code: ${formatPairingCode(next)} '
        '(http://127.0.0.1:${cli.port}/c/$next)',
      );
      expect(lineCount(cli), before + 1, reason: 'exactly one new line');
      await cli.finish();
    });

    test('no banner and no QR code again', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await expire(cli);
      await waitFor(() => cli.outText.contains('New pairing code:'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(cli.banners, 1);
      expect(cli.qrCalls, hasLength(1));
      expect('To connect a phone'.allMatches(cli.outText), hasLength(1));
      await cli.finish();
    });

    test('the line is plain text on stdout, whatever the mode', () async {
      for (final terminal in <bool>[true, false]) {
        final cli = ServeCli.create()..terminal = terminal;
        await cli.serve();
        await expire(cli);
        await waitFor(() => cli.outText.contains('New pairing code:'));
        final line = rotationLine(cli);
        expect(line, isNot(contains('\x1b')));
        expect(line, isNot(contains('QR-ART')));
        expect(cli.errText, isEmpty);
        await cli.finish();
      }
    });

    test('the new code pairs, the old one does not', () async {
      final cli = ServeCli.create();
      await cli.serve();
      final old = cli.code;
      await expire(cli);
      await waitFor(() => cli.outText.contains('New pairing code:'));
      final response = await sendHttp(
        'POST',
        cli.main('/v1/pair'),
        json: PairRequest(
          code: old,
          attemptId: 'rotation-old-code-0001',
          device: const DeviceInfo(
            model: 'm',
            androidSdk: 36,
            shellVersionName: '3.50.0-perch-371f77202a73-t65d7b7ea',
          ),
        ).toJson(),
      );
      expect(response.status, 403);
      expect(isWellFormedToken(await cli.pair()), isTrue);
      await cli.finish();
    });

    test('just before the expiry nothing changes, at it the code rotates',
        () async {
      final cli = ServeCli.create();
      await cli.serve();
      cli.clock.advance(const Duration(minutes: 9, seconds: 59));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(cli.outText, isNot(contains('New pairing code:')));
      cli.clock.advance(const Duration(seconds: 2));
      await waitFor(() => cli.outText.contains('New pairing code:'));
      await cli.finish();
    });

    test('one line per rotation, never repeated while it waits', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await expire(cli);
      await waitFor(
          () => 'New pairing code:'.allMatches(cli.outText).length == 1);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect('New pairing code:'.allMatches(cli.outText), hasLength(1));
      await expire(cli);
      await waitFor(
          () => 'New pairing code:'.allMatches(cli.outText).length == 2);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect('New pairing code:'.allMatches(cli.outText), hasLength(2));
      expect(cli.banners, 1);
      await cli.finish();
    });

    test('a pairing still prints the full banner', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await expire(cli);
      await waitFor(() => cli.outText.contains('New pairing code:'));
      await cli.pair();
      await waitFor(() => cli.banners >= 2,
          reason: 'the banner after a pairing');
      expect(cli.qrCalls, hasLength(2));
      expect(
          cli.qrCalls.last, 'http://127.0.0.1:${cli.port}/c/${cli.newest[2]}');
      await cli.finish();
    });

    test('after a pairing the clock for the next code starts again', () async {
      final cli = ServeCli.create();
      await cli.serve();
      cli.clock.advance(const Duration(minutes: 8));
      await cli.pair();
      await waitFor(() => cli.banners >= 2);
      cli.clock.advance(const Duration(minutes: 8));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(cli.outText, isNot(contains('New pairing code:')),
          reason: 'the code is 8 minutes old, not 16');
      cli.clock.advance(const Duration(minutes: 3));
      await waitFor(() => cli.outText.contains('New pairing code:'));
      await cli.finish();
    });
  });

  group('remembered phones', () {
    test('a restarted perch serve accepts the old token', () async {
      final first = ServeCli.create();
      await first.serve();
      final token = await first.pair(model: 'SM-S936U');
      expect(await first.finish(), 130);

      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      final probe = await sendHttp(
        'POST',
        second.main('/v1/status'),
        json: phoneStatus().toJson(),
        headers: <String, String>{'authorization': 'Bearer $token'},
      );
      expect(probe.status, 204, reason: probe.text);
      await second.finish();
    });

    test('they are named once, and not announced as newly paired', () async {
      final first = ServeCli.create();
      await first.serve();
      await first.pair(model: 'SM-S936U');
      await waitFor(() => first.banners >= 2);
      await first.pair(model: 'Pixel 9');
      await first.finish();

      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(
        RegExp(r'Remembered phones: SM-S936U \(generic shell, seen [^)]*\), Pixel 9 \(generic shell')
            .allMatches(second.outText),
        hasLength(1),
      );
      expect(second.outText, isNot(contains('Phone paired')));
      await second.finish();
    });

    test('nothing remembered: no such line', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(cli.outText, isNot(contains('Remembered phones')));
      await cli.finish();
    });

    test('a new phone after a restart is announced as usual', () async {
      final first = ServeCli.create();
      await first.serve();
      await first.pair(model: 'SM-S936U');
      await first.finish();

      final second = ServeCli.create(sameHomeAs: first);
      await second.serve();
      await second.pair(model: 'Pixel 9');
      await waitFor(() => second.outText.contains('Phone paired: Pixel 9'));
      expect(second.outText, isNot(contains('Phone paired: SM-S936U')));
      await second.finish();
    });

    test('--forget-devices deletes the file and says phones pair again',
        () async {
      final first = ServeCli.create();
      await first.serve();
      final token = await first.pair();
      await first.finish();
      expect(File(first.devicesPath).existsSync(), isTrue);

      final second = ServeCli.create(sameHomeAs: first);
      await second.serve(<String>['--forget-devices']);
      expect(second.outText.toLowerCase(), contains('pair again'));
      expect(second.outText, isNot(contains('Remembered phones')));
      final probe = await sendHttp(
        'POST',
        second.main('/v1/status'),
        json: phoneStatus().toJson(),
        headers: <String, String>{'authorization': 'Bearer $token'},
      );
      expect(probe.status, 403, reason: 'the server does not know that token');
      await second.finish();
    });

    test('--forget-devices with nothing to forget just starts', () async {
      final cli = ServeCli.create();
      await cli.serve(<String>['--forget-devices']);
      expect(cli.landing, isNotEmpty);
      expect(cli.errText, isEmpty);
      await cli.finish();
    });

    test('--forget-devices forgets before the first pairing of the run',
        () async {
      final first = ServeCli.create();
      await first.serve();
      await first.pair();
      await first.finish();

      final second = ServeCli.create(sameHomeAs: first);
      await second.serve(<String>['--forget-devices']);
      await second.pair(model: 'Pixel 9');
      await second.finish();
      final devices = jsonDecode(File(second.devicesPath).readAsStringSync())
          as Map<String, Object?>;
      expect((devices['devices']! as List), hasLength(1));
    });

    test('the flag is in the usage and does not take a value', () async {
      final help = ServeCli.create();
      expect(await help.start(<String>['serve', '--forget-devices=yes']), 64);
      expect(help.errText, contains('forget-devices'));
    });

    test('isLongRunningCommand knows the flag', () {
      expect(
          isLongRunningCommand(<String>['serve', '--forget-devices']), isTrue);
    });

    test('a pairing writes the devices file', () async {
      final cli = ServeCli.create();
      await cli.serve();
      await cli.pair();
      expect(File(cli.devicesPath).existsSync(), isTrue);
      await cli.finish();
    });
  });

  group('serveDevicesPath', () {
    test('is <home>/.perch/serve-devices.json', () {
      expect(
        serveDevicesPath(
          environment: <String, String>{'HOME': '/home/me'},
          operatingSystem: 'linux',
        ),
        '/home/me/.perch/serve-devices.json',
      );
    });

    test('on Windows it is USERPROFILE, in any case', () {
      final path = serveDevicesPath(
        environment: <String, String>{
          'UserProfile': r'C:\Users\me',
          'HOME': '/x'
        },
        operatingSystem: 'windows',
      );
      expect(path, startsWith(r'C:\Users\me'));
      expect(path, endsWith('.perch/serve-devices.json'));
    });

    test('no home: a ServeException naming the variable', () {
      expect(
        () => serveDevicesPath(
          environment: const <String, String>{},
          operatingSystem: 'linux',
        ),
        throwsA(isA<ServeException>()
            .having((e) => e.message, 'message', contains('HOME'))),
      );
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
