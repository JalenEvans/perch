import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

class Call {
  Call(this.executable, this.arguments);
  final String executable;
  final List<String> arguments;
}

class Harness {
  Harness({this.operatingSystem = 'macos', required this.behavior});

  final String operatingSystem;
  final Future<ProcessResult> Function(String, List<String>) behavior;
  final List<Call> calls = <Call>[];
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  ProcessRunner get _runner => (String executable, List<String> arguments) {
        calls.add(Call(executable, arguments));
        return behavior(executable, arguments);
      };

  /// A home of its own: `perch doctor` reads `~/.perch/serve.json`, setup
  /// writes `~/.perch/projects.json`; never the user's real ones.
  late final Directory home = () {
    final dir = Directory.systemTemp.createTempSync('perch_cli_home_');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }();

  Future<int> runCli(List<String> args) {
    return run(
      args,
      runner: _runner,
      out: out,
      err: err,
      operatingSystem: operatingSystem,
      environment: <String, String>{
        ...Platform.environment, // home-ok: HOME replaced below
        'HOME': home.path,
        'USERPROFILE': home.path,
      },
    );
  }
}

Future<ProcessResult> neverCalled(String executable, List<String> arguments) {
  fail('runner must not be called, got: $executable $arguments');
}

Future<ProcessResult> Function(String, List<String>) respondWith(
  int exitCode,
  String stdout, [
  String stderr = '',
]) {
  return (String executable, List<String> arguments) async =>
      ProcessResult(0, exitCode, stdout, stderr);
}

Harness harness({
  String operatingSystem = 'macos',
  Future<ProcessResult> Function(String, List<String>)? behavior,
}) {
  return Harness(
    operatingSystem: operatingSystem,
    behavior: behavior ?? neverCalled,
  );
}

void main() {
  group('--version', () {
    test('prints the version and exits 0', () async {
      final h = harness();
      final code = await h.runCli(<String>['--version']);
      expect(code, 0);
      expect(h.out.toString(), contains(perchVersion));
      expect(h.calls, isEmpty);
    });
  });

  group('help', () {
    for (final args in <List<String>>[
      <String>['--help'],
      <String>[],
    ]) {
      test('args $args print usage mentioning doctor and exit 0', () async {
        final h = harness();
        final code = await h.runCli(args);
        expect(code, 0);
        expect(h.out.toString(), contains('doctor'));
        expect(h.calls, isEmpty);
      });
    }
  });

  group('usage errors', () {
    for (final args in <List<String>>[
      <String>['frobnicate'],
      <String>['--frobnicate'],
    ]) {
      test('args $args exit 64 with output on err', () async {
        final h = harness();
        final code = await h.runCli(args);
        expect(code, 64);
        expect(h.err.toString(), isNotEmpty);
        expect(h.calls, isEmpty);
      });
    }
  });
}
