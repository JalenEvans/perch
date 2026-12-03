import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// T-701: reading the Dart version of an SDK, and when to check formatting.
void main() {
  group('parseDartVersion', () {
    // Real `dart --version` output of the SDKs the repo is checked with.
    const real = <String, String>{
      'Dart SDK version: 3.0.6 (stable) (Tue Jul 11 18:49:07 2023 +0000) '
          'on "macos_arm64"\n': '3.0', // Flutter 3.10.6
      'Dart SDK version: 3.7.2 (stable) (Tue Mar 11 04:27:50 2025 -0700) '
          'on "macos_arm64"\n': '3.7', // Flutter 3.29.3
      'Dart SDK version: 3.14.0 (stable) (Wed Nov 4 16:28:39 2026 -0800) '
          'on "macos_arm64"\n': '3.14', // Flutter 3.50.0
    };
    real.forEach((output, expected) {
      test('real output gives $expected', () {
        expect(parseDartVersion(output), expected);
      });
    });

    test('Dart 3.0.x gives 3.0 (the patch is dropped)', () {
      expect(
        parseDartVersion('Dart SDK version: 3.0.7 (stable) (Wed Aug 2 2023) '
            'on "linux_x64"'),
        '3.0',
      );
    });

    test('a two-digit minor stays whole: 3.10 is not 3.1', () {
      expect(
        parseDartVersion('Dart SDK version: 3.10.4 (stable) (x) on "y"'),
        '3.10',
      );
    });

    test('Windows output with CRLF', () {
      expect(
        parseDartVersion(
          'Dart SDK version: 3.7.2 (stable) (Tue Mar 11 04:27:50 2025 -0700) '
          'on "windows_x64"\r\n',
        ),
        '3.7',
      );
    });

    test('Linux output', () {
      expect(
        parseDartVersion(
          'Dart SDK version: 3.14.0 (stable) (Wed Nov 4 16:28:39 2026 -0800) '
          'on "linux_x64"\n',
        ),
        '3.14',
      );
    });

    test('a beta build', () {
      expect(
        parseDartVersion(
          'Dart SDK version: 3.8.0-265.1.beta (beta) (Wed Apr 9 2025) '
          'on "macos_arm64"',
        ),
        '3.8',
      );
    });

    test('a dev build', () {
      expect(
        parseDartVersion(
          'Dart SDK version: 3.9.0-edge.abc123 (dev) (Mon May 5 2025) '
          'on "linux_x64"',
        ),
        '3.9',
      );
    });

    test('an SDK from source: no parentheses at all', () {
      expect(parseDartVersion('Dart SDK version: 3.7.2'), '3.7');
    });

    test('the version line after other output', () {
      expect(
        parseDartVersion(
          'Building flutter tool...\n'
          'Running pub upgrade...\r\n'
          'Dart SDK version: 3.7.2 (stable) (x) on "macos_arm64"\n',
        ),
        '3.7',
      );
    });

    test('the first version line wins', () {
      expect(
        parseDartVersion(
          'Dart SDK version: 3.7.2 (stable)\nDart SDK version: 3.0.6 (stable)',
        ),
        '3.7',
      );
    });

    test('a future major', () {
      expect(parseDartVersion('Dart SDK version: 4.0.0 (stable)'), '4.0');
    });

    for (final bad in <String>[
      '',
      '\n',
      'dart: command not found',
      "'dart' is not recognized as an internal or external command",
      'Dart SDK version:',
      'Dart SDK version: abc',
      'Dart SDK version: 3 (stable)',
      'Dart SDK version: .7',
      'Dart VM version: 3.7.2 (stable)',
      'dart 3.7.2',
    ]) {
      test('null for "${bad.replaceAll('\n', r'\n')}"', () {
        expect(parseDartVersion(bad), isNull);
      });
    }
  });

  group('shouldCheckFormat', () {
    const table = <String, bool>{
      '2.19': false,
      '3.0': false,
      '3.1': false,
      '3.6': false,
      '3.7': true,
      '3.8': true,
      '3.9': true,
      // Compared as numbers: as text "3.10" would sort below "3.7".
      '3.10': true,
      '3.14': true,
      '3.50': true,
      '4.0': true,
      '10.0': true,
    };
    table.forEach((version, expected) {
      test('Dart $version: $expected', () {
        expect(shouldCheckFormat(version), expected);
      });
    });

    test('it agrees with parseDartVersion on the real SDKs', () {
      bool check(String output) => shouldCheckFormat(parseDartVersion(output)!);
      expect(check('Dart SDK version: 3.0.6 (stable)'), isFalse);
      expect(check('Dart SDK version: 3.7.2 (stable)'), isTrue);
      expect(check('Dart SDK version: 3.14.0 (stable)'), isTrue);
    });
  });
}
