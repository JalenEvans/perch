@TestOn('windows')
library;

import 'dart:async';
import 'dart:io';

import 'package:perch_cli/src/process_launch.dart';
import 'package:test/test.dart';

/// T-715: a real process tree on a real Windows host (CI `windows-latest`).
/// `cmd /c ping ...` is a child (cmd) with a child of its own (ping). The
/// production starter starts it, the production killer must stop both.
/// Skipped everywhere else.
Future<Set<int>> pingPids() async {
  final result = await Process.run('tasklist', <String>[
    '/FI',
    'IMAGENAME eq PING.EXE',
    '/FO',
    'CSV',
    '/NH',
  ]);
  final pids = <int>{};
  for (final line in '${result.stdout}'.split('\n')) {
    final fields = line.trim().split('","');
    if (fields.length < 2 || !fields.first.toLowerCase().contains('ping.exe')) {
      continue;
    }
    final pid = int.tryParse(fields[1].replaceAll('"', ''));
    if (pid != null) pids.add(pid);
  }
  return pids;
}

Future<T> eventually<T>(
  Future<T?> Function() probe, {
  Duration within = const Duration(seconds: 5),
  String what = 'condition',
}) async {
  final deadline = DateTime.now().add(within);
  while (true) {
    final value = await probe();
    if (value != null) return value;
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('$what was not met within $within');
    }
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

void main() {
  test(
    'killProcessTree stops cmd and the ping it started, within 5 s',
    () async {
      final before = await pingPids();
      final process = await startProcess(
        'cmd',
        <String>['/c', 'ping -n 60 127.0.0.1 >nul'],
      );
      addTearDown(() async {
        process.kill();
        for (final pid in (await pingPids()).difference(before)) {
          await Process.run('taskkill', <String>['/PID', '$pid', '/F']);
        }
      });

      final ours = await eventually<Set<int>>(
        () async {
          final started = (await pingPids()).difference(before);
          return started.isEmpty ? null : started;
        },
        what: 'the ping child',
      );

      final watch = Stopwatch()..start();
      await killProcessTree(
        process,
        operatingSystem: Platform.operatingSystem,
        runner: (String executable, List<String> arguments) =>
            Process.run(executable, arguments),
      );
      await process.exitCode.timeout(const Duration(seconds: 5));
      await eventually<bool>(
        () async => (await pingPids()).intersection(ours).isEmpty ? true : null,
        what: 'the ping child to be gone',
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    },
    timeout: const Timeout(Duration(seconds: 30)),
  );
}
