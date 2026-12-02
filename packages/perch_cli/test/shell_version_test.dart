import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String name) =>
    File('test/fixtures/dumpsys/$name').readAsStringSync();

const String installedVersion = 'versionName=0.1.0';

void main() {
  group('E14 parseShellVersionName', () {
    test('real dumpsys of the installed shell gives its versionName', () {
      expect(parseShellVersionName(fixture('installed.txt')), '0.1.0');
    });

    test('real dumpsys of a missing package gives null', () {
      expect(parseShellVersionName(fixture('missing.txt')), isNull);
    });

    test('a perch build name is returned verbatim', () {
      final text = fixture('installed.txt').replaceFirst(
          installedVersion, 'versionName=3.50.0-perch-371f77202a73');
      expect(parseShellVersionName(text), '3.50.0-perch-371f77202a73');
    });

    test('CRLF line endings are trimmed', () {
      final text = fixture('installed.txt').replaceAll('\n', '\r\n');
      expect(parseShellVersionName(text), '0.1.0');
    });

    test('the first versionName wins when several appear', () {
      const text = 'Packages:\n'
          '  Package [dev.perch.shell] (1):\n'
          '    versionName=1.2.3\n'
          'Hidden system packages:\n'
          '  Package [other] (2):\n'
          '    versionName=9.9.9\n';
      expect(parseShellVersionName(text), '1.2.3');
    });

    test('is not confused by versionCode on the neighbouring line', () {
      const text = '    versionCode=1 minSdk=30 targetSdk=36\n'
          '    versionName=2.0\n';
      expect(parseShellVersionName(text), '2.0');
    });

    for (final entry in <String, String>{
      'empty output': '',
      'no versionName': 'Packages:\n  Package [x] (1):\n    versionCode=1\n',
      'an empty versionName': '    versionName=\n',
    }.entries) {
      test('${entry.key} gives null', () {
        expect(parseShellVersionName(entry.value), isNull);
      });
    }
  });

  group('E14 parseShellBuildId', () {
    final good = <String, List<String>>{
      '3.50.0-perch-371f77202a73': <String>['3.50.0', '371f77202a73'],
      '3.29.3-perch-cf56914b326e': <String>['3.29.3', 'cf56914b326e'],
      '3.10.6-perch-cdbeda788a29': <String>['3.10.6', 'cdbeda788a29'],
      '3.32.0-0.1.pre-perch-0123456789ab': <String>[
        '3.32.0-0.1.pre',
        '0123456789ab',
      ],
    };
    good.forEach((name, expected) {
      test('parses $name', () {
        final id = parseShellBuildId(name);
        expect(id, isNotNull);
        expect(id!.flutterVersion, expected[0]);
        expect(id.engineRev12, expected[1]);
      });
    });

    for (final bad in <String>[
      '0.1.0',
      '1.0.0',
      '',
      '3.50.0-perch-',
      '3.50.0-perch-abc',
      '3.50.0-perch-371f77202a7',
      '3.50.0-perch-371f77202a73ff',
      '3.50.0-perch-zzzzzzzzzzzz',
      '-perch-371f77202a73',
      'perch-371f77202a73',
      '3.50.0-371f77202a73',
    ]) {
      test('rejects "$bad"', () {
        expect(parseShellBuildId(bad), isNull);
      });
    }
  });
}
