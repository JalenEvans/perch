import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// The parsing behind `tool/release_check.dart`, extracted into `perch_tool`
/// so `main()` is only wiring (and the script can't print the wrong thing
/// without a test noticing):
///
/// - `String? parseReleaseCheckArgs(List<String> args)`: the value of `--tag`,
///   or null when there is no `--tag`. Bad usage throws `VerifyUsageError`
///   (exit code 64): `--tag` with nothing after it or with an option after it,
///   an unknown option (the message names it), a stray argument (named).
/// - `String? pubspecVersionOf(String pubspecText)`: the top-level `version:`
///   of a pubspec, as written (`0.1.0+3` keeps its build metadata), without
///   quotes, comment and padding. CRLF is fine. Null when there is none, when
///   it is empty, or when `version:` only appears indented (inside another
///   section). The first top-level one wins.
/// - `String? perchVersionOf(String dartSource)`: the string of the
///   `const String perchVersion = '...';` declaration (or `const perchVersion
///   = ...`), in single or double quotes, on one line or two. The name must
///   be exactly `perchVersion`; a commented-out declaration does not count.
///   Null when there is none.
void usage(List<String> args, Matcher message) {
  expect(
    () => parseReleaseCheckArgs(args),
    throwsA(
      isA<VerifyUsageError>()
          .having((e) => e.exitCode, 'exitCode', 64)
          .having((e) => e.message, 'message', message),
    ),
    reason: args.join(' '),
  );
}

