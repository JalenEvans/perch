/// Command-line tool for Perch.
library perch_cli;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';

/// Runs [executable] with [arguments] and returns its result.
///
/// Injected into [run] so tests can fake child processes.
typedef ProcessRunner = Future<ProcessResult> Function(
  String executable,
  List<String> arguments,
);

/// The version of the `perch` CLI.
const String perchVersion = '0.1.0';

const int _exitOk = 0;
const int _exitProblem = 1;
const int _exitUsage = 64;

/// Runs the `perch` CLI with [args] and returns the process exit code.
///
/// Returns 0 on success, 64 on a usage error and 1 when `doctor` finds a
/// problem. Never calls `exit()`; all output goes to [out] and [err].
Future<int> run(
  List<String> args, {
  required ProcessRunner runner,
  required StringSink out,
  required StringSink err,
  required String operatingSystem,
}) async {
  final parser = ArgParser()
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Show this help.')
    ..addFlag('version', negatable: false, help: 'Print the perch version.')
    ..addCommand('doctor');

  final ArgResults results;
  try {
    results = parser.parse(args);
  } on FormatException catch (e) {
    return _usageError(err, parser, e.message);
  }

  if (results['help'] as bool) {
    out.writeln(_usage(parser));
    return _exitOk;
  }
  if (results['version'] as bool) {
    out.writeln('perch $perchVersion');
    return _exitOk;
  }

  final command = results.command;
  if (command == null) {
    if (results.rest.isNotEmpty) {
      return _usageError(
        err,
        parser,
        'Could not find a command named "${results.rest.first}".',
      );
    }
    out.writeln(_usage(parser));
    return _exitOk;
  }

  // `doctor` is the only command today.
  if (command.rest.isNotEmpty) {
    return _usageError(
      err,
      parser,
      'The doctor command takes no arguments, got "${command.rest.join(' ')}".',
    );
  }
  return _doctor(runner: runner, out: out, err: err, os: operatingSystem);
}

int _usageError(StringSink err, ArgParser parser, String message) {
  err
    ..writeln(message)
    ..writeln()
    ..writeln(_usage(parser));
  return _exitUsage;
}

String _usage(ArgParser parser) => '''
Perch: wireless dev client for Flutter.

Usage: perch <command> [options]

Commands:
  doctor    Check that the host environment is ready for Perch.

Options:
${parser.usage}''';

Future<int> _doctor({
  required ProcessRunner runner,
  required StringSink out,
  required StringSink err,
  required String os,
}) async {
  out.writeln('Host OS: $os');

  final ProcessResult result;
  try {
    result = await runner('flutter', <String>['--version', '--machine']);
  } on ProcessException catch (e) {
    err.writeln(
      'Could not run flutter: ${e.message}. '
      'Make sure the Flutter SDK is installed and on your PATH.',
    );
    return _exitProblem;
  }

  if (result.exitCode != 0) {
    err.writeln(
      '`flutter --version --machine` failed with exit code ${result.exitCode}.',
    );
    final stderrText = '${result.stderr}'.trim();
    if (stderrText.isNotEmpty) err.writeln(stderrText);
    return _exitProblem;
  }

  final version = _parseFrameworkVersion(result.stdout);
  if (version == null) {
    err.writeln(
      'Could not read frameworkVersion from `flutter --version --machine` '
      'output.',
    );
    return _exitProblem;
  }

  out.writeln('Flutter: $version');
  return _exitOk;
}

/// Returns the `frameworkVersion` string from [stdout], or null if [stdout]
/// does not contain a JSON object with a string `frameworkVersion`.
///
/// Flutter can print non-JSON text around the object (for example a
/// "Waiting for another flutter command to release the startup lock..."
/// preamble), so only the span from the first `{` to the last `}` is decoded.
String? _parseFrameworkVersion(Object? stdout) {
  if (stdout is! String) return null;
  final start = stdout.indexOf('{');
  final end = stdout.lastIndexOf('}');
  if (start == -1 || end < start) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(stdout.substring(start, end + 1));
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final version = decoded['frameworkVersion'];
  return version is String ? version : null;
}
