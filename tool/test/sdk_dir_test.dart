import 'dart:io';

import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// Matching a Flutter SDK directory to a version, for `verify_templates
/// --sdk` and for check.dart's FLUTTER_ROOT.
///
/// Flutter 3.10 has a `version` file at the SDK root; Flutter 3.50 has no such
/// file, only `bin/cache/flutter.version.json`. The one reader of both:
///
/// - `String? sdkVersionAt(String sdkDir, {String? Function(String path)?
///   readFile})`: the version of the SDK at [sdkDir], or null (never throws).
///   First `<sdkDir>/bin/cache/flutter.version.json`'s `frameworkVersion` (that
///   field alone is enough; the other fields are not needed), then the first
///   line of `<sdkDir>/version`. Surrounding whitespace and CRLF are trimmed.
///   A JSON that cannot be read (not JSON, not an object, no usable
///   `frameworkVersion`) falls back to the `version` file. The JSON wins when
///   both exist and differ. [readFile] defaults to the real file system.
/// - `bool flutterRootMatches(String? flutterRoot, String version, {readFile})`:
///   `sdkVersionAt(flutterRoot) == version`; false for null, empty, a
///   missing directory or no version at all.
/// - `String? checkSdkDir(String sdkDir, String version, {required String os,
///   bool Function(String path)? fileExists, readFile})`: null if [sdkDir] is
///   the SDK for [version], else a message:
///   - not an SDK (no `bin/flutter`, `bin\flutter.bat` on `windows`): names
///     the directory and that file;
///   - another version: names both versions (`is Flutter X, not Y`);
///   - no version information at all: names the directory and says it cannot
///     be matched to [version].
///   (Paths are made as `resolveSdk` makes them for [os].)
/// - `VerifyArgs parseVerifyArgs(List<String> args)` for `verify_templates`:
///   `[--sdk <dir>] [<version>...]`. `VerifyArgs` has `String? sdkDir` and
///   `List<String> versions`. Bad usage throws `VerifyUsageError`
///   (`message`, `exitCode == 64`): `--sdk` without a directory (nothing
///   after it, or an option), an unknown option (the message names it), and
///   `--sdk` with zero or several versions ("exactly one").
const String json350 = '{"frameworkVersion":"3.50.0","channel":"stable"}';

late Directory tmp;

/// A directory shaped like Flutter 3.10: a `version` file, and bin/flutter.
String sdk310([String version = '3.10.6\n']) {
  final dir = Directory('${tmp.path}/sdk310')..createSync();
  File('${dir.path}/version').writeAsStringSync(version);
  File('${dir.path}/bin/flutter').createSync(recursive: true);
  return dir.path;
}

/// A directory shaped like Flutter 3.50: only `bin/cache/flutter.version.json`.
String sdk350([String json = json350]) {
  final dir = Directory('${tmp.path}/sdk350')..createSync();
  File('${dir.path}/bin/cache/flutter.version.json')
    ..createSync(recursive: true)
    ..writeAsStringSync(json);
  File('${dir.path}/bin/flutter').createSync(recursive: true);
  return dir.path;
}

