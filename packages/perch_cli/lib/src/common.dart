import 'dart:io';

/// Runs [executable] with [arguments] to completion and returns its result.
///
/// Injected into `run` so tests can fake child processes.
typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// Starts a long-running [executable] with [arguments].
///
/// Injected into `run` so tests can fake streaming child processes.
typedef ProcessStarter = Future<Process> Function(
  String executable,
  List<String> arguments,
);

/// Success.
const int exitOk = 0;

/// A runtime problem (missing tool, failed command, no device, ...).
const int exitProblem = 1;

/// Bad command-line usage.
const int exitUsage = 64;

/// Stopped by a termination signal (128 + SIGINT).
const int exitCancelled = 130;

/// Runs [executable] through [runner] and returns the result if it exited 0.
///
/// Otherwise writes a clear message to [err] and returns null. Never throws
/// for a missing executable.
Future<ProcessResult?> runChecked(
  ProcessRunner runner,
  StringSink err,
  String executable,
  List<String> arguments,
) async {
  final command = '$executable ${arguments.join(' ')}';
  final ProcessResult result;
  try {
    result = await runner(executable, arguments);
  } on ProcessException catch (e) {
    err.writeln(
      'Could not run $executable: ${e.message}. '
      'Make sure $executable is installed and on your PATH.',
    );
    return null;
  }
  if (result.exitCode != 0) {
    err.writeln('`$command` failed with exit code ${result.exitCode}.');
    final stderrText = '${result.stderr}'.trim();
    if (stderrText.isNotEmpty) err.writeln(stderrText);
    return null;
  }
  return result;
}
