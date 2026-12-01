import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

Future<void> main(List<String> arguments) async {
  // Only the long-running commands handle SIGINT/SIGTERM themselves (to kill
  // logcat or remove the forward). Everything else keeps the default signal
  // behavior, so Ctrl-C and the Flutter tool's SIGTERM still kill it.
  final signals = <StreamSubscription<ProcessSignal>>[];
  Completer<void>? terminate;
  if (_isLongRunning(arguments)) {
    final completer = terminate = Completer<void>();
    void onSignal(ProcessSignal _) {
      if (!completer.isCompleted) completer.complete();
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
      out: stdout,
      err: stderr,
      operatingSystem: Platform.operatingSystem,
      terminate: terminate?.future,
    );
  } finally {
    // Stop watching signals so the VM can exit, and flush buffered output.
    for (final subscription in signals) {
      await subscription.cancel();
    }
    await stdout.flush();
    await stderr.flush();
  }
}

/// On Windows `flutter` is `flutter.bat`, which only resolves through the
/// shell. Other tools (adb.exe) run directly, never via cmd.exe.
bool _needsShell(String executable) =>
    Platform.isWindows && executable == 'flutter';

/// Whether [args] is `android [--serial <id>] run|forward ...`.
bool _isLongRunning(List<String> args) {
  final android = args.indexOf('android');
  if (android == -1) return false;
  var i = android + 1;
  while (i < args.length) {
    final arg = args[i];
    if (arg == '--serial') {
      i += 2; // skip the option and its value
    } else if (arg.startsWith('--serial=')) {
      i += 1;
    } else {
      return arg == 'run' || arg == 'forward';
    }
  }
  return false;
}