void main() {
  setUp(() => tmp = Directory.systemTemp.createTempSync('perch_sdk_dir_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  group('sdkVersionAt', () {
    test('a 3.10-shaped SDK: the version file', () {
      expect(sdkVersionAt(sdk310()), '3.10.6');
    });

    test('a 3.50-shaped SDK: flutter.version.json, no version file', () {
      final dir = sdk350();
      expect(File('$dir/version').existsSync(), isFalse);
      expect(sdkVersionAt(dir), '3.50.0');
    });

    test('the real SDKs of this machine, if they are there', () {
      final home = Platform.environment['HOME'];
      for (final version in <String>['3.10.6', '3.29.3', '3.50.0']) {
        final dir = '$home/fvm/versions/$version';
        if (home == null || !Directory(dir).existsSync()) continue;
        expect(sdkVersionAt(dir), version, reason: dir);
      }
    });

    test('CRLF and whitespace around the version file are trimmed', () {
      expect(sdkVersionAt(sdk310('3.10.6\r\n')), '3.10.6');
    });

    test('whitespace around the version file is trimmed', () {
      expect(sdkVersionAt(sdk310('  3.10.6 \n\n')), '3.10.6');
    });

    test('only the first line of the version file counts', () {
      expect(sdkVersionAt(sdk310('3.10.6\nsomething else\n')), '3.10.6');
    });

    test('whitespace in the JSON value is trimmed', () {
      expect(
        sdkVersionAt(sdk350('{"frameworkVersion":" 3.50.0 "}')),
        '3.50.0',
      );
    });

    test('a hotfix version is kept whole', () {
      expect(
        sdkVersionAt(sdk350('{"frameworkVersion":"3.38.1+hotfix.2.pre-5"}')),
        '3.38.1+hotfix.2.pre-5',
      );
    });

    test('the JSON wins when both exist and differ', () {
      final dir = sdk350();
      File('$dir/version').writeAsStringSync('3.0.0\n');
      expect(sdkVersionAt(dir), '3.50.0');
    });

    for (final bad in <String, String>{
      'not JSON': 'this is not json',
      'a JSON list': '[1, 2]',
      'no frameworkVersion': '{"channel":"stable"}',
      'a number': '{"frameworkVersion": 3}',
      'an empty string': '{"frameworkVersion": ""}',
      'an empty file': '',
    }.entries) {
      test('an unusable JSON (${bad.key}) falls back to the version file', () {
        final dir = sdk350(bad.value);
        File('$dir/version').writeAsStringSync('3.10.6\n');
        expect(sdkVersionAt(dir), '3.10.6');
      });

      test('an unusable JSON (${bad.key}) and no version file: null', () {
        expect(sdkVersionAt(sdk350(bad.value)), isNull);
      });
    }

    test('an empty version file: null', () {
      expect(sdkVersionAt(sdk310('')), isNull);
      expect(sdkVersionAt(sdk310('\n')), isNull);
    });

    test('a missing directory and an empty directory: null, no throw', () {
      expect(sdkVersionAt('${tmp.path}/nowhere'), isNull);
      expect(sdkVersionAt(Directory('${tmp.path}/empty').path), isNull);
      Directory('${tmp.path}/empty').createSync();
      expect(sdkVersionAt('${tmp.path}/empty'), isNull);
    });

    test('a reader that throws is not fatal', () {
      expect(
        sdkVersionAt(
          '/x',
          readFile: (path) => throw const FileSystemException('denied'),
        ),
        isNull,
      );
    });

    test('readFile is how both files are read', () {
      final asked = <String>[];
      final version = sdkVersionAt(
        '/sdk',
        readFile: (path) {
          asked.add(path);
          if (path.endsWith('flutter.version.json')) return json350;
          return null;
        },
      );
      expect(version, '3.50.0');
      expect(asked.single, endsWith('bin/cache/flutter.version.json'));
    });

    test('with a JSON, the version file is not even read', () {
      final asked = <String>[];
      sdkVersionAt(
        '/sdk',
        readFile: (path) {
          asked.add(path);
          return path.endsWith('.json') ? json350 : '9.9.9';
        },
      );
      expect(asked.where((p) => p.endsWith('/version')), isEmpty);
    });
  });

  group('flutterRootMatches', () {
    test('a 3.10-shaped root', () {
      expect(flutterRootMatches(sdk310(), '3.10.6'), isTrue);
      expect(flutterRootMatches(sdk310(), '3.50.0'), isFalse);
    });

    test('a 3.50-shaped root (no version file)', () {
      expect(flutterRootMatches(sdk350(), '3.50.0'), isTrue);
      expect(flutterRootMatches(sdk350(), '3.10.6'), isFalse);
    });

    test('CI: FLUTTER_ROOT of a 3.50 install matches 3.50.0', () {
      final dir = sdk350(
        '{"frameworkVersion":"3.50.0","engineRevision":"371f77202a73e8dff57'
        'a8b3bff75bca55c090aee"}',
      );
      expect(flutterRootMatches(dir, '3.50.0'), isTrue);
    });

    test('the JSON wins over a stale version file', () {
      final dir = sdk350();
      File('$dir/version').writeAsStringSync('3.0.0\n');
      expect(flutterRootMatches(dir, '3.50.0'), isTrue);
      expect(flutterRootMatches(dir, '3.0.0'), isFalse);
    });

    test('the version must be the same, not a prefix of it', () {
      expect(flutterRootMatches(sdk310(), '3.10'), isFalse);
      expect(flutterRootMatches(sdk310(), '3.10.60'), isFalse);
    });

    test('null, empty, missing and version-less roots do not match', () {
      expect(flutterRootMatches(null, '3.50.0'), isFalse);
      expect(flutterRootMatches('', '3.50.0'), isFalse);
      expect(flutterRootMatches('${tmp.path}/nowhere', '3.50.0'), isFalse);
      final bare = Directory('${tmp.path}/bare')..createSync();
      expect(flutterRootMatches(bare.path, '3.50.0'), isFalse);
    });
  });

  group('checkSdkDir', () {
    test('a matching 3.10-shaped SDK: null', () {
      expect(checkSdkDir(sdk310(), '3.10.6', os: 'macos'), isNull);
    });

    test('a matching 3.50-shaped SDK: null', () {
      expect(checkSdkDir(sdk350(), '3.50.0', os: 'linux'), isNull);
    });

    test('not an SDK: names the directory and bin/flutter', () {
      final dir = Directory('${tmp.path}/plain')..createSync();
      final message = checkSdkDir(dir.path, '3.50.0', os: 'macos');
      expect(message, isNotNull);
      expect(message, contains(dir.path));
      expect(message, contains('bin/flutter'));
    });

    test('not an SDK on Windows: names bin\\flutter.bat', () {
      final message = checkSdkDir(
        r'C:\nowhere',
        '3.50.0',
        os: 'windows',
        fileExists: (_) => false,
      );
      expect(message, contains(r'C:\nowhere'));
      expect(message, contains(r'bin\flutter.bat'));
    });

    test('a directory that does not exist is not an SDK either', () {
      final message = checkSdkDir('${tmp.path}/nowhere', '3.50.0', os: 'macos');
      expect(message, contains('bin/flutter'));
    });

    test('another version: names both', () {
      final message = checkSdkDir(sdk310(), '3.50.0', os: 'macos');
      expect(message, isNotNull);
      expect(message, contains('3.10.6'));
      expect(message, contains('3.50.0'));
      expect(message, contains('is Flutter 3.10.6, not 3.50.0'));
    });

    test('another version, from the JSON', () {
      final message = checkSdkDir(sdk350(), '3.10.6', os: 'macos');
      expect(message, contains('is Flutter 3.50.0, not 3.10.6'));
    });

    test('no version information: says it cannot be matched', () {
      final dir = Directory('${tmp.path}/noversion')..createSync();
      File('${dir.path}/bin/flutter').createSync(recursive: true);
      final message = checkSdkDir(dir.path, '3.50.0', os: 'macos');
      expect(message, isNotNull);
      expect(message, contains(dir.path));
      expect(message, contains('3.50.0'));
      expect(message, contains('cannot be matched'));
    });

    test('Windows: the flutter.bat is what makes it an SDK', () {
      final message = checkSdkDir(
        r'C:\sdk',
        '3.50.0',
        os: 'windows',
        fileExists: (path) => path == r'C:\sdk\bin\flutter.bat',
        readFile: (path) => path.endsWith('flutter.version.json')
            ? '{"frameworkVersion":"3.50.0"}'
            : null,
      );
      expect(message, isNull);
    });

    test('Windows: a plain bin\\flutter does not count', () {
      final message = checkSdkDir(
        r'C:\sdk',
        '3.50.0',
        os: 'windows',
        fileExists: (path) => path == r'C:\sdk\bin\flutter',
      );
      expect(message, contains(r'bin\flutter.bat'));
    });

    test('the same fixtures give the same answers as flutterRootMatches', () {
      for (final dir in <String>[sdk310(), sdk350()]) {
        for (final version in <String>['3.10.6', '3.50.0']) {
          expect(
            checkSdkDir(dir, version, os: 'macos') == null,
            flutterRootMatches(dir, version),
            reason: '$dir $version',
          );
        }
      }
    });
  });

  group('parseVerifyArgs', () {
    test('no arguments: every SDK', () {
      final args = parseVerifyArgs(const <String>[]);
      expect(args.sdkDir, isNull);
      expect(args.versions, isEmpty);
    });

    test('versions only', () {
      final args = parseVerifyArgs(<String>['3.10.6', '3.50.0']);
      expect(args.sdkDir, isNull);
      expect(args.versions, <String>['3.10.6', '3.50.0']);
    });

    test('--sdk with exactly one version', () {
      final args = parseVerifyArgs(<String>['--sdk', '/opt/flutter', '3.50.0']);
      expect(args.sdkDir, '/opt/flutter');
      expect(args.versions, <String>['3.50.0']);
    });

    test('the version may come before --sdk', () {
      final args = parseVerifyArgs(<String>['3.50.0', '--sdk', '/opt/flutter']);
      expect(args.sdkDir, '/opt/flutter');
      expect(args.versions, <String>['3.50.0']);
    });

    test('a directory with spaces is one argument', () {
      final args = parseVerifyArgs(
        <String>['--sdk', r'C:\Program Files\flutter', '3.50.0'],
      );
      expect(args.sdkDir, r'C:\Program Files\flutter');
    });

    void usageError(List<String> args, Matcher message) {
      expect(
        () => parseVerifyArgs(args),
        throwsA(
          isA<VerifyUsageError>()
              .having((e) => e.exitCode, 'exitCode', 64)
              .having((e) => e.message, 'message', message),
        ),
        reason: args.join(' '),
      );
    }

    test('--sdk without a directory', () {
      usageError(<String>['--sdk'], contains('--sdk'));
      usageError(<String>['3.50.0', '--sdk'], contains('--sdk'));
    });

    test('--sdk followed by an option is a missing directory', () {
      usageError(<String>['--sdk', '--other', '3.50.0'], contains('--sdk'));
    });

    test('an unknown option is named', () {
      usageError(<String>['--bogus'], contains('--bogus'));
      usageError(<String>['-x', '3.50.0'], contains('-x'));
      usageError(
          <String>['--sdk', '/x', '--bogus', '3.50.0'], contains('--bogus'));
    });

    test('--sdk with no version', () {
      usageError(<String>['--sdk', '/opt/flutter'], contains('exactly one'));
    });

    test('--sdk with two versions', () {
      usageError(
        <String>['--sdk', '/opt/flutter', '3.10.6', '3.50.0'],
        contains('exactly one'),
      );
    });

    test('the error is an Exception with the exit code 64', () {
      try {
        parseVerifyArgs(<String>['--bogus']);
        fail('should have thrown');
      } on VerifyUsageError catch (e) {
        expect(e, isA<Exception>());
        expect(e.exitCode, 64);
        expect(e.toString(), contains('--bogus'));
      }
    });
  });
}
