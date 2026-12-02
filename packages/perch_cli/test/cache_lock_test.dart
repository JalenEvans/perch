import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';
import 'support/shell_rig_lock.dart';

/// A hand-written clock: returns [now], then advances it by [step]. [onCall]
/// runs before each reading, with the 1-based call number, so a test can
/// change the world "while perch is waiting".
class FakeClock {
  FakeClock({DateTime? start, this.step = Duration.zero, this.onCall})
      : start = start ?? DateTime.utc(2026, 12, 2, 12),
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

/// The lock file a live perch writes: `{pid, startedAt, heartbeatAt}`.
String lockJson({
  int pid = 4242,
  required DateTime startedAt,
  DateTime? heartbeatAt,
}) =>
    jsonEncode(<String, Object?>{
      'pid': pid,
      'startedAt': startedAt.toUtc().toIso8601String(),
      'heartbeatAt': (heartbeatAt ?? startedAt).toUtc().toIso8601String(),
    });

/// Writes [content] to the rig's lock file, optionally backdating its mtime.
void writeLock(ShellRig rig, String content, {DateTime? modified}) {
  final file = File(rig.lockPath)
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
  if (modified != null) file.setLastModifiedSync(modified);
}

bool lockExists(ShellRig rig) => File(rig.lockPath).existsSync();

Map<String, Object?> decodeLock(String? content) =>
    jsonDecode(content!) as Map<String, Object?>;

DateTime parseTime(Object? value) => DateTime.parse(value! as String);

const Duration poll = Duration.zero;
const Duration staleAfter = Duration(minutes: 2);

void main() {
  group('cache lock held during a build', () {
    test('holds {pid, startedAt, heartbeatAt} at <cacheRoot>/.lock', () async {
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
        rig.lockAtBuildStart,
      ]) {
        expect(snapshot, isNotNull, reason: 'lock held while flutter runs');
        final json = decodeLock(snapshot);
        expect(json['pid'], isA<int>());
        expect(
            parseTime(json['startedAt']).isAtSameMomentAs(clock.start), isTrue);
        expect(parseTime(json['heartbeatAt']).isAtSameMomentAs(clock.start),
            isTrue);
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

  group('cache lock heartbeat', () {
    test('the holder rewrites heartbeatAt during a long build', () async {
      final rig = await ShellRig.create();
      final clock = FakeClock();
      rig.whileBuilding = () async {
        // Two "minutes" of build; real time lets the heartbeat timer fire.
        clock.now = clock.now.add(const Duration(minutes: 1));
        await Future<void>.delayed(const Duration(milliseconds: 80));
        clock.now = clock.now.add(const Duration(minutes: 1));
        await Future<void>.delayed(const Duration(milliseconds: 80));
      };

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockHeartbeatInterval: const Duration(milliseconds: 10),
        lockTimeout: const Duration(minutes: 1),
      );
      expect(code, 0);

      final first = decodeLock(rig.lockAtBuildStart);
      final last = decodeLock(rig.lockAtBuildEnd);
      expect(parseTime(first['heartbeatAt']).isAtSameMomentAs(clock.start),
          isTrue);
      expect(
        parseTime(last['heartbeatAt'])
            .isAtSameMomentAs(clock.start.add(const Duration(minutes: 2))),
        isTrue,
        reason: 'heartbeatAt follows the clock while the build runs',
      );
      expect(last['pid'], first['pid']);
      expect(parseTime(last['startedAt']).isAtSameMomentAs(clock.start), isTrue,
          reason: 'startedAt never changes');
    });

    test(
        'the heartbeat stops with the lock: nothing is rewritten after release',
        () async {
      final rig = await ShellRig.create();
      final code = await rig.goLocked(
        <String>['shell', 'build'],
        lockPollInterval: poll,
        lockHeartbeatInterval: const Duration(milliseconds: 10),
      );
      expect(code, 0);
      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(lockExists(rig), isFalse);
    });

    test('the heartbeat also stops after a failed build', () async {
      final rig = await ShellRig.create();
      rig.buildExit = 1;
      expect(
        await rig.goLocked(
          <String>['shell', 'build'],
          lockPollInterval: poll,
          lockHeartbeatInterval: const Duration(milliseconds: 10),
        ),
        1,
      );
      await Future<void>.delayed(const Duration(milliseconds: 120));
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
        lockStaleAfter: staleAfter,
      );
      expect(code, 0);
      expect(rig.outLines, contains(rig.apkPath));
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('re-checks the cache after acquiring: another build finished first',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      writeLock(rig, lockJson(startedAt: start, heartbeatAt: start));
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
        lockStaleAfter: const Duration(minutes: 10),
      );
      expect(code, 0);
      expect(rig.builds, isEmpty, reason: 'the finished build is reused');
      expect(rig.outLines, contains(rig.apkPath));
      expect(lockExists(rig), isFalse);
    });
  });

  group('cache lock contention', () {
    test('waits for a live holder, then builds once it is released', () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      writeLock(rig, lockJson(startedAt: start, heartbeatAt: start));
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
        lockStaleAfter: const Duration(minutes: 10),
      );
      expect(code, 0);
      expect(rig.builds, hasLength(2));
      expect(rig.lockAtBuildStart, isNotNull);
      expect(lockExists(rig), isFalse);
    });

    test('times out against a live holder: exit 1, message, lock untouched',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      final foreign = lockJson(startedAt: start, heartbeatAt: start);
      writeLock(rig, foreign);
      final clock = FakeClock(start: start, step: const Duration(minutes: 1));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 5),
        lockStaleAfter: const Duration(minutes: 30),
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('another perch shell build'));
      expect(rig.builds, isEmpty);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
      expect(File(rig.lockPath).readAsStringSync(), foreign,
          reason: 'never remove a lock we do not own');
    });

    test('a holder that stopped heartbeating is taken over after staleAfter',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      // The holder died 1 minute before we started waiting.
      final dead = lockJson(
        pid: 4242,
        startedAt: start.subtract(const Duration(minutes: 5)),
        heartbeatAt: start.subtract(const Duration(minutes: 1)),
      );
      writeLock(rig, dead);
      final clock = FakeClock(start: start, step: const Duration(seconds: 30));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 15),
        lockStaleAfter: staleAfter,
      );
      expect(code, 0);
      expect(rig.builds, hasLength(2));
      final ours = decodeLock(rig.lockAtCreate);
      expect(ours['pid'], isNot(4242), reason: 'now our lock');
      expect(lockExists(rig), isFalse);
    });

    test('a live holder whose heartbeat keeps advancing is never taken over',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      late FakeClock clock;
      clock = FakeClock(
        start: start,
        step: const Duration(seconds: 30),
        onCall: (_) {
          // The live holder refreshes its heartbeat every time we look.
          File(rig.lockPath)
            ..createSync(recursive: true)
            ..writeAsStringSync(
              lockJson(pid: 4242, startedAt: start, heartbeatAt: clock.now),
            );
        },
      );

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 5),
        lockStaleAfter: staleAfter,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('another perch shell build'));
      expect(rig.builds, isEmpty);
      expect(decodeLock(File(rig.lockPath).readAsStringSync())['pid'], 4242);
    });

    test('a long-running holder (started 3 hours ago) is fresh if it beats',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      final foreign = lockJson(
        startedAt: start.subtract(const Duration(hours: 3)),
        heartbeatAt: start.subtract(const Duration(seconds: 10)),
      );
      writeLock(rig, foreign);
      final clock = FakeClock(start: start, step: const Duration(seconds: 1));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
        lockStaleAfter: staleAfter,
      );
      expect(code, 1);
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    // Age of the last heartbeat when we start; stale iff older than 2 minutes.
    final stale = <String, Duration>{
      '2 minutes 10 seconds': const Duration(minutes: 2, seconds: 10),
      '3 minutes': const Duration(minutes: 3),
      '31 minutes': const Duration(minutes: 31),
      '3 hours': const Duration(hours: 3),
    };
    stale.forEach((name, age) {
      test('a heartbeat $name old is stale: taken over', () async {
        final rig = await ShellRig.create();
        final clock = FakeClock();
        writeLock(
          rig,
          lockJson(
            startedAt: clock.start.subtract(age),
            heartbeatAt: clock.start.subtract(age),
          ),
        );

        final code = await rig.goLocked(
          <String>['shell', 'build'],
          clock: clock.read,
          lockPollInterval: poll,
          lockTimeout: const Duration(seconds: 5),
          lockStaleAfter: staleAfter,
        );
        expect(code, 0);
        expect(rig.builds, hasLength(2));
        expect(lockExists(rig), isFalse);
      });
    });

    test('a heartbeat 1 minute 50 seconds old is still fresh', () async {
      final rig = await ShellRig.create();
      final start = DateTime.utc(2026, 12, 2, 12);
      final foreign = lockJson(
        startedAt: start.subtract(const Duration(minutes: 5)),
        heartbeatAt: start.subtract(const Duration(minutes: 1, seconds: 50)),
      );
      writeLock(rig, foreign);
      final clock = FakeClock(start: start, step: const Duration(seconds: 1));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
        lockStaleAfter: staleAfter,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('another perch shell build'));
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('a parseable lock ignores the file mtime (fresh heartbeat, old mtime)',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.now().toUtc();
      final foreign = lockJson(startedAt: start, heartbeatAt: start);
      writeLock(
        rig,
        foreign,
        modified: start.subtract(const Duration(hours: 5)),
      );
      final clock = FakeClock(start: start, step: const Duration(seconds: 1));

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
        lockStaleAfter: staleAfter,
      );
      expect(code, 1);
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('a parseable lock ignores the file mtime (old heartbeat, fresh mtime)',
        () async {
      final rig = await ShellRig.create();
      final start = DateTime.now().toUtc();
      writeLock(
        rig,
        lockJson(
          startedAt: start.subtract(const Duration(hours: 1)),
          heartbeatAt: start.subtract(const Duration(hours: 1)),
        ),
        modified: start,
      );
      final clock = FakeClock(start: start);

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(seconds: 5),
        lockStaleAfter: staleAfter,
      );
      expect(code, 0);
      expect(rig.builds, hasLength(2));
    });
  });

  group('cache lock with an unparseable file', () {
    // Anything that does not decode to {pid, startedAt, heartbeatAt}: it is
    // stale only when the file's own mtime is older than staleAfter.
    final contents = <String>[
      'garbage',
      '',
      '{}',
      '[1, 2]',
      '{"pid": 1}',
      '{"pid": 1, "startedAt": "not a date"}',
      '{"pid": 1, "startedAt": "2026-12-02T11:00:00.000Z"}',
      '{"pid": 1, "startedAt": "2026-12-02T11:00:00.000Z", '
          '"heartbeatAt": "not a date"}',
      '{"pid": 1, "startedAt": "2026-12-02T11:00:00.000Z", "heartbeatAt": 5}',
    ];

    for (final content in contents) {
      test('"$content" with an old mtime is stale: taken over', () async {
        final rig = await ShellRig.create();
        final start = DateTime.now().toUtc();
        writeLock(
          rig,
          content,
          modified: start.subtract(const Duration(minutes: 3)),
        );

        final code = await rig.goLocked(
          <String>['shell', 'build'],
          clock: FakeClock(start: start).read,
          lockPollInterval: poll,
          lockTimeout: const Duration(seconds: 5),
          lockStaleAfter: staleAfter,
        );
        expect(code, 0);
        expect(rig.builds, hasLength(2));
        expect(lockExists(rig), isFalse);
      });

      test('"$content" with a fresh mtime is a live lock: wait, then time out',
          () async {
        final rig = await ShellRig.create();
        final start = DateTime.now().toUtc();
        writeLock(
          rig,
          content,
          modified: start.subtract(const Duration(seconds: 10)),
        );

        final code = await rig.goLocked(
          <String>['shell', 'build'],
          clock: FakeClock(start: start, step: const Duration(seconds: 1)).read,
          lockPollInterval: poll,
          lockTimeout: const Duration(seconds: 5),
          lockStaleAfter: staleAfter,
        );
        expect(code, 1);
        expect(rig.err.toString(), contains('another perch shell build'));
        expect(rig.builds, isEmpty);
        expect(File(rig.lockPath).readAsStringSync(), content);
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
      writeLock(rig, lockJson(startedAt: start, heartbeatAt: start));
      final clock = FakeClock(start: start, step: const Duration(minutes: 1));

      final code = await rig.goLocked(
        <String>['android', 'install', dir.path],
        clock: clock.read,
        lockPollInterval: poll,
        lockTimeout: const Duration(minutes: 5),
        lockStaleAfter: const Duration(minutes: 30),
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
      final now = DateTime.now().toUtc();
      writeLock(rig, lockJson(startedAt: now, heartbeatAt: now));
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
