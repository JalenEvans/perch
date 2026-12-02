import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';

/// Creates [name] under the cache root as a directory holding a file.
///
/// It has no `.perch-complete` stamp, i.e. it is a partial build: unstamped
/// siblings of the current revision are always pruned, whatever the keep-3
/// rule says about stamped builds (see cache_lru_test.dart for those).
Directory siblingDir(ShellRig rig, String name) {
  final dir = Directory('${rig.cacheRoot}/$name/perch_shell/build')
    ..createSync(recursive: true);
  File('${dir.path}/app-debug.apk').writeAsStringSync('old apk');
  return Directory('${rig.cacheRoot}/$name');
}

File siblingFile(ShellRig rig, String name) {
  return File('${rig.cacheRoot}/$name')
    ..createSync(recursive: true)
    ..writeAsStringSync('not a directory');
}

void main() {
  group('cache prune after a successful build', () {
    // 3.50.0 test SDK: rev12 371f77202a73, current key is buildKey8.
    const rev = '371f77202a73';

    test('removes older builds of the same engine revision', () async {
      final rig = await ShellRig.create();
      final old1 = siblingDir(rig, '$rev-deadbeef');
      final old2 = siblingDir(rig, '$rev-00000000');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(old1.existsSync(), isFalse);
      expect(old2.existsSync(), isFalse);
    });

    test('keeps the freshly built dir intact', () async {
      final rig = await ShellRig.create();
      siblingDir(rig, '$rev-deadbeef');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(File(rig.apkPath).existsSync(), isTrue);
      expect(rig.stampExists, isTrue);
      expect(rig.buildDir, '${rig.cacheRoot}/$rev-$buildKey8/perch_shell');
      expect(rig.outLines, contains(rig.apkPath));
    });

    test('leaves other engine revisions alone', () async {
      final rig = await ShellRig.create();
      final otherRev = siblingDir(rig, 'cf56914b326e-deadbeef');
      final otherRevSameKey = siblingDir(rig, 'cf56914b326e-$buildKey8');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(otherRev.existsSync(), isTrue);
      expect(otherRevSameKey.existsSync(), isTrue);
    });

    for (final name in <String>[
      '$rev-xyz',
      '$rev-DEADBEEF',
      '$rev-deadbee',
      '$rev-deadbeef0',
      '$rev-deadbeeg',
      '$rev-',
      rev,
      '${rev}_deadbeef',
      '${rev}deadbeef',
      '371f77202a7-deadbeef',
      '1$rev-deadbeef',
      'notes',
      '.keep',
    ]) {
      test('leaves "$name" alone (not <rev12>-<8 hex>)', () async {
        final rig = await ShellRig.create();
        final dir = siblingDir(rig, name);

        expect(await rig.go(<String>['shell', 'build']), 0);
        expect(dir.existsSync(), isTrue);
      });
    }

    test('leaves files alone, even with a matching name', () async {
      final rig = await ShellRig.create();
      final file = siblingFile(rig, '$rev-cafebabe');
      final other = siblingFile(rig, 'README.txt');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(file.existsSync(), isTrue);
      expect(other.existsSync(), isTrue);
    });

    test('removes the whole old tree, contents included', () async {
      final rig = await ShellRig.create();
      final old = siblingDir(rig, '$rev-deadbeef');
      File('${old.path}/perch_shell/lib/main.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('old');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(old.existsSync(), isFalse);
    });

    test('the 3.10.6 revision prunes its own siblings only', () async {
      final rig = await ShellRig.create(sdk: sdk3106);
      final mine = siblingDir(rig, 'cdbeda788a29-deadbeef');
      final theirs = siblingDir(rig, '$rev-deadbeef');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(mine.existsSync(), isFalse);
      expect(theirs.existsSync(), isTrue);
    });

    test('an uppercase engine revision prunes the lowercase siblings',
        () async {
      final rig = await ShellRig.create(sdk: sdk3106);
      File('${rig.sdkRoot}/bin/internal/engine.version')
          .writeAsStringSync('CDBEDA788A293FA29665DC3FA3D6E63BD221CB0D\n');
      final mine = siblingDir(rig, 'cdbeda788a29-deadbeef');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(mine.existsSync(), isFalse);
    });

    test('a delete error is ignored: exit 0, the build is reported', () async {
      final rig = await ShellRig.create();
      final stuck = siblingDir(rig, '$rev-aaaaaaaa');
      final removable = siblingDir(rig, '$rev-bbbbbbbb');
      // A read-only directory inside makes the recursive delete fail.
      final locked = '${stuck.path}/perch_shell/build';
      Process.runSync('chmod', <String>['555', locked]);
      addTearDown(() => Process.runSync('chmod', <String>['755', locked]));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.outLines, contains(rig.apkPath));
      expect(rig.err.toString(), isEmpty, reason: 'pruning is silent');
      expect(removable.existsSync(), isFalse,
          reason: 'one failure must not stop the rest');
      expect(stuck.existsSync(), isTrue);
    }, skip: Platform.isWindows ? 'chmod semantics' : false);

    test('also prunes after an install-triggered build', () async {
      final stale = fixture('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(stale) : null,
      );
      final old = siblingDir(rig, '$rev-deadbeef');
      final dir = await Directory.systemTemp.createTemp('perch_prune_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.builds, hasLength(2));
      expect(old.existsSync(), isFalse);
    });
  });

  group('cache prune only on a successful new build', () {
    const rev = '371f77202a73';

    test('a cache hit prunes nothing', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      final old = siblingDir(rig, '$rev-deadbeef');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds, isEmpty);
      expect(old.existsSync(), isTrue);
    });

    final failures = <String, void Function(ShellRig)>{
      'flutter build fails': (rig) => rig.buildExit = 1,
      'flutter create fails': (rig) => rig.createExit = 2,
      'flutter create throws': (rig) => rig.createThrows = true,
      'no apk is produced': (rig) => rig.writeApk = false,
      'a patch fails': (rig) =>
          rig.gradleOverride = 'android {\n  compileSdk 34\n}\n',
    };
    failures.forEach((name, arrange) {
      test('nothing is pruned when $name', () async {
        final rig = await ShellRig.create();
        arrange(rig);
        final old = siblingDir(rig, '$rev-deadbeef');

        expect(await rig.go(<String>['shell', 'build']), 1);
        expect(old.existsSync(), isTrue);
        expect(
          File('${old.path}/perch_shell/build/app-debug.apk').existsSync(),
          isTrue,
        );
      });
    });

    test('an APK without the stamp is rebuilt, then old siblings are pruned',
        () async {
      final rig = await ShellRig.create();
      rig.putApk(stamp: false);
      final old = siblingDir(rig, '$rev-deadbeef');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds, hasLength(2));
      expect(old.existsSync(), isFalse);
    });

    test('usage errors prune nothing', () async {
      final rig = await ShellRig.create();
      final old = siblingDir(rig, '$rev-deadbeef');

      expect(await rig.go(<String>['shell', 'build', '--bogus']), 64);
      expect(old.existsSync(), isTrue);
    });
  });
}
