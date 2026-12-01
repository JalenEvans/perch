import 'dart:convert';
import 'dart:io';

import 'common.dart';

/// Runs `perch doctor`: reports the host OS and the Flutter SDK version.
Future<int> runDoctor({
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
    return exitProblem;
  }

  if (result.exitCode != 0) {
    err.writeln(
      '`flutter --version --machine` failed with exit code ${result.exitCode}.',
    );
    final stderrText = '${result.stderr}'.trim();
    if (stderrText.isNotEmpty) err.writeln(stderrText);
    return exitProblem;
  }

  final version = _parseFrameworkVersion(result.stdout);
  if (version == null) {
    err.writeln(
      'Could not read frameworkVersion from `flutter --version --machine` '
      'output.',
    );
    return exitProblem;
  }

  out.writeln('Flutter: $version');
  return exitOk;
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
