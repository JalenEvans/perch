import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';

/// Keep-3 pruning and the cache-hit touch.
///
/// After a successful NEW build, per engine revision (`<rev12>-<8 hex>` dirs
/// next to the build) at most 3 builds survive, the current one included. A
/// build counts as "used" by the mtime of `<dir>/perch_shell/.perch-complete`;
/// the newest stamps win. The current build is always kept. Dirs without a
/// stamp (partial builds) never count and are deleted. Other revisions,
/// non-matching names and plain files are untouched, and delete errors are
/// ignored. A cache hit touches the stamp (and prunes nothing).
const String rev = '371f77202a73';

/// A fake finished older build `<rev>-<key>` whose stamp has mtime [used].
Directory stamped(
  ShellRig rig,
  String name, {
  required DateTime used,
  DateTime? apkTime,
}) {
  final dir = Directory('${rig.cacheRoot}/$name');
  final apk = File(
    '${dir.path}/perch_shell/build/app/outputs/flutter-apk/app-debug.apk',
  )
    ..createSync(recursive: true)
    ..writeAsStringSync('old apk');
  if (apkTime != null) apk.setLastModifiedSync(apkTime);
  File('${dir.path}/perch_shell/.perch-complete')
    ..createSync(recursive: true)
    ..writeAsStringSync('')
    ..setLastModifiedSync(used);
  return dir;
}

Directory unstamped(ShellRig rig, String name) {
  final dir = Directory('${rig.cacheRoot}/$name/perch_shell/build')
    ..createSync(recursive: true);
  File('${dir.path}/app-debug.apk').writeAsStringSync('partial');
  return Directory('${rig.cacheRoot}/$name');
}

final DateTime base = DateTime.now().toUtc().subtract(const Duration(days: 30));

/// `base + n days`: a bigger [n] is a more recent use.
DateTime day(int n) => base.add(Duration(days: n));

String key(int n) => n.toRadixString(16).padLeft(8, '0');

String name(int n, {String revision = rev}) => '$revision-${key(n)}';

DateTime stampTime(Directory dir) =>
    File('${dir.path}/perch_shell/.perch-complete').lastModifiedSync();

void expectRecent(DateTime time,
    {Duration within = const Duration(seconds: 30)}) {
  final age = DateTime.now().difference(time);
  expect(age.inSeconds.abs(), lessThan(within.inSeconds),
      reason: 'expected a recent mtime, got $time');
}

