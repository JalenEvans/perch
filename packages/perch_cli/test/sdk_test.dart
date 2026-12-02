import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// Builds an in-memory file system rooted at [root] from real SDK fixtures.
Map<String, String> sdkFiles(
  String root,
  String version, {
  bool withJson = true,
  bool withVersionFile = true,
  bool withEngineVersion = true,
}) {
  final files = <String, String>{};
  void add(String path, String fixturePath) {
    if (File('test/fixtures/$fixturePath').existsSync()) {
      files['$root/$path'] = fixture(fixturePath);
    }
  }

  if (withJson) {
    add('bin/cache/flutter.version.json', 'sdk/$version/flutter.version.json');
  }
  if (withVersionFile) {
    add('version', 'sdk/$version/version');
  }
  if (withEngineVersion) {
    add('bin/internal/engine.version', 'sdk/$version/engine.version');
  }
  return files;
}

FileReader readerOf(Map<String, String> files) => (String path) => files[path];

const String root = '/sdk';
const String jsonPath = '$root/bin/cache/flutter.version.json';
const String versionPath = '$root/version';
const String enginePath = '$root/bin/internal/engine.version';

const String rev40 = '371f77202a73e8dff57a8b3bff75bca55c090aee';

Matcher detectionErrorOn(String file) => throwsA(
      isA<SdkDetectionException>()
          .having((e) => e.file, 'file', file)
          .having((e) => e.message, 'message', isNotEmpty),
    );

class Call {
  Call(this.executable, this.arguments);
  final String executable;
  final List<String> arguments;
}

