import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

Future<void> main(List<String> arguments) async {
  // On Windows `flutter` and `adb` wrappers (flutter.bat) only resolve
  // through the shell.
  final inShell = Platform.isWindows;

  final signals = <StreamSubscription<ProcessSignal>>[];
  final terminate = Completer<void>();
  void onSignal(ProcessSignal _) {
    if (!terminate.isCompleted) terminate.complete();
  }

  signals.add(ProcessSignal.sigint.watch().listen(onSignal));
  // SIGTERM can't be watched on Windows.
  if (!Platform.isWindows) {
    signals.add(ProcessSignal.sigterm.watch().listen(onSignal));
  }

  try {
    exitCode = await run(
      arguments,
      runner: (String executable, List<String> args) =>
          Process.run(executable, args, runInShell: inShell),
      starter: (String executable, List<String> args) =>
          Process.start(executable, args, runInShell: inShell),
      out: stdout,
      err: stderr,
      operatingSystem: Platform.operatingSystem,
      terminate: terminate.future,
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
