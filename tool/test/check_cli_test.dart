import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// The parsing behind `tool/check.dart`, extracted into `perch_tool` like the
/// release scripts' (so `main()` is only wiring):
///
/// - `CheckArgs parseCheckArgs(List<String> args)`: `<flutter-version>
///   [--sdk <dir>]` in any order. `CheckArgs` has `version` and `String?
///   sdkDir`. Bad usage throws `VerifyUsageError` (exit code 64): no version,
///   a second version (named), `--sdk` with nothing or an option after it
///   (the same rule as `parseVerifyArgs`), an unknown option (named).
/// - `bool pubspecUsesFlutter(String pubspecText)`: whether the package is a
///   Flutter package, which is how `check.dart` chooses `flutter analyze` and
///   `flutter test`: some dependency is `sdk: flutter` (an indented `sdk:
///   flutter` line, alone or followed by a space/comment). `sdk: flutter_test`,
///   an `sdk: '>=3.0.0 <4.0.0'` constraint, a `flutter:` section and comments
///   do not count; CRLF is fine.
void usage(List<String> args, Matcher message) {
  expect(
    () => parseCheckArgs(args),
    throwsA(
      isA<VerifyUsageError>()
          .having((e) => e.exitCode, 'exitCode', 64)
          .having((e) => e.message, 'message', message),
    ),
    reason: args.join(' '),
  );
}

void main() {
  group('parseCheckArgs', () {
    test('a version', () {
      final args = parseCheckArgs(<String>['3.50.0']);
      expect(args.version, '3.50.0');
      expect(args.sdkDir, isNull);
    });

    test('a version and --sdk, in either order', () {
      for (final given in <List<String>>[
        <String>['3.50.0', '--sdk', '/opt/flutter'],
        <String>['--sdk', '/opt/flutter', '3.50.0'],
      ]) {
        final args = parseCheckArgs(given);
        expect(args.version, '3.50.0');
        expect(args.sdkDir, '/opt/flutter');
      }
    });

    test('a hotfix version and a directory with spaces', () {
      final args = parseCheckArgs(
        <String>['3.38.1+hotfix.2', '--sdk', r'C:\Program Files\flutter'],
      );
      expect(args.version, '3.38.1+hotfix.2');
      expect(args.sdkDir, r'C:\Program Files\flutter');
    });

    test('no version', () {
      usage(const <String>[], contains('version'));
      usage(<String>['--sdk', '/opt/flutter'], contains('version'));
    });

    test('a second version is named', () {
      usage(<String>['3.50.0', '3.10.6'], contains('3.10.6'));
    });

    test('--sdk without a directory, or with an option after it', () {
      usage(<String>['3.50.0', '--sdk'], contains('--sdk'));
      usage(<String>['--sdk', '--x', '3.50.0'], contains('--sdk'));
    });

    test('--kotlin is off by default', () {
      expect(parseCheckArgs(<String>['3.50.0']).kotlin, isFalse);
      expect(
        parseCheckArgs(<String>['3.50.0', '--sdk', '/opt/flutter']).kotlin,
        isFalse,
      );
    });

    test('--kotlin, in any position, with a version and --sdk', () {
      for (final given in <List<String>>[
        <String>['3.50.0', '--kotlin'],
        <String>['--kotlin', '3.50.0'],
        <String>['3.50.0', '--kotlin', '--sdk', '/opt/flutter'],
        <String>['--sdk', '/opt/flutter', '--kotlin', '3.50.0'],
        <String>['--kotlin', '--sdk', '/opt/flutter', '3.50.0'],
      ]) {
        final args = parseCheckArgs(given);
        expect(args.kotlin, isTrue, reason: given.join(' '));
        expect(args.version, '3.50.0');
        expect(args.sdkDir, given.contains('--sdk') ? '/opt/flutter' : isNull);
      }
    });

    test('--kotlin twice is fine', () {
      expect(parseCheckArgs(<String>['3.50.0', '--kotlin', '--kotlin']).kotlin,
          isTrue);
    });

    test('--kotlin alone is still missing a version', () {
      usage(<String>['--kotlin'], contains('version'));
    });

    test('--kotlin is not a directory for --sdk', () {
      usage(<String>['3.50.0', '--sdk', '--kotlin'], contains('--sdk'));
    });

    test('near misses of --kotlin are unknown options, named', () {
      usage(<String>['3.50.0', '--kotlin=true'], contains('--kotlin=true'));
      usage(<String>['3.50.0', '--Kotlin'], contains('--Kotlin'));
      usage(<String>['3.50.0', '--kotlin-tests'], contains('--kotlin-tests'));
    });

    test('a second version next to --kotlin is named', () {
      usage(<String>['3.50.0', '--kotlin', '3.10.6'], contains('3.10.6'));
    });

    test('an unknown option is named', () {
      usage(<String>['3.50.0', '--bogus'], contains('--bogus'));
      usage(<String>['-x', '3.50.0'], contains('-x'));
    });
  });

  group('pubspecUsesFlutter', () {
    test('a Flutter app', () {
      const pubspec = '''
name: perch_shell
dependencies:
  flutter:
    sdk: flutter
dev_dependencies:
  flutter_test:
    sdk: flutter
''';
      expect(pubspecUsesFlutter(pubspec), isTrue);
    });

    test('flutter_test alone is enough', () {
      expect(
        pubspecUsesFlutter(
            'dev_dependencies:\n  flutter_test:\n    sdk: flutter\n'),
        isTrue,
      );
    });

    test('CRLF', () {
      expect(
        pubspecUsesFlutter(
            'dependencies:\r\n  flutter:\r\n    sdk: flutter\r\n'),
        isTrue,
      );
    });

    test('a trailing comment', () {
      expect(
        pubspecUsesFlutter(
            'dependencies:\n  flutter:\n    sdk: flutter # yes\n'),
        isTrue,
      );
    });

    test('a Dart package: an SDK constraint is not a dependency', () {
      const pubspec = '''
name: perch_cli
environment:
  sdk: '>=3.0.0 <4.0.0'
dependencies:
  args: ^2.4.0
''';
      expect(pubspecUsesFlutter(pubspec), isFalse);
    });

    test('a flutter: section is not a dependency on Flutter', () {
      expect(
        pubspecUsesFlutter('name: x\nflutter:\n  uses-material-design: true\n'),
        isFalse,
      );
    });

    test('sdk: flutter_test and other look-alikes', () {
      expect(pubspecUsesFlutter('  sdk: flutter_test\n'), isFalse);
      expect(pubspecUsesFlutter('  sdk: flutterx\n'), isFalse);
    });

    test('a comment does not count', () {
      expect(pubspecUsesFlutter('# sdk: flutter\n'), isFalse);
      expect(pubspecUsesFlutter('  # sdk: flutter\n'), isFalse);
    });

    test('an empty pubspec', () {
      expect(pubspecUsesFlutter(''), isFalse);
    });
  });
}