void main() {
  group('E1/E2 readFlutterSdk with real SDK files', () {
    test('3.50.0 reads flutter.version.json (no version file present)', () {
      final files = sdkFiles(root, '3.50.0');
      expect(files.containsKey(versionPath), isFalse);
      expect(
        readFlutterSdk(root, read: readerOf(files)),
        const FlutterSdkInfo(
          root: root,
          version: '3.50.0',
          engineRevision: rev40,
        ),
      );
    });

    test('3.29.3 reads flutter.version.json', () {
      final files = sdkFiles(root, '3.29.3');
      expect(
        readFlutterSdk(root, read: readerOf(files)),
        const FlutterSdkInfo(
          root: root,
          version: '3.29.3',
          engineRevision: 'cf56914b326edb0ccb123ffdc60f00060bd513fa',
        ),
      );
    });

    test('3.10.6 falls back to version + engine.version (no json)', () {
      final files = sdkFiles(root, '3.10.6');
      expect(files.containsKey(jsonPath), isFalse);
      final info = readFlutterSdk(root, read: readerOf(files));
      expect(info.root, root);
      expect(info.version, '3.10.6');
      expect(info.engineRevision, 'cdbeda788a293fa29665dc3fa3d6e63bd221cb0d');
    });

    test('json wins when it disagrees with the version files', () {
      final files = sdkFiles(root, '3.29.3');
      files[versionPath] = '9.9.9';
      files[enginePath] = 'ffffffffffffffffffffffffffffffffffffffff\n';
      final info = readFlutterSdk(root, read: readerOf(files));
      expect(info.version, '3.29.3');
      expect(info.engineRevision, 'cf56914b326edb0ccb123ffdc60f00060bd513fa');
    });

    test('engine revisions are trimmed of newlines and CRLF', () {
      final files = <String, String>{
        versionPath: '3.10.6\r\n',
        enginePath: '  cdbeda788a293fa29665dc3fa3d6e63bd221cb0d \r\n',
      };
      final info = readFlutterSdk(root, read: readerOf(files));
      expect(info.version, '3.10.6');
      expect(info.engineRevision, 'cdbeda788a293fa29665dc3fa3d6e63bd221cb0d');
    });
  });

  group('E3 readFlutterSdk errors', () {
    test('nothing readable: names the version file', () {
      expect(
        () => readFlutterSdk(root, read: (_) => null),
        detectionErrorOn(versionPath),
      );
    });

    test('no json, version present, engine.version missing', () {
      final files = <String, String>{versionPath: '3.10.6'};
      expect(
        () => readFlutterSdk(root, read: readerOf(files)),
        detectionErrorOn(enginePath),
      );
    });

    test('no json, engine.version present, version missing', () {
      final files = <String, String>{enginePath: rev40};
      expect(
        () => readFlutterSdk(root, read: readerOf(files)),
        detectionErrorOn(versionPath),
      );
    });

    test('empty engine.version', () {
      final files = <String, String>{versionPath: '3.10.6', enginePath: '\n'};
      expect(
        () => readFlutterSdk(root, read: readerOf(files)),
        detectionErrorOn(enginePath),
      );
    });

    test('empty version file', () {
      final files = <String, String>{versionPath: ' \n', enginePath: rev40};
      expect(
        () => readFlutterSdk(root, read: readerOf(files)),
        detectionErrorOn(versionPath),
      );
    });

    final badJson = <String, String>{
      'malformed JSON': 'this is not json',
      'JSON that is not an object': '[1, 2]',
      'missing engineRevision': '{"frameworkVersion":"3.50.0"}',
      'missing frameworkVersion': '{"engineRevision":"$rev40"}',
      'non-string frameworkVersion':
          '{"frameworkVersion":3,"engineRevision":"$rev40"}',
      'non-string engineRevision':
          '{"frameworkVersion":"3.50.0","engineRevision":7}',
    };
    badJson.forEach((name, content) {
      test('json $name names the json file (no silent fallback)', () {
        final files = <String, String>{
          jsonPath: content,
          versionPath: '3.50.0',
          enginePath: rev40,
        };
        expect(
          () => readFlutterSdk(root, read: readerOf(files)),
          detectionErrorOn(jsonPath),
        );
      });
    });
  });

  group('E5 FlutterSdkInfo', () {
    test('engineRev12 is the first 12 characters', () {
      const info = FlutterSdkInfo(
        root: root,
        version: '3.50.0',
        engineRevision: rev40,
      );
      expect(info.engineRev12, '371f77202a73');
    });

    test('engineRev12 of the real 3.10.6 and 3.29.3 revisions', () {
      expect(
        readFlutterSdk(root, read: readerOf(sdkFiles(root, '3.10.6')))
            .engineRev12,
        'cdbeda788a29',
      );
      expect(
        readFlutterSdk(root, read: readerOf(sdkFiles(root, '3.29.3')))
            .engineRev12,
        'cf56914b326e',
      );
    });

    test('a revision of exactly 12 characters is accepted', () {
      const info = FlutterSdkInfo(
        root: root,
        version: '1.0.0',
        engineRevision: '0123456789ab',
      );
      expect(info.engineRev12, '0123456789ab');
    });

    for (final short in <String>['', 'abc', '0123456789a']) {
      test('a revision shorter than 12 ("$short") throws', () {
        final info = FlutterSdkInfo(
          root: root,
          version: '1.0.0',
          engineRevision: short,
        );
        expect(() => info.engineRev12, throwsA(isA<SdkDetectionException>()));
      });
    }

    test('S1 an uppercase hex revision is accepted and lowercased', () {
      const info = FlutterSdkInfo(
        root: root,
        version: '3.50.0',
        engineRevision: '371F77202A73BB1C55C090AEE1234567890ABCDE',
      );
      expect(info.engineRev12, '371f77202a73');
    });

    test('S1 mixed-case hex is lowercased', () {
      const info = FlutterSdkInfo(
        root: root,
        version: '1.0.0',
        engineRevision: 'AbCdEf012345',
      );
      expect(info.engineRev12, 'abcdef012345');
    });

    for (final bad in <String>[
      'zzzzzzzzzzzz',
      'zzzzzzzzzzzzzzzzzzzz',
      '../../../../etc',
      '../outside_dir/aaaaaaaa',
      '/absolute/path/xxxxxxxxxxxx',
      '371f77202a7g',
      ' 371f77202a73',
      '371f 77202a73',
      '..',
    ]) {
      test('S1 a non-hex revision ("$bad") throws SdkDetectionException', () {
        final info = FlutterSdkInfo(
          root: root,
          version: '1.0.0',
          engineRevision: bad,
        );
        expect(() => info.engineRev12, throwsA(isA<SdkDetectionException>()));
      });
    }

    test('value equality and hashCode', () {
      const a = FlutterSdkInfo(
          root: '/a', version: '1', engineRevision: '0123456789ab');
      const b = FlutterSdkInfo(
          root: '/a', version: '1', engineRevision: '0123456789ab');
      const c = FlutterSdkInfo(
          root: '/b', version: '1', engineRevision: '0123456789ab');
      const d = FlutterSdkInfo(
          root: '/a', version: '2', engineRevision: '0123456789ab');
      const e = FlutterSdkInfo(
          root: '/a', version: '1', engineRevision: 'ba9876543210');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(c));
      expect(a, isNot(d));
      expect(a, isNot(e));
    });
  });

  group('E4 locateFlutterRoot', () {
    ProcessRunner runnerReturning(
      List<Call> calls,
      ProcessResult Function() result,
    ) {
      return (String executable, List<String> arguments) async {
        calls.add(Call(executable, arguments));
        return result();
      };
    }

    test('FLUTTER_ROOT wins and the runner is not called', () async {
      final calls = <Call>[];
      final found = await locateFlutterRoot(
        env: <String, String>{'FLUTTER_ROOT': '/opt/flutter'},
        runner: runnerReturning(calls, () => fail('runner must not be called')),
        operatingSystem: 'macos',
      );
      expect(found, '/opt/flutter');
      expect(calls, isEmpty);
    });

    for (final env in <Map<String, String>>[
      <String, String>{},
      <String, String>{'FLUTTER_ROOT': ''},
    ]) {
      test('falls back to `which flutter` with env $env', () async {
        final calls = <Call>[];
        final found = await locateFlutterRoot(
          env: env,
          runner: runnerReturning(
            calls,
            () => ProcessResult(0, 0, '/home/dev/flutter/bin/flutter\n', ''),
          ),
          operatingSystem: 'linux',
        );
        expect(found, '/home/dev/flutter');
        expect(calls, hasLength(1));
        expect(calls.single.executable, 'which');
        expect(calls.single.arguments, <String>['flutter']);
      });
    }

    test('uses the first line when several are printed', () async {
      final found = await locateFlutterRoot(
        env: <String, String>{},
        runner: runnerReturning(
          <Call>[],
          () => ProcessResult(
            0,
            0,
            '/a/flutter/bin/flutter\n/b/flutter/bin/flutter\n',
            '',
          ),
        ),
        operatingSystem: 'macos',
      );
      expect(found, '/a/flutter');
    });

    test('windows uses `where` and strips bin\\flutter.bat', () async {
      final calls = <Call>[];
      final found = await locateFlutterRoot(
        env: <String, String>{},
        runner: runnerReturning(
          calls,
          () => ProcessResult(
            0,
            0,
            'C:\\dev\\flutter\\bin\\flutter.bat\r\nC:\\other\\flutter.bat\r\n',
            '',
          ),
        ),
        operatingSystem: 'windows',
      );
      expect(found, 'C:\\dev\\flutter');
      expect(calls.single.executable, 'where');
      expect(calls.single.arguments, <String>['flutter']);
    });

    test('non-zero exit gives null', () async {
      final found = await locateFlutterRoot(
        env: <String, String>{},
        runner: runnerReturning(<Call>[], () => ProcessResult(0, 1, '', '')),
        operatingSystem: 'macos',
      );
      expect(found, isNull);
    });

    test('empty output gives null', () async {
      final found = await locateFlutterRoot(
        env: <String, String>{},
        runner: runnerReturning(<Call>[], () => ProcessResult(0, 0, '\n', '')),
        operatingSystem: 'macos',
      );
      expect(found, isNull);
    });

    test('ProcessException gives null without throwing', () async {
      final found = await locateFlutterRoot(
        env: <String, String>{},
        runner: (String executable, List<String> arguments) async =>
            throw ProcessException(executable, arguments, 'nope', 2),
        operatingSystem: 'macos',
      );
      expect(found, isNull);
    });
  });
}
