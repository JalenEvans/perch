import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';
import 'support/shell_rig_lock.dart';

/// A hand-written clock: returns [now], then advances it by [step]. [onCall]
/// runs before each reading, with the 1-based call number, so a test can
/// change the world "while perch is waiting".
class FakeClock {
  FakeClock({
    DateTime? start,
    this.step = Duration.zero,
    this.onCall,
  })  : start = start ?? DateTime.utc(2026, 12, 2, 12),
        now = start ?? DateTime.utc(2026, 12, 2, 12);

  final DateTime start;
  final Duration step;
  final void Function(int call)? onCall;
  DateTime now;
  int calls = 0;

  DateTime read() {
    calls++;
    onCall?.call(calls);
    final reading = now;
    now = now.add(step);
    return reading;
  }
}

String lockJson({int pid = 4242, required DateTime startedAt}) =>
    jsonEncode(<String, Object?>{
      'pid': pid,
      'startedAt': startedAt.toUtc().toIso8601String(),
    });

void writeLock(ShellRig rig, String content) {
  File(rig.lockPath)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

bool lockExists(ShellRig rig) => File(rig.lockPath).existsSync();

const Duration poll = Duration.zero;

void main() {
  group('cache lock held during a build', () {
    test('holds {pid, startedAt} at <cacheRoot>/.lock while building',
        () async {
      final rig = await ShellRig.create();
      final clock = FakeClock();

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 1),
      );
      expect(code, 0);

      for (final snapshot in <String?>[
        rig.lockAtCreate,
        rig.lockAtBuildStart
      ]) {
        expect(snapshot, isNotNull, reason: 'lock held while flutter runs');
        final json = jsonDecode(snapshot!) as Map<String, Object?>;
        expect(json['pid'], isA<int>());
        expect(
          DateTime.parse(json['startedAt']! as String)
              .isAtSameMomentAs(clock.start),
          isTrue,
        );
      }
      expect(rig.lockPath, '${rig.cacheRoot}/.lock');
    });

    test('is released after a successful build', () async {
      final rig = await ShellRig.create();
      expect(await rig.goLocked(<String>['shell', 'build']), 0);
      expect(lockExists(rig), isFalse);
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
      test('is released when $name', () async {
        final rig = await ShellRig.create();
        arrange(rig);

        expect(await rig.goLocked(<String>['shell', 'build']), 1);
        expect(rig.lockAtCreate ?? rig.lockAtBuildStart ?? 'n/a', isNotNull);
        expect(lockExists(rig), isFalse);
      });
    });

    test('a failed build holds the lock while it ran', () async {
      final rig = await ShellRig.create();
      rig.buildExit = 1;
      await rig.goLocked(<String>['shell', 'build']);
      expect(rig.lockAtBuildStart, isNotNull);
      expect(lockExists(rig), isFalse);
    });
  });

  group('cache lock and cache hits', () {
    test('a cache hit takes no lock', () async {
      final rig = await ShellRig.create();
      rig.putApk();

      expect(await rig.goLocked(<String>['shell', 'build']), 0);
      expect(lockExists(rig), isFalse);
      expect(rig.builds, isEmpty);
    });

    test('a cache hit does not wait for someone else\'s fresh lock', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      final clock = FakeClock();
      final foreign = lockJson(startedAt: clock.start);
      writeLock(rig, foreign);

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 1),
      );
      expect(code, 0);
      expect(rig.outLines, contains(rig.apkPath));
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('re-checks the cache after acquiring: another build finished first',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      writeLock(
          rig, lockJson(startedAt: start.subtract(const Duration(minutes: 1))));
      final clock = FakeClock(
        start: start,
        step: const Duration(seconds: 1),
        onCall: (call) {
          if (call == 4) {
            // The other perch finishes its build and releases the lock.
            File(rig.lockPath).deleteSync();
            rig.putApk();
          }
        },
      );

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 10),
      );
      expect(code, 0);
      expect(rig.builds, isEmpty, reason: 'the finished build is reused');
      expect(rig.outLines, contains(rig.apkPath));
      expect(lockExists(rig), isFalse);
    });
  });

  group('cache lock contention', () {
    test('waits for a fresh lock, then builds once it is released', () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      writeLock(
          rig, lockJson(startedAt: start.subtract(const Duration(minutes: 1))));
      final clock = FakeClock(
        start: start,
        step: const Duration(seconds: 1),
        onCall: (call) {
          if (call == 4) File(rig.lockPath).deleteSync();
        },
      );

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 10),
      );
      expect(code, 0);
      expect(rig.builds, hasLength(2));
      expect(rig.lockAtBuildStart, isNotNull);
      expect(lockExists(rig), isFalse);
    });

    test('times out against a fresh lock: exit 1, message, lock untouched',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      final foreign =
          lockJson(startedAt: start.subtract(const Duration(minutes: 1)));
      writeLock(rig, foreign);
      final clock = FakeClock(start: start, step: const Duration(minutes: 1));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 5),
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('another perch shell build'));
      expect(rig.builds, isEmpty);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
      expect(File(rig.lockPath).readAsStringSync(), foreign,
          reason: 'never remove a lock we do not own');
    });

    test('a 29 minute old lock is still fresh', () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      final foreign =
          lockJson(startedAt: start.subtract(const Duration(minutes: 29)));
      writeLock(rig, foreign);
      final clock = FakeClock(start: start, step: const Duration(seconds: 5));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 20),
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('another perch shell build'));
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('a 31 minute old lock is stale: taken over', () async {
      final rig = await ShellRig.create();
      final clock = FakeClock();
      final stale = lockJson(
        startedAt: clock.start.subtract(const Duration(minutes: 31)),
      );
      writeLock(rig, stale);

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
      );
      expect(code, 0);
      expect(rig.builds, hasLength(2));
      expect(rig.lockAtCreate, isNotNull);
      expect(rig.lockAtCreate, isNot(stale), reason: 'now our lock');
      final json = jsonDecode(rig.lockAtCreate!) as Map<String, Object?>;
      expect(
        DateTime.parse(json['startedAt']! as String)
            .isAtSameMomentAs(clock.start),
        isTrue,
      );
      expect(lockExists(rig), isFalse);
    });

    for (final content in <String>[
      'garbage',
      '',
      '{}',
      '[1, 2]',
      '{"pid": 1}',
      '{"pid": 1, "startedAt": "not a date"}',
      '{"pid": 1, "startedAt": 12345}',
    ]) {
      test('an unparseable lock ("$content") is stale: taken over', () async {
        final rig = await ShellRig.create();
        writeLock(rig, content);

        final code = await rig.goLocked(
          <String>['shell', 'build'],
          clock: FakeClock().read,
          lockPollInterval: poll,
          lockTimeout: const Duration(seconds: 5),
        );
        expect(code, 0);
        expect(rig.builds, hasLength(2));
        expect(lockExists(rig), isFalse);
      });
    }
  });

  group('cache lock and usage errors', () {
    final cases = <List<String>>[
      <String>['shell'],
      <String>['shell', 'bogus'],
      <String>['shell', 'build', 'extra'],
      <String>['shell', 'build', '--bogus'],
      <String>['shell', 'build', '--java-home'],
    ];
    for (final args in cases) {
      test('$args never creates the lock or the cache root', () async {
        final rig = await ShellRig.create();
        expect(await rig.goLocked(args), 64);
        expect(lockExists(rig), isFalse);
        expect(Directory(rig.cacheRoot).existsSync(), isFalse);
      });
    }
  });

  group('cache lock and install', () {
    final stale = fixture('dumpsys/installed.txt').replaceFirst(
      'versionName=0.1.0',
      'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
    );
    final matching = fixture('dumpsys/installed.txt').replaceFirst(
      'versionName=0.1.0',
      'versionName=3.50.0-perch-371f77202a73-t$buildKey8',
    );

    Future<Directory> bundle() async {
      final dir = await Directory.systemTemp.createTemp('perch_lock_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
      return dir;
    }

    ProcessResult? Function(Call) answers(String dump) =>
        (call) => call.arguments.contains('dumpsys') ? ok(dump) : null;

    test('an install-triggered build waits, then times out: nothing replaced',
        () async {
      final rig = await ShellRig.create(handler: answers(stale));
      final dir = await bundle();
      final start = DateTime.utc(2026, 12, 2, 12);
      writeLock(
          rig, lockJson(startedAt: start.subtract(const Duration(minutes: 1))));
      final clock = FakeClock(start: start, step: const Duration(minutes: 1));

      final code = await rig.goLocked(
        <String>['android', 'install', dir.path],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 5),
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('another perch shell build'));
      expect(rig.builds, isEmpty);
      // Only the version check ran: no uninstall, install or push.
      expect(rig.runnerArgs, hasLength(1));
      expect(rig.runnerArgs.single, contains('dumpsys'));
    });

    test('an install-triggered build takes and releases the lock', () async {
      final rig = await ShellRig.create(handler: answers(stale));
      final dir = await bundle();

      final code = await rig.goLocked(
        <String>['android', 'install', dir.path],
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
      );
      expect(code, 0);
      expect(rig.lockAtBuildStart, isNotNull);
      expect(lockExists(rig), isFalse);
    });

    test('a matching shell needs no build and no lock', () async {
      final rig = await ShellRig.create(handler: answers(matching));
      final dir = await bundle();
      writeLock(
        rig,
        lockJson(startedAt: DateTime.now().toUtc()),
      );
      final foreign = File(rig.lockPath).readAsStringSync();

      final code = await rig.goLocked(
        <String>['android', 'install', dir.path],
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 1),
      );
      expect(code, 0);
      expect(rig.builds, isEmpty);
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('an install with an already cached shell takes no lock', () async {
      final rig = await ShellRig.create(handler: answers(stale));
      rig.putApk();
      final dir = await bundle();

      final code = await rig.goLocked(
        <String>['android', 'install', dir.path],
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
      );
      expect(code, 0);
      expect(rig.builds, isEmpty);
      expect(lockExists(rig), isFalse);
    });
  });
}
