import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// V1: the version perch prints is the version of the package.
///
/// `perchVersion` (`lib/perch_cli.dart`) is a constant, because a compiled
/// binary cannot read its pubspec: this test is what keeps the two together.
/// A pubspec version's build metadata (`+1`) is not part of `perchVersion`; a
/// prerelease (`-rc.1`) is. `perch --version` prints exactly `perch <version>`
/// and a newline.
final RegExp semver = RegExp(
  r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)'
  r'(-[0-9A-Za-z-]+(\.[0-9A-Za-z-]+)*)?$',
);

String pubspecVersion() {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final version = '${pubspec['version']}';
  final plus = version.indexOf('+');
  return plus == -1 ? version : version.substring(0, plus);
}

void main() {
  test('perchVersion is the pubspec version, without build metadata', () {
    expect(perchVersion, pubspecVersion());
  });

  test('it is a semantic version', () {
    expect(perchVersion, matches(semver));
  });

  test('the pubspec version is one too', () {
    expect(pubspecVersion(), matches(semver));
  });

  group('perch --version', () {
    Future<(int, String, String)> version(List<String> args) async {
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await run(
        args,
        runner: (String executable, List<String> arguments) =>
            throw StateError('nothing may run: $executable'),
        out: out,
        err: err,
        operatingSystem: 'linux',
        environment: const <String, String>{},
      );
      return (code, out.toString(), err.toString());
    }

    test('prints exactly `perch <version>`', () async {
      final (code, out, err) = await version(<String>['--version']);
      expect(code, 0);
      expect(out, 'perch ${pubspecVersion()}\n');
      expect(err, isEmpty);
    });

    test('and nothing else, whatever the version is', () async {
      final (_, out, _) = await version(<String>['--version']);
      expect(out.trimRight().split('\n'), hasLength(1));
      expect(out, startsWith('perch '));
    });
  });
}
