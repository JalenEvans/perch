import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

import 'project_rig.dart';
import 'shell_rig.dart';

/// A `flutter build apk` process the test drives by hand.
class FakeBuildProcess implements Process {
  FakeBuildProcess({
    this.onExit,
    this.ignoreSigint = false,
    this.holdStreams = false,
  });

  /// Leave stdout/stderr open when the process exits (a grandchild still
  /// holds the pipes).
  final bool holdStreams;

  /// Every signal sent with [kill], in order.
  final List<ProcessSignal> signals = <ProcessSignal>[];

  /// A child that does not react to SIGINT (only SIGKILL stops it).
  final bool ignoreSigint;

  final void Function(int exitCode)? onExit;
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final StreamController<List<int>> _stderr = StreamController<List<int>>();
  final Completer<int> _exit = Completer<int>();
  bool killed = false;
  bool get finished => _exit.isCompleted;

  void stdoutText(String text) => _stdout.add(utf8.encode(text));
  void stderrText(String text) => _stderr.add(utf8.encode(text));

  Future<void> finish(int code) async {
    if (_exit.isCompleted) return;
    onExit?.call(code);
    if (!holdStreams) {
      unawaited(_stdout.close());
      unawaited(_stderr.close());
    }
    _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => _stderr.stream;

  @override
  Future<int> get exitCode => _exit.future;

  @override
  int get pid => 4343;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    signals.add(signal);
    if (signal == ProcessSignal.sigint) {
      if (!ignoreSigint) unawaited(finish(130));
    } else {
      unawaited(finish(-9));
    }
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// The `BuildStarter` seam: starts a fake `flutter build apk`. Pinned:
/// `typedef BuildStarter = Future<Process> Function(String executable,
/// List<String> arguments, {String? workingDirectory,
/// Map<String, String>? environment})`, passed to `run(buildStarter:)`.
/// `perch prepare` streams only `flutter build apk` through it; `create` and
/// `pub get` still go through the captured `BuildRunner`.
class StreamingBuild {
  StreamingBuild(
    this.rig, {
    this.autoExit,
    this.script = const <String>[],
    this.ignoreSigint = false,
    this.holdStreams = false,
  });

  final bool ignoreSigint;
  final bool holdStreams;

  final ShellRig rig;

  /// When set, each started build prints [script] to stdout and exits with
  /// this code on its own; otherwise the test drives the process.
  final int? autoExit;
  final List<String> script;

  final List<Call> starts = <Call>[];
  final List<FakeBuildProcess> processes = <FakeBuildProcess>[];
  bool throwOnStart = false;
  bool writeApk = true;

  /// The lock file and the stamp, as they were when the build started.
  String? lockAtStart;
  bool? stampAtStart;

  BuildStarter get starter => (
        String executable,
        List<String> arguments, {
        String? workingDirectory,
        Map<String, String>? environment,
      }) async {
        starts.add(
          Call(
            executable,
            arguments,
            workingDirectory: workingDirectory,
            environment: environment,
          ),
        );
        if (throwOnStart) {
          throw ProcessException(executable, arguments, 'cannot run', 2);
        }
        final lock = File(rig.lockPath);
        lockAtStart = lock.existsSync() ? lock.readAsStringSync() : null;
        final cwd = workingDirectory ?? rig.buildDir;
        stampAtStart = File('$cwd/.perch-complete').existsSync();
        final process = FakeBuildProcess(
          ignoreSigint: ignoreSigint,
          holdStreams: holdStreams,
          onExit: (code) {
            if (code != 0 || !writeApk) return;
            final at = arguments.indexOf('--flavor');
            final flavor = at == -1 ? null : arguments[at + 1];
            final name =
                flavor == null ? 'app-debug.apk' : 'app-$flavor-debug.apk';
            File('$cwd/build/app/outputs/flutter-apk/$name')
              ..createSync(recursive: true)
              ..writeAsStringSync('apk');
          },
        );
        processes.add(process);
        final exitWith = autoExit;
        if (exitWith != null) {
          scheduleMicrotask(() async {
            for (final line in script) {
              process.stdoutText('$line\n');
            }
            await Future<void>.delayed(Duration.zero);
            await process.finish(exitWith);
          });
        }
        return process;
      };
}

extension PrepareRigGo on ShellRig {
  Future<int> goPrepare(
    List<String> args, {
    required String projectDir,
    required StreamingBuild build,
    Future<void>? terminate,
    Duration? cancelGracePeriod,
    Duration? outputDrainTimeout,
    String operatingSystem = 'macos',
    DateTime Function()? clock,
    Duration? lockTimeout,
    Map<String, String>? env,
    Map<String, String>? loaderTemplate = testLoader,
  }) {
    return run(
      args,
      runner: runnerFn,
      buildRunner: buildRunnerFn,
      buildStarter: build.starter,
      out: out,
      err: err,
      operatingSystem: operatingSystem,
      environment: env ?? environment(),
      cacheRoot: cacheRoot,
      shellTemplate: shellTemplate,
      projectDir: projectDir,
      loaderTemplate: loaderTemplate,
      lockPollInterval: const Duration(milliseconds: 1),
      lockTimeout: lockTimeout,
      listDir: noDirectories,
      fileExists: noFiles,
      clock: clock,
      terminate: terminate,
      cancelGracePeriod: cancelGracePeriod,
      outputDrainTimeout: outputDrainTimeout,
    ).timeout(const Duration(seconds: 20));
  }
}

/// Waits (1 ms steps, 10 s deadline: a Windows runner is slow) for [condition].
Future<void> eventually(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      throw StateError('condition was never met within 10s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}
