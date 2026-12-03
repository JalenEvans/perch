import 'dart:async';
import 'dart:io';

import 'package:test/test.dart';

import 'support/prepare_rig.dart';
import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// Cancelling a streamed build (T-704, T-705).
///
/// On `operatingSystem: 'windows'` there is no SIGINT, and killing the direct
/// `flutter.bat` child would leave Gradle running. So the build is stopped at
/// once with `taskkill /PID <pid> /T /F`, run through the injected `runner`
/// (the process's own `pid`), with no grace period and no SIGINT/SIGKILL:
/// - exit 130, the lock released, no stamp;
/// - taskkill exit 128 (the process is already gone) is ignored;
/// - taskkill that cannot be started (ProcessException) falls back to
///   `process.kill()` (any signal but SIGINT), and still exits 130;
/// - macOS and Linux keep SIGINT, then SIGKILL after the grace period, and
///   never run taskkill.
const List<String> taskkillArgs = <String>['/PID', '4343', '/T', '/F'];

final Map<String, List<String>> commands = <String, List<String>>{
  'shell build': <String>['shell', 'build', '--shell', 'generic'],
  'prepare': <String>['prepare', '--shell', 'generic'],
};

class Outcome {
  Outcome(this.code, this.rig, this.build, this.elapsed);
  final int code;
  final ShellRig rig;
  final StreamingBuild build;
  final Duration elapsed;

  List<Call> get taskkills =>
      rig.calls.where((c) => c.executable == 'taskkill').toList();
  FakeBuildProcess get process => build.processes.single;
}

/// Starts a build on [os], requests termination while it runs, and returns
/// what happened. [onTaskkill] stands for the real taskkill: by default it
/// ends the fake process and succeeds.
Future<Outcome> cancelOn(
  String os,
  List<String> args, {
  ProcessResult? Function(Call call, StreamingBuild build)? onTaskkill,
  Duration grace = const Duration(seconds: 5),
  bool ignoreSigint = false,
}) async {
  late StreamingBuild build;
  final rig = await ShellRig.create(
    handler: (call) {
      if (call.executable != 'taskkill') return null;
      final custom = onTaskkill?.call(call, build);
      if (custom != null) return custom;
      unawaited(build.processes.single.finish(1));
      return ProcessResult(
          0, 0, 'SUCCESS: The process has been terminated.', '');
    },
  );
  build = StreamingBuild(rig, ignoreSigint: ignoreSigint);
  final stop = Completer<void>();
  final watch = Stopwatch()..start();
  final done = rig.goPrepare(
    args,
    projectDir: makeProject().path,
    build: build,
    terminate: stop.future,
    cancelGracePeriod: grace,
    operatingSystem: os,
  );
  await eventually(() => build.processes.isNotEmpty);
  stop.complete();
  final code = await done;
  return Outcome(code, rig, build, watch.elapsed);
}

void main() {
  group('windows: taskkill the tree, at once', () {
    commands.forEach((name, args) {
      test('$name: one `taskkill /PID <pid> /T /F`, no signal, 130', () async {
        final o = await cancelOn('windows', args);

        expect(o.code, 130);
        expect(o.taskkills, hasLength(1));
        expect(o.taskkills.single.arguments, taskkillArgs);
        expect(o.process.signals, isEmpty,
            reason: 'no SIGINT (Windows has none), no SIGKILL');
        expect(File(o.rig.lockPath).existsSync(), isFalse);
        expect(o.rig.stampExists, isFalse);
        expect(o.rig.err.toString(), contains('Cancelled'));
      });
    });

    test('there is no grace period: it does not wait for one', () async {
      final o = await cancelOn(
        'windows',
        commands['prepare']!,
        grace: const Duration(seconds: 5),
      );
      expect(o.code, 130);
      expect(o.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('the pid is the started process\'s own', () async {
      final o = await cancelOn('windows', commands['prepare']!);
      expect(o.process.pid, 4343);
      expect(o.taskkills.single.arguments[1], '${o.process.pid}');
    });

    test('taskkill exit 128 (already gone) is ignored', () async {
      final o = await cancelOn(
        'windows',
        commands['prepare']!,
        onTaskkill: (call, build) {
          unawaited(build.processes.single.finish(1));
          return ProcessResult(
            0,
            128,
            '',
            'ERROR: The process "4343" not found.',
          );
        },
      );
      expect(o.code, 130);
      expect(o.taskkills, hasLength(1));
      expect(o.process.signals, isEmpty);
      expect(o.rig.err.toString(), contains('Cancelled'));
      expect(o.rig.err.toString(), isNot(contains('taskkill')),
          reason: 'not a failure the user needs to hear about');
      expect(File(o.rig.lockPath).existsSync(), isFalse);
      expect(o.rig.stampExists, isFalse);
    });

    test('taskkill that cannot run falls back to process.kill()', () async {
      final o = await cancelOn(
        'windows',
        commands['prepare']!,
        onTaskkill: (call, build) =>
            throw ProcessException('taskkill', call.arguments, 'not found', 2),
      );
      expect(o.code, 130);
      expect(o.process.signals, hasLength(1));
      expect(o.process.signals.single, isNot(ProcessSignal.sigint));
      expect(o.process.finished, isTrue);
      expect(File(o.rig.lockPath).existsSync(), isFalse);
      expect(o.rig.stampExists, isFalse);
    });

    test('a build that already finished is not killed', () async {
      late StreamingBuild build;
      final rig = await ShellRig.create();
      build = StreamingBuild(rig, autoExit: 0);
      final stop = Completer<void>();
      final code = await rig.goPrepare(
        commands['prepare']!,
        projectDir: makeProject().path,
        build: build,
        terminate: stop.future,
        operatingSystem: 'windows',
      );
      stop.complete();
      expect(code, 0);
      expect(rig.calls.where((c) => c.executable == 'taskkill'), isEmpty);
      expect(build.processes.single.signals, isEmpty);
    });

    test('the streamed build runs flutter.bat of the SDK', () async {
      final o = await cancelOn('windows', commands['prepare']!);
      expect(o.build.starts.single.executable,
          '${o.rig.sdkRoot}\\bin\\flutter.bat');
    });
  });

  group('macOS and Linux keep SIGINT then SIGKILL', () {
    for (final os in <String>['macos', 'linux']) {
      test('$os: SIGINT first, no taskkill', () async {
        final o = await cancelOn(os, commands['prepare']!);
        expect(o.code, 130);
        expect(o.taskkills, isEmpty);
        expect(o.process.signals, <ProcessSignal>[ProcessSignal.sigint]);
      });

      test('$os: SIGKILL after the grace period, no taskkill', () async {
        final o = await cancelOn(
          os,
          commands['prepare']!,
          ignoreSigint: true,
          grace: const Duration(milliseconds: 80),
        );
        expect(o.code, 130);
        expect(o.taskkills, isEmpty);
        expect(o.process.signals, <ProcessSignal>[
          ProcessSignal.sigint,
          ProcessSignal.sigkill,
        ]);
      });
    }
  });
}
