import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'project_wifi_loader_test.dart' show javaProject;
import 'support/project_rig.dart';
import 'support/wifi_rig.dart';

/// `perch wifi [--shell auto|generic|project] [--flavor f] <subcommand>`.
///
/// - `install`: the shell is chosen like the adb flow (`chooseShell`). The
///   project shell publishes `shellKey` = the native fingerprint (`fp8`),
///   `shellKind` `project`, `flavor` and `appId` (the debug build's
///   applicationId); a phone must report `<ver>-perch-<engine>-p<fp8>`, else
///   nothing is published and the message gives that build and
///   `perch setup --shell project [--flavor f]`, `flutter run -d perch`;
/// - when the project shell is refused because no phone, or no matching one, is
///   paired, serve is still told the app (`POST /control/app`), so its landing
///   page offers it and the first pairing can happen; the message mentions the
///   QR code; nothing is published;
/// - a Java-only app that needs the project shell cannot use Wi-Fi: a message
///   naming Kotlin and `flutter run -d perch`, nothing published;
/// - `run` only judges phones whose build matches the published kind, key and
///   engine;
/// - once a running phone is quiet for `wifiFreshness`, `run` prints one line
///   with `bring the app to the front` per lapse, recovers silently, and gives
///   once per run, to run `flutter run -d perch-wifi` again with the same
///   `--dart-define` flags (never `flutter attach`).
String fp(Directory project, WifiRig rig, {String? flavor}) =>
    computeNativeFingerprint(
      projectDir: project.path,
      nativePlugins: const <PinnedPlugin>[],
      engineRev12: rig.engine,
      recipeVersion: kShellRecipeVersion,
      flavor: flavor,
      loaderHash: shellTemplateHash(testWifiLoader),
    ).fp8;

String projectShell(WifiRig rig, String key) =>
    '${rig.sdk.version}-perch-${rig.engine}-p$key';

Future<int> install(
  WifiRig rig,
  Directory project, [
  List<String> options = const <String>[],
]) =>
    rig.go(
      <String>['wifi', ...options, 'install', rig.bundle],
      projectDirOverride: project.path,
    );

