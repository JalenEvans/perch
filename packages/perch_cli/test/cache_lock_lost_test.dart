import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';
import 'support/shell_rig_lock.dart';

/// A lost lock: while we build, the lock file stops being ours (someone took
/// it over, replaced it, or deleted it). "Ours" means the same `pid` AND
/// `startedAt` we wrote. The heartbeat notices (and never rewrites a lock
/// that is not ours), and the build also checks right before it would write
/// the completion stamp, so even a loss between two heartbeats is caught. A
/// lost build exits 1 without a stamp, and release never deletes a lock that
/// is not ours.
String lockJson({
  required int pid,
  required DateTime startedAt,
  DateTime? heartbeatAt,
}) =>
    jsonEncode(<String, Object?>{
      'pid': pid,
      'startedAt': startedAt.toUtc().toIso8601String(),
      'heartbeatAt': (heartbeatAt ?? startedAt).toUtc().toIso8601String(),
    });

Map<String, Object?> decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

/// The lock this process is currently holding, as written to disk.
Map<String, Object?> ours(ShellRig rig) =>
    decode(File(rig.lockPath).readAsStringSync());

final DateTime later = DateTime.now().toUtc().add(const Duration(hours: 1));

const Duration tick = Duration(milliseconds: 10);
const Duration hourly = Duration(hours: 1);
const Duration wait = Duration(milliseconds: 100);

/// Runs `shell build` with [mutate] called in the middle of `flutter build`.
Future<int> buildWithLockChange(
  ShellRig rig,
  void Function(Map<String, Object?> ours) mutate, {
  Duration heartbeat = tick,
  Duration pause = wait,
}) {
  rig.whileBuilding = () async {
    mutate(ours(rig));
    await Future<void>.delayed(pause);
  };
  return rig.goLocked(
    <String>['shell', 'build'],
    lockPollInterval: Duration.zero,
    lockHeartbeatInterval: heartbeat,
    lockTimeout: const Duration(minutes: 1),
  );
}

void writeLock(ShellRig rig, String content) {
  File(rig.lockPath).writeAsStringSync(content);
}

void expectLost(ShellRig rig, int code) {
  expect(code, 1);
  expect(rig.stampExists, isFalse, reason: 'no completion stamp when lost');
  expect(rig.err.toString().toLowerCase(), contains('lock'));
  expect(rig.out.toString(), isNot(contains(rig.apkPath)),
      reason: 'the apk path is only printed for a complete build');
}