void main() {
  group('keep-3 prune by stamp mtime', () {
    test('keeps the current build and the 2 most recently used older ones',
        () async {
      final rig = await ShellRig.create();
      final oldest = stamped(rig, name(1), used: day(1));
      final old = stamped(rig, name(2), used: day(2));
      final newer = stamped(rig, name(3), used: day(3));
      final newest = stamped(rig, name(4), used: day(4));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(oldest.existsSync(), isFalse);
      expect(old.existsSync(), isFalse);
      expect(newer.existsSync(), isTrue);
      expect(newest.existsSync(), isTrue);
      expect(File(rig.apkPath).existsSync(), isTrue);
    });

    test('two older stamped builds plus the current one: nothing is pruned',
        () async {
      final rig = await ShellRig.create();
      final a = stamped(rig, name(1), used: day(1));
      final b = stamped(rig, name(2), used: day(2));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(a.existsSync(), isTrue);
      expect(b.existsSync(), isTrue);
    });

    test('exactly three in total: the 4th oldest goes', () async {
      final rig = await ShellRig.create();
      final a = stamped(rig, name(1), used: day(1));
      final b = stamped(rig, name(2), used: day(2));
      final c = stamped(rig, name(3), used: day(3));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(a.existsSync(), isFalse);
      expect(b.existsSync(), isTrue);
      expect(c.existsSync(), isTrue);
    });

    test('many old builds: only the 2 newest survive next to the current one',
        () async {
      final rig = await ShellRig.create();
      final dirs = <int, Directory>{
        for (var i = 1; i <= 8; i++) i: stamped(rig, name(i), used: day(i)),
      };

      expect(await rig.go(<String>['shell', 'build']), 0);
      for (var i = 1; i <= 6; i++) {
        expect(dirs[i]!.existsSync(), isFalse, reason: 'build $i is too old');
      }
      expect(dirs[7]!.existsSync(), isTrue);
      expect(dirs[8]!.existsSync(), isTrue);
    });

    test('the order is the stamp mtime, not the name, apk time or dir time',
        () async {
      final rig = await ShellRig.create();
      // Names, apk times and dir times all say "newest first" for the wrong
      // builds; only the stamps say which were used last.
      final usedLongAgo = stamped(
        rig,
        name(0xffffffff),
        used: day(1),
        apkTime: day(20),
      );
      final usedMiddle = stamped(
        rig,
        name(0x80000000),
        used: day(5),
        apkTime: day(10),
      );
      final usedRecently = stamped(
        rig,
        name(0x00000001),
        used: day(9),
        apkTime: day(1),
      );
      final usedLast = stamped(
        rig,
        name(0x00000002),
        used: day(10),
        apkTime: day(2),
      );

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(usedLongAgo.existsSync(), isFalse);
      expect(usedMiddle.existsSync(), isFalse);
      expect(usedRecently.existsSync(), isTrue);
      expect(usedLast.existsSync(), isTrue);
    });

    test('unstamped dirs never count towards the limit and are deleted',
        () async {
      final rig = await ShellRig.create();
      final keepA = stamped(rig, name(1), used: day(1));
      final keepB = stamped(rig, name(2), used: day(2));
      final partial = <Directory>[
        for (var i = 10; i < 15; i++) unstamped(rig, name(i)),
      ];

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(keepA.existsSync(), isTrue);
      expect(keepB.existsSync(), isTrue);
      for (final dir in partial) {
        expect(dir.existsSync(), isFalse, reason: dir.path);
      }
    });

    test('a stamp at the wrong depth does not count', () async {
      final rig = await ShellRig.create();
      final misplaced =
          Directory('${rig.cacheRoot}/${name(7)}/perch_shell/build')
            ..createSync(recursive: true);
      File('${rig.cacheRoot}/${name(7)}/.perch-complete').writeAsStringSync('');
      expect(misplaced.existsSync(), isTrue);

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(Directory('${rig.cacheRoot}/${name(7)}').existsSync(), isFalse);
    });

    test('the current build is always kept, even if every sibling is newer',
        () async {
      final rig = await ShellRig.create();
      final future = DateTime.now().toUtc().add(const Duration(days: 10));
      final a =
          stamped(rig, name(1), used: future.add(const Duration(days: 1)));
      final b =
          stamped(rig, name(2), used: future.add(const Duration(days: 2)));
      final c =
          stamped(rig, name(3), used: future.add(const Duration(days: 3)));
      final d =
          stamped(rig, name(4), used: future.add(const Duration(days: 4)));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(File(rig.apkPath).existsSync(), isTrue);
      expect(rig.stampExists, isTrue);
      expect(a.existsSync(), isFalse);
      expect(b.existsSync(), isFalse);
      expect(c.existsSync(), isTrue);
      expect(d.existsSync(), isTrue);
    });

    test('kept builds are not touched, only left alone', () async {
      final rig = await ShellRig.create();
      final kept = stamped(rig, name(5), used: day(5));
      final before = stampTime(kept);

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(stampTime(kept), before);
    });

    test('the freshly built stamp is recent', () async {
      final rig = await ShellRig.create();
      expect(await rig.go(<String>['shell', 'build']), 0);
      expectRecent(File(rig.stampPath).lastModifiedSync());
    });

    test('other engine revisions keep every build they have', () async {
      final rig = await ShellRig.create();
      final others = <Directory>[
        for (var i = 1; i <= 6; i++)
          stamped(rig, name(i, revision: 'cf56914b326e'), used: day(i)),
      ];
      final partialOther = unstamped(rig, name(9, revision: 'cdbeda788a29'));

      expect(await rig.go(<String>['shell', 'build']), 0);
      for (final dir in others) {
        expect(dir.existsSync(), isTrue, reason: dir.path);
      }
      expect(partialOther.existsSync(), isTrue);
    });

    test('names that do not look like <rev12>-<8 hex> are never pruned',
        () async {
      final rig = await ShellRig.create();
      final odd = <Directory>[
        for (final n in <String>[
          '$rev-XYZ',
          '$rev-DEADBEEF',
          '$rev-deadbee',
          '$rev-deadbeef0',
          '371f77202a7-deadbeef',
          'notes',
        ])
          stamped(rig, n, used: day(1)),
      ];

      expect(await rig.go(<String>['shell', 'build']), 0);
      for (final dir in odd) {
        expect(dir.existsSync(), isTrue, reason: dir.path);
      }
    });

    test('files named like builds are never pruned', () async {
      final rig = await ShellRig.create();
      final file = File('${rig.cacheRoot}/${name(3)}')
        ..createSync(recursive: true)
        ..writeAsStringSync('not a dir');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(file.existsSync(), isTrue);
    });

    test('a stamped build that cannot be deleted is ignored', () async {
      final rig = await ShellRig.create();
      final stuck = stamped(rig, name(1), used: day(1));
      final removable = stamped(rig, name(2), used: day(2));
      final keepA = stamped(rig, name(3), used: day(3));
      final keepB = stamped(rig, name(4), used: day(4));
      final locked = '${stuck.path}/perch_shell/build';
      Process.runSync('chmod', <String>['555', locked]);
      addTearDown(() => Process.runSync('chmod', <String>['755', locked]));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.outLines, contains(rig.apkPath));
      expect(rig.err.toString(), isEmpty);
      expect(removable.existsSync(), isFalse,
          reason: 'one failure must not stop the rest');
      expect(stuck.existsSync(), isTrue);
      expect(keepA.existsSync(), isTrue);
      expect(keepB.existsSync(), isTrue);
    }, skip: Platform.isWindows ? 'chmod semantics' : false);

    test('also applies after an install-triggered build', () async {
      final stale = fixture('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(stale) : null,
      );
      final oldest = stamped(rig, name(1), used: day(1));
      final old = stamped(rig, name(2), used: day(2));
      final newer = stamped(rig, name(3), used: day(3));
      final newest = stamped(rig, name(4), used: day(4));
      final dir = await Directory.systemTemp.createTemp('perch_lru_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.builds, hasLength(2));
      expect(oldest.existsSync(), isFalse);
      expect(old.existsSync(), isFalse);
      expect(newer.existsSync(), isTrue);
      expect(newest.existsSync(), isTrue);
    });

    test('a cache hit prunes nothing, however many builds there are', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      final dirs = <Directory>[
        for (var i = 1; i <= 5; i++) stamped(rig, name(i), used: day(i)),
      ];
      final partial = unstamped(rig, name(20));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds, isEmpty);
      for (final dir in <Directory>[...dirs, partial]) {
        expect(dir.existsSync(), isTrue, reason: dir.path);
      }
    });

    final failures = <String, void Function(ShellRig)>{
      'flutter build fails': (rig) => rig.buildExit = 1,
      'flutter create fails': (rig) => rig.createExit = 2,
      'no apk is produced': (rig) => rig.writeApk = false,
      'a patch fails': (rig) =>
          rig.gradleOverride = 'android {\n  compileSdk 34\n}\n',
    };
    failures.forEach((label, arrange) {
      test('nothing is pruned when $label', () async {
        final rig = await ShellRig.create();
        arrange(rig);
        final dirs = <Directory>[
          for (var i = 1; i <= 5; i++) stamped(rig, name(i), used: day(i)),
        ];

        expect(await rig.go(<String>['shell', 'build']), 1);
        for (final dir in dirs) {
          expect(dir.existsSync(), isTrue, reason: dir.path);
        }
      });
    });
  });

  group('a cache hit touches the stamp', () {
    final long = DateTime.utc(2001, 1, 1);

    test('the stamp becomes recent, the apk and the stamp content stay',
        () async {
      final rig = await ShellRig.create();
      rig.putApk();
      File(rig.stampPath)
        ..writeAsStringSync('stamp content')
        ..setLastModifiedSync(long);
      File(rig.apkPath).setLastModifiedSync(DateTime.utc(2002, 2, 2));

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds, isEmpty);
      expectRecent(File(rig.stampPath).lastModifiedSync());
      expect(File(rig.stampPath).readAsStringSync(), 'stamp content');
      expect(
        File(rig.apkPath).lastModifiedSync().toUtc(),
        DateTime.utc(2002, 2, 2),
        reason: 'only the stamp is touched',
      );
    });

    test('a fresh stamp stays recent too (repeat cache hits)', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(await rig.go(<String>['shell', 'build']), 0);
      expectRecent(File(rig.stampPath).lastModifiedSync());
    });

    test('an install that finds the shell cached touches it as well', () async {
      final stale = fixture('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(stale) : null,
      );
      rig.putApk();
      File(rig.stampPath).setLastModifiedSync(long);
      final dir = await Directory.systemTemp.createTemp('perch_touch_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.builds, isEmpty);
      expectRecent(File(rig.stampPath).lastModifiedSync());
    });

    test('a failed touch does not fail the command', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      // The stamp is a link to a file we do not own, so setting its mtime
      // fails (EPERM) while it still exists.
      File(rig.stampPath).deleteSync();
      Link(rig.stampPath).createSync('/etc/hosts');
      final before = File('/etc/hosts').lastModifiedSync();

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds, isEmpty);
      expect(rig.outLines, contains(rig.apkPath));
      expect(File('/etc/hosts').lastModifiedSync(), before);
    }, skip: _cannotProveTouchFailure());

    test('a missing stamp is not a cache hit and is not touched into one',
        () async {
      final rig = await ShellRig.create();
      rig.putApk(stamp: false);

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds, hasLength(2), reason: 'rebuilt, not a hit');
    });
  });
}

/// The failed-touch test needs a file the current user cannot touch.
String? _cannotProveTouchFailure() {
  if (Platform.isWindows) return 'needs POSIX ownership rules';
  if (!File('/etc/hosts').existsSync()) return 'no /etc/hosts';
  final uid = Process.runSync('id', <String>['-u']).stdout.toString().trim();
  if (uid == '0') return 'root can touch /etc/hosts';
  return null;
}