void main() {
  group('parseReleaseCheckArgs', () {
    test('no arguments: no tag', () {
      expect(parseReleaseCheckArgs(const <String>[]), isNull);
    });

    test('--tag <name>', () {
      expect(parseReleaseCheckArgs(<String>['--tag', 'v0.1.0']), 'v0.1.0');
    });

    test('a prerelease tag and a full ref name are passed on as given', () {
      expect(parseReleaseCheckArgs(<String>['--tag', 'v0.2.0-rc.1']),
          'v0.2.0-rc.1');
      expect(parseReleaseCheckArgs(<String>['--tag', 'refs/tags/v0.1.0']),
          'refs/tags/v0.1.0');
    });

    test('--tag without a name', () {
      usage(<String>['--tag'], contains('--tag'));
    });

    test('--tag followed by an option', () {
      usage(<String>['--tag', '--other'], contains('--tag'));
    });

    test('an unknown option is named', () {
      usage(<String>['--bogus'], contains('--bogus'));
      usage(<String>['-x'], contains('-x'));
      usage(<String>['--tag', 'v1.0.0', '--bogus'], contains('--bogus'));
    });

    test('a stray argument is named', () {
      usage(<String>['v0.1.0'], contains('v0.1.0'));
      usage(<String>['--tag', 'v1.0.0', 'extra'], contains('extra'));
    });

    test('the error is an Exception', () {
      try {
        parseReleaseCheckArgs(<String>['--bogus']);
        fail('should have thrown');
      } on VerifyUsageError catch (e) {
        expect(e, isA<Exception>());
        expect(e.toString(), contains('--bogus'));
      }
    });
  });

  group('pubspecVersionOf', () {
    test('a plain version', () {
      expect(pubspecVersionOf('name: x\nversion: 0.1.0\n'), '0.1.0');
    });

    test('build metadata is kept', () {
      expect(pubspecVersionOf('version: 0.1.0+3\n'), '0.1.0+3');
    });

    test('a prerelease', () {
      expect(pubspecVersionOf('version: 0.2.0-rc.1\n'), '0.2.0-rc.1');
    });

    test('CRLF', () {
      expect(
          pubspecVersionOf('name: x\r\nversion: 0.1.0\r\ndescription: y\r\n'),
          '0.1.0');
    });

    test('quotes are removed', () {
      expect(pubspecVersionOf('version: "0.1.0"\n'), '0.1.0');
      expect(pubspecVersionOf("version: '0.1.0'\n"), '0.1.0');
    });

    test('a trailing comment and padding are removed', () {
      expect(pubspecVersionOf('version: 0.1.0 # the next one\n'), '0.1.0');
      expect(pubspecVersionOf('version:    0.1.0   \n'), '0.1.0');
    });

    test('anywhere among the other keys', () {
      const pubspec = '''
name: perch_cli
description: A tool.
version: 1.2.3
publish_to: none

environment:
  sdk: '>=3.0.0 <4.0.0'
''';
      expect(pubspecVersionOf(pubspec), '1.2.3');
    });

    test('an indented version: belongs to something else', () {
      const pubspec = '''
name: x
dependencies:
  foo:
    version: ^1.0.0
''';
      expect(pubspecVersionOf(pubspec), isNull);
    });

    test('the top-level one wins over an indented one before it', () {
      const pubspec = '''
name: x
dependencies:
  foo:
    version: ^1.0.0
version: 2.0.0
''';
      expect(pubspecVersionOf(pubspec), '2.0.0');
    });

    test('the first top-level one wins', () {
      expect(pubspecVersionOf('version: 1.0.0\nversion: 2.0.0\n'), '1.0.0');
    });

    test('a commented-out version does not count', () {
      expect(pubspecVersionOf('# version: 9.9.9\nversion: 1.0.0\n'), '1.0.0');
      expect(pubspecVersionOf('# version: 9.9.9\n'), isNull);
    });

    test('none, or an empty one: null', () {
      expect(pubspecVersionOf(''), isNull);
      expect(pubspecVersionOf('name: x\n'), isNull);
      expect(pubspecVersionOf('version:\n'), isNull);
      expect(pubspecVersionOf('version:   \n'), isNull);
    });

    test('a key that only starts with version is not version', () {
      expect(pubspecVersionOf('versions: 1.0.0\n'), isNull);
      expect(pubspecVersionOf('version_code: 7\n'), isNull);
    });
  });

  group('perchVersionOf', () {
    test('the declaration of perch_cli.dart', () {
      expect(
        perchVersionOf("const String perchVersion = '0.1.0';\n"),
        '0.1.0',
      );
    });

    test('double quotes', () {
      expect(perchVersionOf('const String perchVersion = "0.1.0";'), '0.1.0');
    });

    test('padding around the =', () {
      expect(perchVersionOf("const String perchVersion='0.1.0';"), '0.1.0');
      expect(
          perchVersionOf("const String perchVersion   =   '0.1.0';"), '0.1.0');
    });

    test('on two lines', () {
      expect(
        perchVersionOf("const String perchVersion =\n    '0.1.0';\n"),
        '0.1.0',
      );
    });

    test('without the type', () {
      expect(perchVersionOf("const perchVersion = '0.1.0';"), '0.1.0');
    });

    test('a prerelease', () {
      expect(perchVersionOf("const String perchVersion = '0.2.0-rc.1';"),
          '0.2.0-rc.1');
    });

    test('among the other code of the file', () {
      const source = '''
library perch_cli;

import 'dart:io';

/// The version of perch.
const String perchVersion = '1.2.3';

Future<int> run() async => 0;
''';
      expect(perchVersionOf(source), '1.2.3');
    });

    test('CRLF', () {
      expect(perchVersionOf("a\r\nconst String perchVersion = '1.2.3';\r\n"),
          '1.2.3');
    });

    test('the name must be exact', () {
      expect(
          perchVersionOf("const String perchVersionHint = '9.9.9';"), isNull);
      expect(perchVersionOf("const String myPerchVersion = '9.9.9';"), isNull);
      expect(perchVersionOf("const String perchVersions = '9.9.9';"), isNull);
    });

    test('a commented-out declaration does not count', () {
      expect(
        perchVersionOf("// const String perchVersion = '9.9.9';\n"),
        isNull,
      );
      expect(
        perchVersionOf(
          "// const String perchVersion = '9.9.9';\n"
          "const String perchVersion = '1.0.0';\n",
        ),
        '1.0.0',
      );
    });

    test('final or var is not the constant', () {
      expect(perchVersionOf("final String perchVersion = '9.9.9';"), isNull);
    });

    test('none: null', () {
      expect(perchVersionOf(''), isNull);
      expect(perchVersionOf('void main() {}\n'), isNull);
    });

    test('an empty string is no version', () {
      expect(perchVersionOf("const String perchVersion = '';"), isNull);
    });
  });
}
