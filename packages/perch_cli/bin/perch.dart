import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

Future<void> main(List<String> arguments) async {
  // Only the long-running commands handle SIGINT/SIGTERM themselves (to kill
  // logcat or the streamed build, or remove the forward). Everything else
  // keeps the default signal behavior, so Ctrl-C and the Flutter tool's
  // SIGTERM still kill it.
  final signals = <StreamSubscription<ProcessSignal>>[];
  Completer<void>? terminate;
  if (isLongRunningCommand(arguments)) {
    final completer = terminate = Completer<void>();
    void onSignal(ProcessSignal _) {
      if (!completer.isCompleted) {
        // The first signal asks for a clean stop (the lock released, the
        // build stopped).
        completer.complete();
      } else {
        // A second one means "now": don't wait for the cleanup.
        exit(130);
      }
    }

    signals.add(ProcessSignal.sigint.watch().listen(onSignal));
    // SIGTERM can't be watched on Windows.
    if (!Platform.isWindows) {
      signals.add(ProcessSignal.sigterm.watch().listen(onSignal));
    }
  }

  try {
    exitCode = await run(
      arguments,
      runner: (String executable, List<String> args) => Process.run(
        executable,
        args,
        runInShell: _needsShell(executable),
      ),
      starter: (String executable, List<String> args) => Process.start(
        executable,
        args,
        runInShell: _needsShell(executable),
      ),
      buildRunner: (
        String executable,
        List<String> args, {
        String? workingDirectory,
        Map<String, String>? environment,
      }) =>
          Process.run(
        executable,
        args,
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell: _needsShell(executable),
      ),
      // `perch prepare` streams its Gradle build live.
      buildStarter: (
        String executable,
        List<String> args, {
        String? workingDirectory,
        Map<String, String>? environment,
      }) =>
          Process.start(
        executable,
        args,
        workingDirectory: workingDirectory,
        environment: environment,
        runInShell: _needsShell(executable),
      ),
      out: stdout,
      err: stderr,
      operatingSystem: Platform.operatingSystem,
      environment: Platform.environment,
      terminate: terminate?.future,
      resolvedExecutable: Platform.resolvedExecutable,
      readFile: (String path) {
        try {
          final file = File(path);
          return file.existsSync() ? file.readAsStringSync() : null;
        } on FileSystemException {
          return null;
        }
      },
      fileExists: (String path) =>
          FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound,
    );
  } finally {
    // Stop watching signals so the VM can exit, and flush buffered output.
    for (final subscription in signals) {
      await subscription.cancel();
    }
    await stdout.flush();
    await stderr.flush();
  }
  // Exit now rather than when the event loop drains: a child that outlived
  // its use (e.g. a `perch doctor` command that timed out) or any other
  // lingering process handle must not keep perch running.
  exit(exitCode);
}

/// On Windows `flutter` is `flutter.bat`, which only runs through the shell
/// (both bare `flutter` and an SDK's `...\bin\flutter.bat`). Other tools
/// (adb.exe) run directly, never via cmd.exe.
bool _needsShell(String executable) =>
    Platform.isWindows &&
    (executable == 'flutter' ||
        executable.toLowerCase().endsWith('flutter.bat'));
