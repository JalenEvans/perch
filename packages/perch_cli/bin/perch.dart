import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await run(
    arguments,
    // On Windows `flutter` is `flutter.bat`, which Process.run only resolves
    // through the shell.
    runner: (String executable, List<String> args) =>
        Process.run(executable, args, runInShell: Platform.isWindows),
    out: stdout,
    err: stderr,
    operatingSystem: Platform.operatingSystem,
  );
}