void main() {
  group('a lost cache lock', () {
    test('a foreign lock appears: exit 1, no stamp, the foreign lock survives',
        () async {
      final rig = await ShellRig.create();
      final foreign = lockJson(pid: 999999, startedAt: later);

      final code = await buildWithLockChange(
        rig,
        (_) => writeLock(rig, foreign),
      );
      expectLost(rig, code);
      expect(File(rig.lockPath).readAsStringSync(), foreign,
          reason: 'neither the heartbeat nor release may touch it');
    });

    test('the heartbeat never overwrites the foreign lock', () async {
      final rig = await ShellRig.create();
      final foreign = lockJson(pid: 999999, startedAt: later);

      await buildWithLockChange(
        rig,
        (_) => writeLock(rig, foreign),
        heartbeat: const Duration(milliseconds: 5),
        pause: const Duration(milliseconds: 200),
      );
      expect(rig.lockAtBuildEnd, foreign,
          reason: 'still byte-identical after many heartbeat ticks');
    });

    test('a loss between heartbeats is caught before the stamp is written',
        () async {
      final rig = await ShellRig.create();
      final foreign = lockJson(pid: 999999, startedAt: later);

      // The heartbeat is an hour apart and the build ends immediately.
      final code = await buildWithLockChange(
        rig,
        (_) => writeLock(rig, foreign),
        heartbeat: hourly,
        pause: Duration.zero,
      );
      expectLost(rig, code);
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('the same pid with another startedAt is not ours', () async {
      final rig = await ShellRig.create();
      late String replaced;

      final code = await buildWithLockChange(rig, (mine) {
        replaced = lockJson(pid: mine['pid']! as int, startedAt: later);
        writeLock(rig, replaced);
      });
      expectLost(rig, code);
      expect(File(rig.lockPath).readAsStringSync(), replaced);
    });

    test('another pid with the same startedAt is not ours', () async {
      final rig = await ShellRig.create();
      late String replaced;

      final code = await buildWithLockChange(rig, (mine) {
        replaced = lockJson(
          pid: (mine['pid']! as int) + 1,
          startedAt: DateTime.parse(mine['startedAt']! as String),
        );
        writeLock(rig, replaced);
      });
      expectLost(rig, code);
      expect(File(rig.lockPath).readAsStringSync(), replaced);
    });

    test('an unparseable replacement is not ours and is left alone', () async {
      final rig = await ShellRig.create();

      final code = await buildWithLockChange(
        rig,
        (_) => writeLock(rig, 'garbage'),
      );
      expectLost(rig, code);
      expect(File(rig.lockPath).readAsStringSync(), 'garbage');
    });

    test('a deleted lock counts as lost and is not recreated', () async {
      final rig = await ShellRig.create();

      final code = await buildWithLockChange(
        rig,
        (_) => File(rig.lockPath).deleteSync(),
        heartbeat: const Duration(milliseconds: 5),
        pause: const Duration(milliseconds: 200),
      );
      expectLost(rig, code);
      expect(File(rig.lockPath).existsSync(), isFalse,
          reason: 'the heartbeat must not resurrect a lock');
    });

    test('a deleted lock between heartbeats is caught at the end', () async {
      final rig = await ShellRig.create();

      final code = await buildWithLockChange(
        rig,
        (_) => File(rig.lockPath).deleteSync(),
        heartbeat: hourly,
        pause: Duration.zero,
      );
      expectLost(rig, code);
      expect(File(rig.lockPath).existsSync(), isFalse);
    });

    test(
        'someone else bumping heartbeatAt does not make it foreign (same '
        'pid and startedAt)', () async {
      final rig = await ShellRig.create();

      final code = await buildWithLockChange(rig, (mine) {
        writeLock(
          rig,
          lockJson(
            pid: mine['pid']! as int,
            startedAt: DateTime.parse(mine['startedAt']! as String),
            heartbeatAt: later,
          ),
        );
      });
      expect(code, 0);
      expect(rig.stampExists, isTrue);
      expect(File(rig.lockPath).existsSync(), isFalse,
          reason: 'our lock is released normally');
    });

    test('a failed build with a foreign lock: exit 1, the lock survives',
        () async {
      final rig = await ShellRig.create();
      rig.buildExit = 1;
      final foreign = lockJson(pid: 999999, startedAt: later);

      final code = await buildWithLockChange(
        rig,
        (_) => writeLock(rig, foreign),
      );
      expect(code, 1);
      expect(rig.stampExists, isFalse);
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('a thrown build error with a foreign lock leaves the lock alone',
        () async {
      final rig = await ShellRig.create();
      rig.writeApk = false;
      final foreign = lockJson(pid: 999999, startedAt: later);

      final code = await buildWithLockChange(
        rig,
        (_) => writeLock(rig, foreign),
      );
      expect(code, 1);
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('a lost build is not cached: the next run builds again', () async {
      final rig = await ShellRig.create();
      final foreign = lockJson(pid: 999999, startedAt: later);

      final first = await buildWithLockChange(
        rig,
        (_) => writeLock(rig, foreign),
      );
      expectLost(rig, first);

      // The other holder is gone now.
      File(rig.lockPath).deleteSync();
      rig.whileBuilding = null;
      final second = await rig.goLocked(
        <String>['shell', 'build'],
        lockPollInterval: Duration.zero,
        lockHeartbeatInterval: tick,
      );
      expect(second, 0);
      expect(rig.builds, hasLength(4), reason: 'create+build, twice');
      expect(rig.stampExists, isTrue);
      expect(File(rig.lockPath).existsSync(), isFalse);
    });

    test('an install-triggered build that loses the lock replaces nothing',
        () async {
      final stale = fixture('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(stale) : null,
      );
      final foreign = lockJson(pid: 999999, startedAt: later);
      rig.whileBuilding = () async {
        writeLock(rig, foreign);
        await Future<void>.delayed(wait);
      };
      final dir = await Directory.systemTemp.createTemp('perch_lost_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');

      final code = await rig.goLocked(
        <String>['android', 'install', dir.path],
        lockPollInterval: Duration.zero,
        lockHeartbeatInterval: tick,
        lockTimeout: const Duration(minutes: 1),
      );
      expect(code, 1);
      expect(rig.stampExists, isFalse);
      expect(rig.err.toString().toLowerCase(), contains('lock'));
      // Only the version check ran: no uninstall, install or push.
      expect(rig.runnerArgs, hasLength(1));
      expect(rig.runnerArgs.single, contains('dumpsys'));
      expect(File(rig.lockPath).readAsStringSync(), foreign);
    });

    test('an undisturbed build still completes and releases its lock',
        () async {
      final rig = await ShellRig.create();
      rig.whileBuilding = () => Future<void>.delayed(wait);

      final code = await rig.goLocked(
        <String>['shell', 'build'],
        lockPollInterval: Duration.zero,
        lockHeartbeatInterval: tick,
      );
      expect(code, 0);
      expect(rig.stampExists, isTrue);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(rig.outLines, contains(rig.apkPath));
    });
  });
}
