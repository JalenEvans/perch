import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';
import 'support/shell_rig_host.dart';

/// T-708: the lock's heartbeat does not give up at the first failed write.
/// On Windows a write can fail for a moment (another process is reading the
/// file); one failure must not make the lock look dead and let a second perch
/// take it over.
///
/// Seam: `run(lockWriter: void Function(String path, String content))`, the
/// function that rewrites the lock for a heartbeat (default
/// `File(path).writeAsStringSync(content, flush: true)`; the first write that
/// takes the lock does not use it). Per heartbeat: a [FileSystemException]
/// from it is retried at once, up to 3 tries in all. A heartbeat whose 3 tries
/// all fail gives up for good: the heartbeat stops and the writer is never
/// called again (the lock is not lost, it just goes stale as before). Every
/// heartbeat starts with a fresh budget of 3.
const Duration beat = Duration(milliseconds: 20);
const Duration building = Duration(milliseconds: 400);

class Writer {
  Writer(this.fails);

  /// Which calls fail (1-based call number -> fails?).
  final bool Function(int call) fails;
  final List<bool> outcomes = <bool>[];

  int get calls => outcomes.length;

  void call(String path, String content) {
    final failing = fails(outcomes.length + 1);
    outcomes.add(!failing);
    if (failing) {
      throw FileSystemException('The process cannot access the file', path);
    }
    File(path).writeAsStringSync(content, flush: true);
  }
}

DateTime heartbeatOf(String? lock) => DateTime.parse(
    (jsonDecode(lock!) as Map<String, Object?>)['heartbeatAt']! as String);

Future<(int, ShellRig, Writer)> buildWith(Writer writer) async {
  final rig = await ShellRig.create();
  rig.whileBuilding = () => Future<void>.delayed(building);
  final code = await rig.goHost(
    <String>['shell', 'build'],
    lockHeartbeatInterval: beat,
    lockWriter: writer.call,
  );
  return (code, rig, writer);
}

void main() {
  group('a failed heartbeat write is retried', () {
    test('one failure, then it works: 2 tries for that heartbeat', () async {
      final (code, rig, writer) = await buildWith(Writer((n) => n == 1));
      expect(code, 0, reason: rig.err.toString());
      expect(writer.outcomes.take(3), <bool>[false, true, true],
          reason: 'fail, retry works, the next heartbeat works at once');
    });

    test('two failures, then it works: the third try is the one', () async {
      final (code, rig, writer) = await buildWith(Writer((n) => n <= 2));
      expect(code, 0, reason: rig.err.toString());
      expect(writer.outcomes.take(3), <bool>[false, false, true]);
      expect(writer.calls, greaterThan(3),
          reason: 'the heartbeat went on after the retries');
      expect(
        heartbeatOf(rig.lockAtBuildEnd)
            .isAfter(heartbeatOf(rig.lockAtBuildStart)),
        isTrue,
        reason: 'heartbeatAt was rewritten',
      );
    });

    test('every heartbeat has a budget of 3 of its own', () async {
      // fail, fail, ok, fail, fail, ok, ...
      final (code, rig, writer) = await buildWith(Writer((n) => n % 3 != 0));
      expect(code, 0, reason: rig.err.toString());
      expect(writer.calls, greaterThanOrEqualTo(9),
          reason: 'it kept beating through repeated failures');
      for (var i = 0; i + 2 < writer.outcomes.length; i += 3) {
        expect(writer.outcomes.sublist(i, i + 3), <bool>[false, false, true]);
      }
    });

    test('no failure: one write per heartbeat, no extra tries', () async {
      final (code, rig, writer) = await buildWith(Writer((n) => false));
      expect(code, 0, reason: rig.err.toString());
      expect(writer.calls, greaterThanOrEqualTo(3));
      expect(writer.outcomes.every((ok) => ok), isTrue);
    });
  });

  group('3 failed tries in a row: give up', () {
    test('exactly 3 writes, then the writer is never called again', () async {
      final (code, rig, writer) = await buildWith(Writer((n) => true));
      expect(code, 0, reason: rig.err.toString());
      expect(writer.calls, 3,
          reason: 'one heartbeat, 3 tries, then no more heartbeats');
    });

    test('the lock is still ours: the build completes with its stamp',
        () async {
      final (code, rig, _) = await buildWith(Writer((n) => true));
      expect(code, 0);
      expect(rig.stampExists, isTrue);
      expect(File(rig.lockPath).existsSync(), isFalse,
          reason: 'released at the end, as usual');
    });

    test('heartbeatAt was never rewritten', () async {
      final (_, rig, _) = await buildWith(Writer((n) => true));
      expect(
        heartbeatOf(rig.lockAtBuildEnd),
        heartbeatOf(rig.lockAtBuildStart),
      );
    });

    test('two failures then a good write is not giving up', () async {
      final (_, rig, writer) = await buildWith(Writer((n) => n <= 2));
      expect(rig.stampExists, isTrue);
      expect(writer.calls, greaterThan(3));
    });
  });
}
