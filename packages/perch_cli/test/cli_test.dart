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

  Future<int> runCli(List<String> args) {
    return run(
      args,
      runner: _runner,
      out: out,
      err: err,
      operatingSystem: operatingSystem,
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

void expectFlutterVersionCall(Harness h) {
  expect(h.calls, hasLength(1));
  expect(h.calls.single.executable, 'flutter');
  expect(h.calls.single.arguments, <String>['--version', '--machine']);
}

void main() {
  test('perchVersion is 0.1.0', () {
    expect(perchVersion, '0.1.0');
  });

  group('C1 --version', () {
    test('prints the version and exits 0', () async {
      final h = harness();
      final code = await h.runCli(<String>['--version']);
      expect(code, 0);
      expect(h.out.toString(), contains(perchVersion));
      expect(h.calls, isEmpty);
    });
  });

  group('C2 help', () {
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

  group('C3 usage errors', () {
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

  group('doctor', () {
    const okJson = '{"frameworkVersion":"3.50.0","channel":"stable"}';

    test('C4 success reports the flutter version and exits 0', () async {
      final h = harness(behavior: respondWith(0, okJson));
      final code = await h.runCli(<String>['doctor']);
      expect(code, 0);
      expect(h.out.toString(), contains('3.50.0'));
      expectFlutterVersionCall(h);
    });

    test('C5 ProcessException reports flutter not found, exit 1', () async {
      final h = harness(
        behavior: (String executable, List<String> arguments) async {
          throw ProcessException(executable, arguments, 'not found', 2);
        },
      );
      final code = await h.runCli(<String>['doctor']);
      expect(code, 1);
      final combined = '${h.out}${h.err}'.toLowerCase();
      expect(combined, contains('flutter'));
      expectFlutterVersionCall(h);
    });

    test('C5 non-zero exit code reports failure, exit 1', () async {
      final h = harness(behavior: respondWith(3, '', 'boom'));
      final code = await h.runCli(<String>['doctor']);
      expect(code, 1);
      expect('${h.out}${h.err}', isNotEmpty);
      expect('${h.out}', isNot(contains('3.50.0')));
      expectFlutterVersionCall(h);
    });

    for (final entry in <String, String>{
      'malformed JSON': 'this is not json',
      'missing frameworkVersion': '{"channel":"stable"}',
      'non-string frameworkVersion': '{"frameworkVersion":3}',
      'JSON that is not an object': '[1,2,3]',
    }.entries) {
      test('C6 ${entry.key} exits 1 without throwing', () async {
        final h = harness(behavior: respondWith(0, entry.value));
        final code = await h.runCli(<String>['doctor']);
        expect(code, 1);
        expect('${h.out}${h.err}', isNotEmpty);
        expectFlutterVersionCall(h);
      });
    }

    test('doctor with an extra argument exits 64, runner not called', () async {
      final h = harness();
      final code = await h.runCli(<String>['doctor', 'extra']);
      expect(code, 64);
      expect(h.err.toString(), isNotEmpty);
      expect(h.calls, isEmpty);
    });

    group('C6b tolerant JSON extraction', () {
      const preamble =
          'Waiting for another flutter command to release the startup '
          'lock...\n';
      const json = '{"frameworkVersion":"3.50.0","channel":"stable"}';

      test('non-JSON preamble before the JSON still succeeds', () async {
        final h = harness(behavior: respondWith(0, '$preamble$json\n'));
        final code = await h.runCli(<String>['doctor']);
        expect(code, 0);
        expect(h.out.toString(), contains('3.50.0'));
        expectFlutterVersionCall(h);
      });

      test('trailing text after the JSON still succeeds', () async {
        final h = harness(
          behavior: respondWith(0, '$json\nSome trailing notice.\n'),
        );
        final code = await h.runCli(<String>['doctor']);
        expect(code, 0);
        expect(h.out.toString(), contains('3.50.0'));
        expectFlutterVersionCall(h);
      });
    });

    for (final os in <String>['macos', 'linux', 'windows']) {
      test('C7 reports the host OS $os', () async {
        final h = harness(
          operatingSystem: os,
          behavior: respondWith(0, okJson),
        );
        await h.runCli(<String>['doctor']);
        expect(h.out.toString(), contains(os));
      });
    }

    test('C7 reports the host OS even when flutter is missing', () async {
      final h = harness(
        operatingSystem: 'linux',
        behavior: (String executable, List<String> arguments) async {
          throw ProcessException(executable, arguments, 'not found', 2);
        },
      );
      await h.runCli(<String>['doctor']);
      expect(h.out.toString(), contains('linux'));
    });
  });
}
