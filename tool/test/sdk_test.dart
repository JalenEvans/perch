import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// T-702: finding the Flutter SDK for a version, per OS.
///
/// - `sdkDir` given: it is the SDK root and nothing else is consulted.
/// - Otherwise `<cache>/versions/<version>`, `<cache>` being a non-empty
///   `FVM_CACHE_PATH`, else `$HOME/fvm` (macOS, Linux) or
///   `%LOCALAPPDATA%\fvm` (Windows). Windows ignores `HOME`; POSIX ignores
///   `LOCALAPPDATA`. A trailing separator on the cache path is dropped.
/// - Paths use the OS's separator (`/`, or `\` on Windows). Executables:
///   `bin/flutter` and `bin/cache/dart-sdk/bin/dart` on POSIX,
///   `bin\flutter.bat` and `bin\cache\dart-sdk\bin\dart.exe` on Windows.
/// - Windows environment names are case-insensitive (`LocalAppData` works).
/// - ArgumentError, naming what to set, when no location can be determined.
void main() {
  SdkPaths resolve(
    Map<String, String> env, {
    String os = 'macos',
    String version = '3.50.0',
    String? sdkDir,
  }) =>
      resolveSdk(version: version, sdkDir: sdkDir, env: env, os: os);

  group('an explicit sdkDir', () {
    test('is the root, and the executables follow (POSIX)', () {
      final sdk = resolve(<String, String>{}, sdkDir: '/opt/flutter');
      expect(sdk.sdkDir, '/opt/flutter');
      expect(sdk.flutter, '/opt/flutter/bin/flutter');
      expect(sdk.dart, '/opt/flutter/bin/cache/dart-sdk/bin/dart');
    });

    test('on Windows: backslashes, flutter.bat and dart.exe', () {
      final sdk = resolve(
        <String, String>{},
        os: 'windows',
        sdkDir: r'C:\flutter',
      );
      expect(sdk.sdkDir, r'C:\flutter');
      expect(sdk.flutter, r'C:\flutter\bin\flutter.bat');
      expect(sdk.dart, r'C:\flutter\bin\cache\dart-sdk\bin\dart.exe');
    });

    test('wins over FVM_CACHE_PATH, HOME and LOCALAPPDATA', () {
      final sdk = resolve(
        <String, String>{
          'FVM_CACHE_PATH': '/cache',
          'HOME': '/home/me',
          'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
        },
        sdkDir: '/opt/flutter',
      );
      expect(sdk.sdkDir, '/opt/flutter');
    });

    test('needs no environment at all', () {
      expect(
        () => resolve(<String, String>{}, sdkDir: '/opt/flutter'),
        returnsNormally,
      );
    });

    test('a path with spaces stays whole', () {
      final sdk = resolve(
        <String, String>{},
        os: 'windows',
        sdkDir: r'C:\Program Files\flutter',
      );
      expect(sdk.flutter, r'C:\Program Files\flutter\bin\flutter.bat');
    });

    test('a trailing separator is dropped', () {
      expect(
        resolve(<String, String>{}, sdkDir: '/opt/flutter/').flutter,
        '/opt/flutter/bin/flutter',
      );
      expect(
        resolve(<String, String>{}, os: 'windows', sdkDir: r'C:\flutter\')
            .flutter,
        r'C:\flutter\bin\flutter.bat',
      );
    });
  });

  group('FVM_CACHE_PATH', () {
    test('<cache>/versions/<version> on macOS and Linux', () {
      for (final os in <String>['macos', 'linux']) {
        final sdk = resolve(
          <String, String>{'FVM_CACHE_PATH': '/cache/fvm', 'HOME': '/home/me'},
          os: os,
          version: '3.29.3',
        );
        expect(sdk.sdkDir, '/cache/fvm/versions/3.29.3', reason: os);
        expect(sdk.flutter, '/cache/fvm/versions/3.29.3/bin/flutter');
        expect(
          sdk.dart,
          '/cache/fvm/versions/3.29.3/bin/cache/dart-sdk/bin/dart',
        );
      }
    });

    test('on Windows, with backslashes', () {
      final sdk = resolve(
        <String, String>{
          'FVM_CACHE_PATH': r'D:\fvm',
          'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
        },
        os: 'windows',
        version: '3.10.6',
      );
      expect(sdk.sdkDir, r'D:\fvm\versions\3.10.6');
      expect(sdk.flutter, r'D:\fvm\versions\3.10.6\bin\flutter.bat');
      expect(
        sdk.dart,
        r'D:\fvm\versions\3.10.6\bin\cache\dart-sdk\bin\dart.exe',
      );
    });

    test('a trailing separator is dropped', () {
      expect(
        resolve(<String, String>{'FVM_CACHE_PATH': '/cache/'}).sdkDir,
        '/cache/versions/3.50.0',
      );
      expect(
        resolve(
          <String, String>{'FVM_CACHE_PATH': r'D:\fvm\'},
          os: 'windows',
        ).sdkDir,
        r'D:\fvm\versions\3.50.0',
      );
    });

    test('an empty value counts as unset', () {
      final sdk = resolve(
        <String, String>{'FVM_CACHE_PATH': '', 'HOME': '/home/me'},
      );
      expect(sdk.sdkDir, '/home/me/fvm/versions/3.50.0');
    });
  });

  group(r'$HOME/fvm on macOS and Linux', () {
    test('macOS', () {
      final sdk = resolve(<String, String>{'HOME': '/Users/me'});
      expect(sdk.sdkDir, '/Users/me/fvm/versions/3.50.0');
      expect(sdk.flutter, '/Users/me/fvm/versions/3.50.0/bin/flutter');
    });

    test('Linux', () {
      final sdk = resolve(
        <String, String>{'HOME': '/home/runner'},
        os: 'linux',
        version: '3.10.6',
      );
      expect(sdk.sdkDir, '/home/runner/fvm/versions/3.10.6');
      expect(
        sdk.dart,
        '/home/runner/fvm/versions/3.10.6/bin/cache/dart-sdk/bin/dart',
      );
    });

    test('LOCALAPPDATA means nothing here', () {
      expect(
        () => resolve(<String, String>{
          'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
        }),
        throwsArgumentError,
      );
    });
  });

  group(r'%LOCALAPPDATA%\fvm on Windows', () {
    test('the default cache', () {
      final sdk = resolve(
        <String, String>{'LOCALAPPDATA': r'C:\Users\me\AppData\Local'},
        os: 'windows',
        version: '3.29.3',
      );
      expect(sdk.sdkDir, r'C:\Users\me\AppData\Local\fvm\versions\3.29.3');
      expect(
        sdk.flutter,
        r'C:\Users\me\AppData\Local\fvm\versions\3.29.3\bin\flutter.bat',
      );
      expect(
        sdk.dart,
        r'C:\Users\me\AppData\Local\fvm\versions\3.29.3\bin\cache\dart-sdk'
        r'\bin\dart.exe',
      );
    });

    test('names are case-insensitive, as in a Windows environment', () {
      final sdk = resolve(
        <String, String>{'LocalAppData': r'C:\Users\me\AppData\Local'},
        os: 'windows',
      );
      expect(sdk.sdkDir, r'C:\Users\me\AppData\Local\fvm\versions\3.50.0');
      final cache = resolve(
        <String, String>{'fvm_cache_path': r'E:\cache'},
        os: 'windows',
      );
      expect(cache.sdkDir, r'E:\cache\versions\3.50.0');
    });

    test('HOME means nothing here', () {
      expect(
        () => resolve(<String, String>{'HOME': '/home/me'}, os: 'windows'),
        throwsArgumentError,
      );
    });

    test('POSIX names stay case-sensitive', () {
      expect(
        () => resolve(<String, String>{'home': '/home/me'}),
        throwsArgumentError,
      );
    });
  });

  group('undeterminable', () {
    for (final os in <String>['macos', 'linux', 'windows']) {
      test('$os: an empty environment', () {
        expect(() => resolve(<String, String>{}, os: os), throwsArgumentError);
      });

      test('$os: empty values', () {
        expect(
          () => resolve(
            <String, String>{
              'FVM_CACHE_PATH': '',
              'HOME': '',
              'LOCALAPPDATA': '',
            },
            os: os,
          ),
          throwsArgumentError,
        );
      });
    }

    test('the message says what to set', () {
      expect(
        () => resolve(<String, String>{}),
        throwsA(
          isA<ArgumentError>().having(
            (e) => '${e.message}',
            'message',
            allOf(contains('FVM_CACHE_PATH'), contains('HOME')),
          ),
        ),
      );
      expect(
        () => resolve(<String, String>{}, os: 'windows'),
        throwsA(
          isA<ArgumentError>().having(
            (e) => '${e.message}',
            'message',
            allOf(contains('FVM_CACHE_PATH'), contains('LOCALAPPDATA')),
          ),
        ),
      );
    });
  });

  group('SdkPaths', () {
    test('keeps what it is given', () {
      const sdk = SdkPaths(sdkDir: '/a', flutter: '/a/f', dart: '/a/d');
      expect(sdk.sdkDir, '/a');
      expect(sdk.flutter, '/a/f');
      expect(sdk.dart, '/a/d');
    });
  });
}
