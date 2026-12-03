import 'dart:io';

import 'common.dart';

/// Whether [executable] must be started through the shell
/// (`runInShell: true`) on [os]: only on Windows, for Flutter's batch
/// launcher (`flutter`, `flutter.bat` or any path to either, any case),
/// which only runs through cmd.exe. Other tools (adb.exe, taskkill, ...) run
/// directly, and nothing needs the shell on other systems.
bool needsShell(String executable, String os) {
  if (os != 'windows') return false;
  final name = executable.split(RegExp(r'[/\\]')).last.toLowerCase();
  return name == 'flutter' || name == 'flutter.bat';
}

/// Starts [executable] like [Process.start], through the shell only when
/// [needsShell] says so for this host.
Future<Process> startProcess(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
  Map<String, String>? environment,
}) =>
    Process.start(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
      runInShell: needsShell(executable, Platform.operatingSystem),
    );

/// Stops [process] and everything it started, at once.
///
/// On Windows, killing the direct child (e.g. the cmd.exe running
/// flutter.bat) would leave its children (Gradle) running, so the whole tree
/// goes with one `taskkill /PID <pid> /T /F` through [runner]. Its exit 128
/// (the process is already gone) is fine; any other failure, or taskkill not
/// running at all, falls back to [Process.kill]. Elsewhere it is
/// [Process.kill] (SIGTERM). Never SIGINT. Does not wait for the exit.
Future<void> killProcessTree(
  Process process, {
  required String operatingSystem,
  required ProcessRunner runner,
}) async {
  if (operatingSystem != 'windows') {
    process.kill();
    return;
  }
  try {
    final result = await runner(
      'taskkill',
      <String>['/PID', '${process.pid}', '/T', '/F'],
    );
    if (result.exitCode == 0 || result.exitCode == 128) return;
  } on ProcessException {
    // taskkill isn't there: fall back below.
  }
  process.kill();
}