void main() {
  group('install with the project shell', () {
    test('publishes the fingerprint, kind and app id', () async {
      final rig = await WifiRig.start();
      final project = makeProject(const ProjectSpec(helper: true));
      final key = fp(project, rig);
      final token = await rig.pair(shellVersionName: projectShell(rig, key));
      expect(await install(rig, project, <String>['--shell', 'project']), 0,
          reason: rig.errText);
      final m = await rig.serve.manifest(token);
      expect(m.shellKey, key);
      expect(m.shellKind, 'project');
      expect(m.flavor, isNull);
      expect(m.appId, 'com.example.app');
    });

    test('with a flavor: its fingerprint, name and app id', () async {
      final rig = await WifiRig.start();
      final project =
          makeProject(const ProjectSpec(helper: true, flavors: true));
      final key = fp(project, rig, flavor: 'dev');
      final token = await rig.pair(shellVersionName: projectShell(rig, key));
      expect(
        await install(
            rig, project, <String>['--shell', 'project', '--flavor', 'dev']),
        0,
        reason: rig.errText,
      );
      final m = await rig.serve.manifest(token);
      expect(m.flavor, 'dev');
      expect(m.appId, 'com.example.app.dev');
    });

    test('auto picks it when the project needs it', () async {
      final rig = await WifiRig.start();
      final project = makeProject(const ProjectSpec(helper: true));
      final token =
          await rig.pair(shellVersionName: projectShell(rig, fp(project, rig)));
      expect(await install(rig, project), 0, reason: rig.errText);
      expect((await rig.serve.manifest(token)).shellKind, 'project');
    });

    test('generic stays generic', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      final m = await rig.serve.manifest(token);
      expect(m.shellKind, 'generic');
      expect(m.appId, isNull);
      expect(m.flavor, isNull);
    });

    test('another build on the phone: the rebuild command, nothing published',
        () async {
      final rig = await WifiRig.start();
      final project =
          makeProject(const ProjectSpec(helper: true, flavors: true));
      final key = fp(project, rig, flavor: 'dev');
      // A stale project build, and the generic shell with the same key.
      await rig.pair(shellVersionName: projectShell(rig, '00000000'));
      await rig.pair(
          model: 'Pixel 9',
          shellVersionName: '3.50.0-perch-${rig.engine}-t$key');
      expect(
        await install(
            rig, project, <String>['--shell', 'project', '--flavor', 'dev']),
        1,
      );
      expect(rig.errText, contains('-p$key'));
      expect(rig.errText, contains('perch setup --shell project --flavor dev'));
      expect(rig.errText, contains('flutter run -d perch'));
      expect(rig.serve.server.rev, 0);
    });

    for (final options in <List<String>>[
      <String>[],
      <String>['--shell', 'project'],
    ]) {
      test('a Java-only app is adb only ($options)', () async {
        final rig = await WifiRig.start();
        final project = javaProject();
        await rig.pair(shellVersionName: projectShell(rig, fp(project, rig)));
        expect(await install(rig, project, options), 1);
        expect(rig.errText, contains('Kotlin'));
        expect(rig.errText, contains('flutter run -d perch'));
        expect(rig.serve.server.rev, 0);
      });
    }

    test('bad options are usage errors', () async {
      final rig = await WifiRig.start();
      for (final options in <List<String>>[
        <String>['--shell', 'other'],
        <String>['--shell', 'generic', '--flavor', 'dev'],
      ]) {
        expect(
          await rig.go(<String>['wifi', ...options, 'install', rig.bundle]),
          64,
          reason: '$options',
        );
      }
    });

    test('the other subcommands accept the options of the device', () async {
      final rig = await WifiRig.start();
      expect(
        await rig.go(<String>[
          'wifi',
          '--shell',
          'project',
          '--flavor',
          'dev',
          'uninstall',
        ]),
        0,
      );
    });
  });

  group('a refused install still offers the app for pairing', () {
    Future<String> landing(WifiRig rig) async => (await rig.serve.send(
          'GET',
          rig.serve.main('/c/${rig.serve.server.currentPairingCode}'),
        ))
            .text;

    final project = <String>['--shell', 'project'];

    for (final (name, paired) in <(String, String?)>[
      ('no phone paired', null),
      ('only the generic shell paired', 'generic'),
      ('an old project build paired', 'stale'),
    ]) {
      test(name, () async {
        final rig = await WifiRig.start();
        if (paired == 'generic') await rig.pair();
        if (paired == 'stale') {
          await rig.pair(shellVersionName: projectShell(rig, '00000000'));
        }
        expect(
          await install(
              rig, makeProject(const ProjectSpec(helper: true)), project),
          1,
        );
        expect(rig.errText, contains('QR'));
        expect(rig.serve.server.rev, 0);
        final page = await landing(rig);
        expect(page, contains('package=com.example.app;'));
        expect(page, contains('Open app'));
        expect(page, contains('package=dev.perch.shell;'));
      });
    }

    test("with a flavor, the flavor's app id; auto too", () async {
      final rig = await WifiRig.start();
      final dir = makeProject(const ProjectSpec(helper: true, flavors: true));
      expect(await install(rig, dir, <String>['--flavor', 'dev']), 1);
      expect(await landing(rig), contains('package=com.example.app.dev;'));
    });

    test('after pairing the app, the same install publishes and keeps it',
        () async {
      final rig = await WifiRig.start();
      final dir = makeProject(const ProjectSpec(helper: true));
      expect(await install(rig, dir, project), 1);
      await rig.pair(shellVersionName: projectShell(rig, fp(dir, rig)));
      expect(await install(rig, dir, project), 0, reason: rig.errText);
      expect(rig.serve.server.rev, 1);
      expect(await landing(rig), contains('package=com.example.app;'));
    });

    test('a Java-only app is not offered: it cannot pair', () async {
      final rig = await WifiRig.start();
      expect(await install(rig, javaProject(), project), 1);
      expect(await landing(rig), isNot(contains('package=com.example.app;')));
    });

    test('the generic shell registers no app', () async {
      final rig = await WifiRig.start();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
      expect('intent://'.allMatches(await landing(rig)), hasLength(1));
    });
  });

  group('after the app was reinstalled', () {
    test('its first request is enough: no new pairing', () async {
      final rig = await WifiRig.start();
      final dir = makeProject(const ProjectSpec(helper: true));
      final token =
          await rig.pair(shellVersionName: projectShell(rig, '00000000'));
      expect(await install(rig, dir), 1);
      expect(rig.errText.toLowerCase(), contains('once after reinstalling'));
      await rig.serve.send(
        'GET',
        rig.serve.main('/v1/session', <String, String>{'since': '0'}),
        headers: <String, String>{
          ...rig.serve.bearer(token),
          'x-perch-shell': projectShell(rig, fp(dir, rig)),
          'x-perch-app': 'com.example.app',
        },
      );
      expect(await install(rig, dir), 0, reason: rig.errText);
      expect(rig.serve.server.rev, 1);
    });

    test('the refusal names each phone with its app and kind', () async {
      final rig = await WifiRig.start();
      final token = await rig.serve.pair(
        shellVersionName: projectShell(rig, '00000000'),
        installId: 'install-0123456789abcdef',
      );
      await rig.serve.send(
        'GET',
        rig.serve.main('/v1/session', <String, String>{'since': '0'}),
        headers: <String, String>{
          ...rig.serve.bearer(token),
          'x-perch-app': 'com.example.app',
        },
      );
      await install(rig, makeProject(const ProjectSpec(helper: true)));
      expect(rig.errText,
          contains('SM-S936U (com.example.app, project shell, seen '));
      expect(rig.errText, isNot(contains('install-0123456789abcdef')));
    });

    test('the generic refusal says so too, with labels', () async {
      final rig = await WifiRig.start();
      await rig.pair(shellVersionName: '3.50.0-perch-${rig.engine}-t00000000');
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
      expect(rig.errText.toLowerCase(), contains('once after reinstalling'));
      expect(rig.errText, contains('SM-S936U (generic shell, seen '));
    });
  });

  group('run: the quiet-phone watch is per device (A8)', () {
    // No background polls here: a status post sets a phone's last-seen to the
    // clock at that moment, so staging the posts between clock jumps decides
    // exactly which phone is quiet when. Nothing waits for a timer.
    int fronts(WifiRig rig) =>
        'bring the app to the front'.allMatches(rig.outText).length;
    Future<void> pause([int ms = 700]) =>
        Future<void>.delayed(Duration(milliseconds: ms));
    const twenty = Duration(seconds: 20);
    const fifteen = Duration(seconds: 15);

    test('an in-touch phone never triggers it, whatever sits beside it',
        () async {
      final rig = await WifiRig.start();
      final a = await rig.pair(model: 'SM-S936U');
      final b = await rig.pair(
          model: 'SM-S936U', shellVersionName: projectShell(rig, '0f0f0f0f'));
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      await rig.serve.postStatus(a, phoneStatus());
      await rig.serve.postStatus(b, phoneStatus(vm: 'http://10.0.0.9:1/b=/'));
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'],
          terminate: done.future, wifiFreshness: const Duration(seconds: 30));
      await waitFor(() => rig.outText.contains('listening on'));
      expect(rig.outText, isNot(contains('10.0.0.9')));
      rig.serve.clock.advance(twenty);
      await rig.serve.postStatus(a, phoneStatus()); // a is in touch
      rig.serve.clock.advance(fifteen);
      // a: 15 s ago. b: 35 s ago, quiet, but not a phone of this session.
      await pause();
      expect(fronts(rig), 0, reason: rig.outText);
      done.complete();
      expect(await result, 0);
    });

    test('one line per lapse per device, not a flip between two', () async {
      final rig = await WifiRig.start();
      final a = await rig.pair(model: 'SM-S936U');
      final b = await rig.pair(model: 'SM-S936U');
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      await rig.serve.postStatus(a, phoneStatus());
      await rig.serve.postStatus(b, phoneStatus());
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'],
          terminate: done.future, wifiFreshness: const Duration(seconds: 30));
      await waitFor(() => rig.outText.contains('listening on'));
      rig.serve.clock.advance(twenty);
      await rig.serve.postStatus(b, phoneStatus());
      rig.serve.clock.advance(fifteen); // a: 35 s, b: 15 s
      await waitFor(() => fronts(rig) == 1);
      await pause(1000);
      expect(fronts(rig), 1, reason: 'a is quiet once, and b is in touch');
      rig.serve.clock.advance(twenty); // now b: 35 s
      await waitFor(() => fronts(rig) == 2);
      await pause(500);
      expect(fronts(rig), 2, reason: 'b lapsed once; a is not repeated');
      done.complete();
      expect(await result, 0);
    });

    test("another app's phone is not watched: kind, key, engine and app",
        () async {
      final rig = await WifiRig.start();
      const key = 'a1b2c3d4';
      final mine = await rig.pair(
          model: 'SM-S936U', shellVersionName: projectShell(rig, key));
      final other = await rig.pair(
          model: 'SM-S936U', shellVersionName: projectShell(rig, key));
      await rig.serve.publish(rig.serve.publishBody()
        ..['shellKind'] = 'project'
        ..['appId'] = 'com.example.app');
      for (final (t, app) in <(String, String)>[
        (mine, 'com.example.app'),
        (other, 'com.other.app'),
      ]) {
        await rig.serve.send(
          'GET',
          rig.serve.main('/v1/session', <String, String>{'since': '0'}),
          headers: <String, String>{
            ...rig.serve.bearer(t),
            'x-perch-app': app,
          },
        );
      }
      await rig.serve.postStatus(mine, phoneStatus());
      await rig.serve
          .postStatus(other, phoneStatus(vm: 'http://10.0.0.9:1/o=/'));
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'],
          terminate: done.future, wifiFreshness: const Duration(seconds: 30));
      await waitFor(() => rig.outText.contains('listening on'));
      expect(rig.outText, isNot(contains('10.0.0.9')));
      rig.serve.clock.advance(twenty);
      await rig.serve.postStatus(mine, phoneStatus());
      rig.serve.clock.advance(fifteen); // other: 35 s, mine: 15 s
      await pause();
      expect(fronts(rig), 0, reason: 'the other app is quiet, not watched');
      done.complete();
      expect(await result, 0);
    });
  });

  group('run judges only the phones the session is for', () {
    const key = 'a1b2c3d4';

    Future<(WifiRig, String, String)> setUpTwo() async {
      final rig = await WifiRig.start();
      final mine = await rig.pair(
          model: 'Mine', shellVersionName: projectShell(rig, key));
      final other = await rig.pair(
          model: 'Other', shellVersionName: '3.50.0-perch-${rig.engine}-t$key');
      await rig.serve
          .publish(rig.serve.publishBody()..['shellKind'] = 'project');
      return (rig, mine, other);
    }

    test("another app's error or running status is ignored", () async {
      final (rig, mine, other) = await setUpTwo();
      await rig.serve.postStatus(other,
          phoneStatus(state: DeviceState.error, vm: null, message: 'nope'));
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      await rig.serve
          .postStatus(other, phoneStatus(vm: 'http://10.0.0.9:1/other=/'));
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(rig.outText, isNot(contains('listening on')));
      expect(rig.errText, isEmpty);
      await rig.serve.postStatus(mine, phoneStatus());
      await waitFor(() => rig.outText.contains('listening on'));
      expect(rig.outText, isNot(contains('other=')));
      done.complete();
      expect(await result, 0);
    });

    test("the matching app's error still fails the run", () async {
      final (rig, mine, _) = await setUpTwo();
      await rig.serve.postStatus(mine,
          phoneStatus(state: DeviceState.error, vm: null, message: 'broken'));
      expect(await rig.go(<String>['wifi', 'run']), 1);
      expect(rig.errText, contains('Mine'));
      expect(rig.errText, contains('broken'));
    });
  });

  group('run when the app goes to the background', () {
    int times(String text, String what) =>
        what.allMatches(text.toLowerCase()).length;

    test('one line per lapse, the attach hint once, silent recovery', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'],
          terminate: done.future, wifiFreshness: const Duration(seconds: 30));
      await rig.serve.postStatus(token, phoneStatus());
      await waitFor(() => rig.outText.contains('listening on'));
      Future<void> pause() =>
          Future<void>.delayed(const Duration(milliseconds: 400));
      await pause();
      expect(times(rig.outText, 'bring the app to the front'), 0);

      rig.serve.clock.advance(const Duration(seconds: 31));
      await waitFor(
          () => times(rig.outText, 'bring the app to the front') == 1);
      await pause();
      expect(times(rig.outText, 'bring the app to the front'), 1);
      // No `flutter attach`: it would drop the --dart-define values.
      expect(times(rig.outText, 'flutter attach'), 0);
      expect(times(rig.outText, '--dart-define'), 1);
      expect(times(rig.outText, 'flutter run -d perch-wifi'), 1);

      await rig.serve.postStatus(token, phoneStatus());
      await pause();
      final recovered = rig.outText;
      await pause();
      expect(rig.outText, recovered);

      rig.serve.clock.advance(const Duration(seconds: 31));
      await waitFor(
          () => times(rig.outText, 'bring the app to the front') == 2);
      await pause();
      expect(times(rig.outText, '--dart-define'), 1);
      expect(times(rig.outText, 'flutter attach'), 0);
      done.complete();
      expect(await result, 0);
    });
  });
}
