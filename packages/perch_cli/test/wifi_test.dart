import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart' show manifestAdditions, shellBuildKey;
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/sha256.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';
import 'support/shell_rig.dart' show buildKey8, shellTemplate;
import 'support/wifi_rig.dart';

/// UPDATE (device acceptance): `install` compares the FULL generic-shell build
/// of the phone with what perch would build for the project: the phone's
/// `shellVersionName` must have the engine AND the key (`-t<key8>`) of
/// `shellBuildKey(template, pluginFingerprint:, manifestAdditions:)` for this
/// project (the adb flow's `planGenericShell(...).key`); the Flutter part of
/// the name is not compared. A mismatch (other engine, or the same engine with
/// another key) exits 1 and publishes nothing; the message names the shell on
/// the phone and the wanted one, and tells to run `perch prepare` and then
/// `flutter run -d perch` once over adb. At least one matching phone is
/// enough. `ping` counts a phone parked in a long poll as seen now.
///
/// `perch wifi ping|install|run|uninstall`: what the `perch-wifi` custom
/// device runs (see `setup_wifi_test.dart`). All of them talk to the control
/// API of a running `perch serve`, found through `serve.json`
/// (`serveStatePath`: `<HOME>/.perch/serve.json`, `HOME` from `environment`).
///
/// Messages (substrings the tests pin; the rest of the wording is free):
/// - nothing to talk to (no `serve.json`, a stale one, a server that refuses
///   the secret): stderr contains ``run `perch serve` ``;
/// - no phone yet: stderr contains `Perch on your phone`;
/// - usage errors are exit 64.
///
/// `ping`: exit 0 and a line naming the device model on stdout, iff the server
/// answers on the control port AND some paired device has a status (any
/// state) whose `lastSeen` is within `wifiFreshness` (30 s) of the injected
/// clock; otherwise exit 1.
///
/// `install <localPath>`: `<localPath>/kernel_blob.bin` must exist (stderr:
/// `No kernel_blob.bin found in "<localPath>".`, exit 1). The project is the
/// current project (`projectDir`): `projectName` is the `name:` of its
/// pubspec (the directory's name without one), `projectId` is `projectId(dir)`
/// (as the adb flow), `engineRev` is the engine revision of the Flutter SDK
/// found as the adb flow does (stderr `Could not find a Flutter SDK...`). It
/// needs a paired device whose `shellVersionName` is a perch shell
/// (`parseShellBuildId`) built for that engine: with no device, or none that
/// matches, exit 1 and NOTHING is published. Then it publishes through
/// `POST /control/publish` with `kernelPath` = the kernel and the assets =
/// everything in `<localPath>` except `kernel_blob.bin`, `vm_snapshot_data` and
/// `isolate_snapshot_data` (the shell has its own snapshots), and prints a line
/// with `rev <n>` and the project name.
/// The shell mismatch message names both engines, and says to install the
/// matching shell once over adb: `perch prepare` and then `flutter run -d
/// perch` (there is no `install-shell` command).
///
/// `run`: needs a published session (`GET /control/session`, pinned in
/// serve_control_test.dart, tells the revision; none: stderr `perch wifi
/// install`, exit 1). It waits for a device status with `rev >=` that revision,
/// state running and a `vmServiceUri` (the control status long-poll), then
/// prints the line `The Dart VM service is listening on <uri>` and stays
/// alive until `terminate` completes (exit 0). A device status `error` for
/// that revision while waiting: its message to stderr, exit 1. Nothing in
/// `wifiRunTimeout` (120 s): exit 1, stderr with `Perch on your phone`.
///
/// `uninstall`: exit 0 and does nothing (it does not even need the server).
void main() {
  group('usage', () {
    test('wifi without a subcommand, or an unknown one: 64', () async {
      final rig = await WifiRig.start();
      expect(await rig.go(<String>['wifi']), 64);
      expect(await rig.go(<String>['wifi', 'bogus']), 64);
      expect(rig.errText, contains('wifi'));
    });

    test('ping, run and uninstall take no arguments', () async {
      final rig = await WifiRig.start();
      for (final sub in <String>['ping', 'run', 'uninstall']) {
        expect(await rig.go(<String>['wifi', sub, 'extra']), 64, reason: sub);
      }
    });

    test('install takes exactly one path', () async {
      final rig = await WifiRig.start();
      expect(await rig.go(<String>['wifi', 'install']), 64);
      expect(await rig.go(<String>['wifi', 'install', 'a', 'b']), 64);
    });

    test('wifi is in the top-level usage', () async {
      final rig = await WifiRig.start();
      await rig.go(<String>['--help']);
      expect(rig.outText, contains('wifi'));
    });
  });

  group('uninstall', () {
    test('succeeds and prints nothing, with a server', () async {
      final rig = await WifiRig.start();
      expect(await rig.go(<String>['wifi', 'uninstall']), 0);
      expect(rig.errText, isEmpty);
    });

    test('succeeds with no server at all', () async {
      final rig = await WifiRig.start();
      await rig.serve.server.close();
      expect(await rig.go(<String>['wifi', 'uninstall']), 0);
      expect(rig.errText, isEmpty);
    });

    test('does not touch the published session', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      await rig.go(<String>['wifi', 'uninstall']);
      expect(rig.serve.server.rev, 1);
    });
  });

  group('ping', () {
    test('a device with a recent status: ready', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair(model: 'SM-S936U');
      await rig.serve.postStatus(
          token, phoneStatus(state: DeviceState.launcher, vm: null, rev: 0));
      expect(await rig.go(<String>['wifi', 'ping']), 0);
      expect(rig.outText, contains('SM-S936U'));
      expect(rig.errText, isEmpty);
    });

    test('any state counts: the phone is in touch', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.serve.postStatus(
          token, phoneStatus(state: DeviceState.error, vm: null, message: 'x'));
      expect(await rig.go(<String>['wifi', 'ping']), 0);
    });

    test('a status 29 seconds old still counts', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      rig.serve.clock.advance(const Duration(seconds: 29));
      expect(await rig.go(<String>['wifi', 'ping']), 0);
    });

    test('a status 31 seconds old does not', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      rig.serve.clock.advance(const Duration(seconds: 31));
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('Perch on your phone'));
    });

    test('the freshness is configurable', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      rig.serve.clock.advance(const Duration(seconds: 5));
      expect(
        await rig.go(<String>['wifi', 'ping'],
            wifiFreshness: const Duration(seconds: 2)),
        1,
      );
    });

    test('one fresh device among stale ones is enough', () async {
      final rig = await WifiRig.start();
      final old = await rig.pair(model: 'old phone');
      await rig.serve.postStatus(old, phoneStatus());
      rig.serve.clock.advance(const Duration(minutes: 5));
      final fresh = await rig.pair(model: 'new phone');
      await rig.serve.postStatus(fresh, phoneStatus());
      expect(await rig.go(<String>['wifi', 'ping']), 0);
      expect(rig.outText, contains('new phone'));
    });

    test('paired but no status yet: not ready, with a hint', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('Perch on your phone'));
    });

    test('nobody paired: not ready, with a hint', () async {
      final rig = await WifiRig.start();
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('Perch on your phone'));
    });

    test('no serve.json: not ready, run perch serve', () async {
      final rig = await WifiRig.start();
      await rig.serve.server.close();
      expect(File(rig.statePath).existsSync(), isFalse);
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('`perch serve`'));
    });

    test('a stale serve.json (the server is gone): run perch serve', () async {
      final rig = await WifiRig.start();
      final port = rig.serve.server.controlPort;
      final secret = rig.serve.server.controlSecret;
      await rig.serve.server.close();
      File(rig.statePath)
        ..createSync(recursive: true)
        ..writeAsStringSync('{"port": $port, "secret": "$secret"}');
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('`perch serve`'));
    });

    test('a serve.json with the wrong secret is not ready either', () async {
      final rig = await WifiRig.start();
      File(rig.statePath).writeAsStringSync(
        '{"port": ${rig.serve.server.controlPort}, "secret": "wrong"}',
      );
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, isNotEmpty);
    });

    test('a broken serve.json is the same as none', () async {
      final rig = await WifiRig.start();
      File(rig.statePath).writeAsStringSync('not json');
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('`perch serve`'));
    });

    test('never prints a token or the secret', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      await rig.go(<String>['wifi', 'ping']);
      final all = '${rig.outText}${rig.errText}';
      expect(all, isNot(contains(token)));
      expect(all, isNot(contains(rig.serve.server.controlSecret)));
    });
  });

  group('ping while the phone waits in a long poll', () {
    Future<void> hold(WifiRig rig, String token, {int since = 1}) async {
      unawaited(rig.serve
          .send(
              'GET',
              rig.serve
                  .main('/v1/session', <String, String>{'since': '$since'}),
              headers: rig.serve.bearer(token))
          .then<void>((_) {}, onError: (Object _) {}));
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }

    test('a poll held past the freshness still counts', () async {
      final rig =
          await WifiRig.start(longPollTimeout: const Duration(seconds: 6));
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      await rig.serve.publish();
      await hold(rig, token);
      rig.serve.clock.advance(const Duration(minutes: 10));
      expect(await rig.go(<String>['wifi', 'ping']), 0, reason: rig.errText);
      rig.serve.clock.advance(const Duration(hours: 2));
      expect(await rig.go(<String>['wifi', 'ping']), 0,
          reason: 'at any moment');
    });

    test('lastSeen of a held poll is now', () async {
      final rig =
          await WifiRig.start(longPollTimeout: const Duration(seconds: 6));
      final token = await rig.pair();
      await rig.serve.publish();
      await hold(rig, token);
      rig.serve.clock.advance(const Duration(minutes: 3));
      final devices = (await rig.serve.send(
              'GET', rig.serve.control('/control/devices'),
              headers: rig.serve.secret))
          .map['devices']! as List;
      expect(DateTime.parse((devices.single as Map)['lastSeen']! as String),
          rig.serve.clock.now);
    });

    test('after the poll ends and nothing new: stale beyond the freshness',
        () async {
      final rig =
          await WifiRig.start(longPollTimeout: const Duration(seconds: 6));
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      await rig.serve.publish();
      await hold(rig, token);
      rig.serve.clock.advance(const Duration(minutes: 10));
      // A publish ends the poll (the phone gets the manifest).
      await rig.serve.publish();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      rig.serve.clock.advance(const Duration(seconds: 29));
      expect(await rig.go(<String>['wifi', 'ping']), 0);
      rig.serve.clock.advance(const Duration(seconds: 3));
      expect(await rig.go(<String>['wifi', 'ping']), 1);
      expect(rig.errText, contains('Perch on your phone'));
    });

    test('a poll that timed out (204) ends it too', () async {
      final rig = await WifiRig.start(
          longPollTimeout: const Duration(milliseconds: 300));
      final token = await rig.pair();
      await rig.serve.postStatus(token, phoneStatus());
      await rig.serve.publish();
      await hold(rig, token);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      rig.serve.clock.advance(const Duration(minutes: 5));
      expect(await rig.go(<String>['wifi', 'ping']), 1);
    });

    test('only the phone that waits is fresh', () async {
      final rig =
          await WifiRig.start(longPollTimeout: const Duration(seconds: 6));
      final waiting = await rig.pair(model: 'waiting');
      final gone = await rig.pair(model: 'gone');
      await rig.serve.postStatus(gone, phoneStatus());
      await rig.serve.postStatus(waiting, phoneStatus());
      await rig.serve.publish();
      await hold(rig, waiting);
      rig.serve.clock.advance(const Duration(minutes: 10));
      expect(await rig.go(<String>['wifi', 'ping']), 0);
      expect(rig.outText, contains('waiting'));
    });
  });

  group('install', () {
    test('publishes the project and prints the revision', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      expect(rig.outText, contains('rev 1'));
      expect(rig.outText, contains('hello_app'));
      expect(rig.serve.server.rev, 1);

      final manifest = await rig.serve.manifest(token);
      expect(manifest.projectId, rig.projectIdOfProject);
      expect(manifest.projectName, 'hello_app');
      expect(manifest.engineRev, rig.engine);
      expect(manifest.kernel.sha256, sha256Of['abc']);
      expect(manifest.kernel.size, 3);
    });

    test('the manifest carries the shell key the project needs', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      expect((await rig.serve.manifest(token)).shellKey, buildKey8);
    });

    test('a project whose manifest adds a permission needs another key',
        () async {
      final rig = await WifiRig.start();
      File('${rig.projectDir}/android/app/src/main/AndroidManifest.xml')
        ..createSync(recursive: true)
        ..writeAsStringSync(
          '<manifest xmlns:android="http://schemas.android.com/apk/res/android">\n'
          '    <uses-permission android:name="android.permission.CAMERA"/>\n'
          '    <application android:label="x"/>\n</manifest>\n',
        );
      final key = shellBuildKey(
        shellTemplate,
        manifestAdditions: manifestAdditions(
            File('${rig.projectDir}/android/app/src/main/AndroidManifest.xml')
                .readAsStringSync()),
      );
      expect(key, isNot(buildKey8));
      final token = await rig.pair(
        shellVersionName: '3.50.0-perch-${rig.engine}-t$key',
      );
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      expect((await rig.serve.manifest(token)).shellKey, key);
    });

    test('the key published is the one the matching phone has', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      final manifest = await rig.serve.manifest(token);
      expect(rig.matchingShell.endsWith('-t${manifest.shellKey}'), isTrue);
    });

    test('the assets are the bundle without the kernel and the snapshots',
        () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      final manifest = await rig.serve.manifest(token);
      expect(
        manifest.assets.map((a) => a.path).toList(),
        <String>['AssetManifest.bin', 'fonts/a.ttf', 'images/logo.png'],
      );
      expect(manifest.assets.first.sha256, sha256Of['hello']);
    });

    test('the Linux-built native assets are not published', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      rig.writeBundle(assets: const <String, String>{
        'AssetManifest.bin': 'hello',
        'fonts/a.ttf': 'foo',
        'NativeAssetsManifest.json': '{"native-assets":{}}',
        'native_assets/linux/x64/libjni.so': 'elf',
        'native_assets/linux/x64/deep/other.so': 'elf2',
      });
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      final manifest = await rig.serve.manifest(token);
      expect(manifest.assets.map((a) => a.path).toList(),
          <String>['AssetManifest.bin', 'fonts/a.ttf']);
      for (final text in <String>['{"native-assets":{}}', 'elf', 'elf2']) {
        final response = await rig.serve.send(
          'GET',
          rig.serve.main('/v1/files/${sha256Hex(utf8.encode(text))}'),
          headers: rig.serve.bearer(token),
        );
        expect(response.status, 404, reason: text);
      }
    });

    test('only the top level: nested look-alikes are the project\'s own files',
        () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      rig.writeBundle(assets: const <String, String>{
        'assets/NativeAssetsManifest.json': 'mine',
        'assets/native_assets/x.txt': 'mine too',
        'native_assets.txt': 'not a dir',
        'NativeAssetsManifest.json.bak': 'bak',
      });
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      expect(
          (await rig.serve.manifest(token)).assets.map((a) => a.path).toList(),
          <String>[
            'NativeAssetsManifest.json.bak',
            'assets/NativeAssetsManifest.json',
            'assets/native_assets/x.txt',
            'native_assets.txt',
          ]);
    });

    test('a bundle of only native assets publishes no assets', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      rig.writeBundle(assets: const <String, String>{
        'NativeAssetsManifest.json': '{}',
        'native_assets/linux/x64/libjni.so': 'elf',
      });
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      expect((await rig.serve.manifest(token)).assets, isEmpty);
    });

    test('the files are served', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      final kernel = await rig.serve.send(
        'GET',
        rig.serve.main('/v1/files/${sha256Of['abc']}'),
        headers: rig.serve.bearer(token),
      );
      expect(kernel.text, 'abc');
    });

    test('a trailing separator on the path is fine', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', '${rig.bundle}/']), 0,
          reason: rig.errText);
    });

    test('installing again is the next revision', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      rig.out.clear();
      rig.writeBundle(kernel: 'hello world');
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      expect(rig.outText, contains('rev 2'));
      expect(rig.serve.server.rev, 2);
    });

    test('a bundle with no assets', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      rig.writeBundle(assets: const <String, String>{});
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      expect((await rig.serve.manifest(token)).assets, isEmpty);
    });

    test('the project name is the pubspec name', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      File('${rig.projectDir}/pubspec.yaml')
          .writeAsStringSync('# a comment\nname: other_name\n');
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      expect((await rig.serve.manifest(token)).projectName, 'other_name');
    });

    test('without a pubspec it is the directory name', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      File('${rig.projectDir}/pubspec.yaml').deleteSync();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      expect((await rig.serve.manifest(token)).projectName, 'hello_proj');
    });

    test('a different project is a different id', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      final first = (await rig.serve.manifest(token)).projectId;
      final other = Directory('${rig.tmp.path}/work/other_proj')
        ..createSync(recursive: true);
      await rig.go(
        <String>['wifi', 'install', rig.bundle],
        projectDirOverride: other.path,
      );
      expect((await rig.serve.manifest(token)).projectId, isNot(first));
    });

    test('no kernel_blob.bin: exit 1, nothing published', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      File('${rig.bundle}/kernel_blob.bin').deleteSync();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
      expect(rig.errText, contains('No kernel_blob.bin found in'));
      expect(rig.serve.server.rev, 0);
    });

    test('no such directory: the same message', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      expect(
          await rig.go(<String>['wifi', 'install', '${rig.tmp.path}/nowhere']),
          1);
      expect(rig.errText, contains('kernel_blob.bin'));
    });

    test('no server: run perch serve', () async {
      final rig = await WifiRig.start();
      await rig.serve.server.close();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
      expect(rig.errText, contains('`perch serve`'));
    });

    test('no phone paired: open Perch on your phone, nothing published',
        () async {
      final rig = await WifiRig.start();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
      expect(rig.errText, contains('Perch on your phone'));
      expect(rig.serve.server.rev, 0);
    });

    test('no Flutter SDK: exit 1, nothing published', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      expect(
        await rig.go(
          <String>['wifi', 'install', rig.bundle],
          env: rig.environment(withSdk: false),
        ),
        1,
      );
      expect(rig.errText, contains('Flutter SDK'));
      expect(rig.serve.server.rev, 0);
    });

    group('a shell built for another engine', () {
      const other = '3.38.0-perch-aaaaaaaaaaaa-t65d7b7ea';

      test('exit 1, nothing published, and how to fix it', () async {
        final rig = await WifiRig.start();
        await rig.pair(shellVersionName: other);
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
        expect(rig.serve.server.rev, 0);
        expect(rig.errText, contains('aaaaaaaaaaaa'));
        expect(rig.errText, contains(rig.engine));
        expect(rig.errText, contains('perch prepare'));
        expect(rig.errText, contains('flutter run -d perch'));
        expect(rig.errText, contains('adb'));
        expect(rig.errText, isNot(contains('install-shell')));
      });

      test('a version name that is not a perch shell is a mismatch', () async {
        final rig = await WifiRig.start();
        await rig.pair(shellVersionName: '1.0');
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
        expect(rig.errText, contains('1.0'));
        expect(rig.serve.server.rev, 0);
      });

      test('a matching phone next to a mismatched one is enough', () async {
        final rig = await WifiRig.start();
        await rig.pair(model: 'old phone', shellVersionName: other);
        await rig.pair(model: 'new phone');
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
            reason: rig.errText);
        expect(rig.serve.server.rev, 1);
      });

      test('the same engine but another build key is a mismatch too', () async {
        final rig = await WifiRig.start();
        const stale = '3.50.0-perch-371f77202a73-tdeadbeef';
        await rig.pair(shellVersionName: stale);
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
        expect(rig.serve.server.rev, 0, reason: 'nothing is published');
        // Names the shell on the phone and the one perch would build.
        expect(rig.errText, contains(stale));
        expect(rig.errText, contains(buildKey8));
        expect(rig.errText, contains('perch prepare'));
        expect(rig.errText, contains('flutter run -d perch'));
        expect(rig.errText, contains('adb'));
        expect(rig.errText, isNot(contains('install-shell')));
      });

      test('the exact shell version name matches', () async {
        final rig = await WifiRig.start();
        await rig.pair(shellVersionName: rig.matchingShell);
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
            reason: rig.errText);
      });

      test('the Flutter version in the name does not matter, engine and key do',
          () async {
        final rig = await WifiRig.start();
        await rig.pair(
          shellVersionName: '3.50.0-beta.1-perch-371f77202a73-t$buildKey8',
        );
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
            reason: rig.errText);
      });

      test('an old shell of the old recipe (key of recipe 2) is a mismatch',
          () async {
        final rig = await WifiRig.start();
        await rig.pair(shellVersionName: '3.50.0-perch-371f77202a73-t87e8eefa');
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
        expect(rig.serve.server.rev, 0);
      });

      test('a matching phone next to a stale-key one is enough', () async {
        final rig = await WifiRig.start();
        await rig.pair(
            model: 'stale',
            shellVersionName: '3.50.0-perch-371f77202a73-tdeadbeef');
        await rig.pair(model: 'fresh');
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
            reason: rig.errText);
        expect(rig.serve.server.rev, 1);
      });

      test('the key follows the project: other plugins, another key', () async {
        // A project whose manifest adds a permission gets its own generic
        // shell: a phone with the plain shell no longer matches.
        final rig = await WifiRig.start();
        Directory('${rig.projectDir}/android/app/src/main')
            .createSync(recursive: true);
        File('${rig.projectDir}/android/app/src/main/AndroidManifest.xml')
            .writeAsStringSync(
          '<manifest xmlns:android="http://schemas.android.com/apk/res/android">\n'
          '    <uses-permission android:name="android.permission.CAMERA"/>\n'
          '    <application android:label="x"/>\n</manifest>\n',
        );
        await rig.pair();
        expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 1);
        expect(rig.serve.server.rev, 0);
        expect(rig.errText, contains('perch prepare'));
      });
    });

    test('never prints a token or the secret', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      await rig.go(<String>['wifi', 'install', rig.bundle]);
      final all = '${rig.outText}${rig.errText}';
      expect(all, isNot(contains(token)));
      expect(all, isNot(contains(rig.serve.server.controlSecret)));
    });
  });

  group('run', () {
    const uri = 'http://192.168.1.50:41234/AbC123dEf4g=/';
    String listening(String uri) => 'The Dart VM service is listening on $uri';

    Future<(WifiRig, String)> installed() async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      rig.out.clear();
      return (rig, token);
    }

    test('prints the VM service line once the phone runs, then waits',
        () async {
      final (rig, token) = await installed();
      final done = Completer<void>();
      var finished = false;
      final result = rig.go(<String>['wifi', 'run'],
          terminate: done.future).whenComplete(() => finished = true);

      await rig.serve.postStatus(
          token,
          phoneStatus(
              state: DeviceState.syncing,
              vm: null,
              message: 'Downloading 1 of 3 files'));
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(rig.outLines, isNot(contains(listening(uri))));
      await rig.serve.postStatus(token, phoneStatus());
      await waitFor(() => rig.outLines.contains(listening(uri)),
          reason: 'the VM service line');

      await Future<void>.delayed(const Duration(milliseconds: 700));
      expect(finished, isFalse, reason: 'run stays alive');
      done.complete();
      expect(await result, 0);
    });

    test('the line is exactly the one the Flutter tool matches', () async {
      final (rig, token) = await installed();
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await rig.serve.postStatus(token, phoneStatus());
      await waitFor(() => rig.outText.contains('listening'));
      done.complete();
      await result;
      final lines = rig.outLines
          .where((l) => l.startsWith('The Dart VM service is listening on'))
          .toList();
      expect(lines, <String>[listening(uri)]);
      expect(
        RegExp(r'^The Dart VM service is listening on (http\S+)$')
            .firstMatch(lines.single)![1],
        uri,
      );
    });

    test('a phone that is already running at start is found at once', () async {
      final (rig, token) = await installed();
      await rig.serve.postStatus(token, phoneStatus());
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await waitFor(() => rig.outLines.contains(listening(uri)));
      done.complete();
      expect(await result, 0);
    });

    test('a later revision also counts', () async {
      final (rig, token) = await installed();
      await rig.serve.postStatus(token, phoneStatus(rev: 4));
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await waitFor(() => rig.outLines.contains(listening(uri)));
      done.complete();
      await result;
    });

    test('a VM service of an older revision is not this run', () async {
      final (rig, token) = await installed();
      await rig.serve.postStatus(
          token, phoneStatus(rev: 0, vm: 'http://10.0.0.1:1/old=/'));
      final code = await rig.go(
        <String>['wifi', 'run'],
        wifiRunTimeout: const Duration(seconds: 1),
      );
      expect(code, 1);
      expect(rig.outText, isNot(contains('listening')));
      expect(rig.outText, isNot(contains('old=')));
    });

    test('nothing from the phone in time: exit 1 with a hint', () async {
      final (rig, _) = await installed();
      final watch = Stopwatch()..start();
      final code = await rig.go(
        <String>['wifi', 'run'],
        wifiRunTimeout: const Duration(seconds: 1),
      );
      expect(code, 1);
      expect(watch.elapsed,
          greaterThanOrEqualTo(const Duration(milliseconds: 900)));
      expect(watch.elapsed, lessThan(const Duration(seconds: 8)));
      expect(rig.errText, contains('Perch on your phone'));
    });

    test('a phone that reports an error: its message, exit 1', () async {
      final (rig, token) = await installed();
      final result = rig.go(<String>['wifi', 'run']);
      await Future<void>.delayed(const Duration(milliseconds: 200));
      await rig.serve.postStatus(
        token,
        phoneStatus(
          state: DeviceState.error,
          vm: null,
          message: 'Download failed: connection reset',
        ),
      );
      expect(await result, 1);
      expect(rig.errText, contains('Download failed: connection reset'));
      expect(rig.outText, isNot(contains('listening')));
    });

    test('an error of an older revision is not this run\'s', () async {
      final (rig, token) = await installed();
      await rig.serve.postStatus(
        token,
        phoneStatus(
            rev: 0, state: DeviceState.error, vm: null, message: 'old trouble'),
      );
      final code = await rig.go(
        <String>['wifi', 'run'],
        wifiRunTimeout: const Duration(seconds: 1),
      );
      expect(code, 1);
      expect(rig.errText, isNot(contains('old trouble')));
      expect(rig.errText, contains('Perch on your phone'));
    });

    test('syncing messages are relayed while waiting', () async {
      final (rig, token) = await installed();
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await rig.serve.postStatus(
        token,
        phoneStatus(
            state: DeviceState.syncing,
            vm: null,
            message: 'Downloading 12 of 40 files'),
      );
      await waitFor(() => rig.outText.contains('Downloading 12 of 40 files'),
          reason: 'the relayed message');
      done.complete();
      await rig.serve.postStatus(token, phoneStatus());
      expect(await result, anyOf(0, 1));
    });

    test('nothing published yet: exit 1, run install first', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      expect(await rig.go(<String>['wifi', 'run']), 1);
      expect(rig.errText, contains('perch wifi install'));
    });

    test('no server: run perch serve', () async {
      final (rig, _) = await installed();
      await rig.serve.server.close();
      expect(await rig.go(<String>['wifi', 'run']), 1);
      expect(rig.errText, contains('`perch serve`'));
    });

    test('terminate before the phone answers: stops cleanly', () async {
      final (rig, _) = await installed();
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await Future<void>.delayed(const Duration(milliseconds: 300));
      done.complete();
      expect(await result, anyOf(0, 130));
    });

    test('never prints a token or the secret', () async {
      final (rig, token) = await installed();
      await rig.serve.postStatus(token, phoneStatus());
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await waitFor(() => rig.outText.contains('listening'));
      done.complete();
      await result;
      final all = '${rig.outText}${rig.errText}';
      expect(all, isNot(contains(token)));
      expect(all, isNot(contains(rig.serve.server.controlSecret)));
    });

    test('the install-run sequence of the Flutter tool', () async {
      final rig = await WifiRig.start();
      final token = await rig.pair();
      // uninstall, install, run: what `flutter run -d perch-wifi` does.
      expect(await rig.go(<String>['wifi', 'uninstall']), 0);
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0);
      final done = Completer<void>();
      final result = rig.go(<String>['wifi', 'run'], terminate: done.future);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      await rig.serve
          .postStatus(token, phoneStatus(state: DeviceState.syncing, vm: null));
      await rig.serve.postStatus(token, phoneStatus());
      await waitFor(() => rig.outLines.contains(listening(uri)));
      done.complete();
      expect(await result, 0);
    });
  });
}
