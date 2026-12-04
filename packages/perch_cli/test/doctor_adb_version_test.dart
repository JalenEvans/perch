import 'dart:io';

import 'package:test/test.dart';

import 'doctor_test.dart' show Report, doctor;
import 'support/platform.dart';

/// A2/A1: `perch doctor`'s comparison of the adb on the PATH with the adb
/// perch uses (see doctor_adb_path_test.dart for the basics), refined:
///
/// - Symbolic links are resolved first, through the `run()` seam
///   `String Function(String path)? resolveLinks` (default: the real path,
///   `File(path).resolveSymbolicLinksSync()`, and on any error the path
///   itself). A PATH adb that is a link (or a chain of links) to perch's adb,
///   or both being links to one file, is the same binary: PASS, no warning,
///   and no `<adb> version` call to the PATH adb.
/// - Different binaries are compared by what `adb version` says: the
///   platform-tools version (`Version 37.0.1-...`) when both report it, else
///   the bridge version (`Android Debug Bridge version 1.0.41`).
///   - the same version: PASS, with a note naming both paths and saying it is
///     the same version (`... is a different binary with the same version
///     (<v>) ...`); no hint;
///   - different versions: WARN, the detail naming both paths AND both
///     versions, still saying `two adb versions can restart each other's server
///     and drop wireless connections`; a hint;
///   - the PATH adb's version cannot be read (it fails, throws, prints
///     something else, or does not answer within `doctorTimeout`): the WARN of
///     different paths, as before: sameness cannot be proven.
/// - `<pathAdb> version` goes through the same runner, under `doctorTimeout`.
const String adbPath = '/android/sdk/platform-tools/adb';
const String pathAdb = '/usr/local/bin/adb';

/// Output of `adb version`.
String versionText({
  String bridge = '1.0.41',
  String? tools = '37.0.1-15733141',
  String installedAs = '/somewhere/adb',
}) =>
    'Android Debug Bridge version $bridge\n'
    '${tools == null ? '' : 'Version $tools\n'}'
    'Installed as $installedAs\n'
    'Running on Darwin 27.2.0 (arm64)\n';

ProcessResult ok(String stdout) => ProcessResult(0, 0, stdout, '');

class Setup {
  final List<String> resolved = <String>[];
}

Future<Report> compare({
  String pathOutput = '$pathAdb\n',
  ProcessResult Function()? pathVersion,
  Map<String, String> links = const <String, String>{},
  Set<String> throwing = const <String>{},
  Duration? timeout,
  bool hangPathVersion = false,
  Setup? setup,
  Set<String>? existing,
}) {
  return doctor(
    existing:
        existing ?? <String>{'/android/sdk', '/opt/perch/bin/perch', adbPath},
    adb: adbPath,
    doctorTimeout: timeout,
    hang: hangPathVersion
        ? (e, a) => e == pathAdb && a.isNotEmpty && a.first == 'version'
        : null,
    resolveLinks: (String path) {
      setup?.resolved.add(path);
      if (throwing.contains(path)) {
        throw FileSystemException('cannot resolve', path);
      }
      return links[path] ?? path;
    },
    handler: (e, a) {
      if (e == 'which' && a.isNotEmpty && a.first == 'adb') {
        return ok(pathOutput);
      }
      if (e == pathAdb && a.isNotEmpty && a.first == 'version') {
        return pathVersion == null ? null : pathVersion();
      }
      return null;
    },
  );
}

void main() {
  group('A1: symbolic links', () {
    test('the PATH adb is a link to perch adb: PASS, no warning', () async {
      final r = await compare(links: <String, String>{pathAdb: adbPath});
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), isNot(contains('differs')));
      expect(r.code, 0);
    });

    test('and its version is not even asked for', () async {
      final r = await compare(links: <String, String>{pathAdb: adbPath});
      expect(r.calls, isNot(contains(equals(<String>[pathAdb, 'version']))));
    });

    test('both are links to one real file: PASS', () async {
      const real = '/opt/homebrew/Caskroom/platform-tools/37/adb';
      final r = await compare(
        links: <String, String>{pathAdb: real, adbPath: real},
      );
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), isNot(contains('differs')));
    });

    test('both paths go through resolveLinks, once each', () async {
      final setup = Setup();
      await compare(links: <String, String>{pathAdb: adbPath}, setup: setup);
      expect(setup.resolved, containsAll(<String>[pathAdb, adbPath]));
      expect(setup.resolved.where((p) => p == pathAdb), hasLength(1));
      expect(setup.resolved.where((p) => p == adbPath), hasLength(1));
    });

    test('a link that cannot be resolved: the path itself is used', () async {
      // The PATH adb cannot be resolved, so it stays textually different.
      final r = await compare(
        throwing: <String>{pathAdb},
        links: <String, String>{pathAdb: adbPath},
      );
      expect(r.status('adb'), 'WARN');
      expect(r.line('adb'), contains(pathAdb));
    });

    test('perch adb that cannot be resolved: same text still compares equal',
        () async {
      final r = await compare(
        pathOutput: '$adbPath\n',
        throwing: <String>{adbPath},
      );
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), isNot(contains('differs')));
    });

    test('Windows: the same file is the same file', () async {
      const exe = r'D:\sdk\platform-tools\adb.exe';
      final r = await doctor(
        operatingSystem: 'windows',
        environment: <String, String>{
          'ANDROID_HOME': r'D:\sdk',
          'APPDATA': r'C:\Users\me\AppData\Roaming',
          'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
        },
        files: <String, String>{
          r'C:\Users\me\AppData\Roaming\.flutter_custom_devices.json':
              '{"custom-devices": []}',
        },
        existing: <String>{r'D:\sdk', exe},
        adb: exe,
        resolveLinks: (path) => path,
        handler: (e, a) => e == 'where' && a.first == 'adb'
            ? ok('D:\\sdk\\platform-tools\\adb.exe\r\n')
            : null,
      );
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), isNot(contains('differs')));
    });

    group('with real links', () {
      late Directory tmp;
      setUp(() => tmp = Directory.systemTemp.createTempSync('perch_adb_link_'));
      tearDown(() => tmp.deleteSync(recursive: true));

      Future<Report> viaRealLinks(String Function(String adbFile) onPath) {
        final adbFile = '${tmp.path}/sdk/platform-tools/adb';
        File(adbFile)
          ..createSync(recursive: true)
          ..writeAsStringSync('#!/bin/sh\n');
        final onPathAdb = onPath(adbFile);
        return doctor(
          environment: <String, String>{'ANDROID_HOME': '${tmp.path}/sdk'},
          existing: <String>{
            '${tmp.path}/sdk',
            '/opt/perch/bin/perch',
            adbFile,
          },
          adb: adbFile,
          // No resolveLinks: the default, the real file system.
          handler: (e, a) =>
              e == 'which' && a.first == 'adb' ? ok('$onPathAdb\n') : null,
          useRealLinks: true,
        );
      }

      test('a symlink on the PATH to perch adb: PASS', () async {
        final r = await viaRealLinks((adbFile) {
          Link('${tmp.path}/bin-adb').createSync(adbFile);
          return '${tmp.path}/bin-adb';
        });
        expect(r.status('adb'), 'PASS');
        expect(r.line('adb'), isNot(contains('differs')));
      }, skip: symlinkSkip);

      test('a chain of links: PASS', () async {
        final r = await viaRealLinks((adbFile) {
          Link('${tmp.path}/inner').createSync(adbFile);
          Link('${tmp.path}/outer').createSync('${tmp.path}/inner');
          return '${tmp.path}/outer';
        });
        expect(r.status('adb'), 'PASS');
      }, skip: symlinkSkip);

      test('a path that does not exist: compared as written, so WARN',
          () async {
        final r = await viaRealLinks((adbFile) => '${tmp.path}/nowhere/adb');
        expect(r.status('adb'), 'WARN');
      });
    });
  });

  group('A2: the same version', () {
    test('a different binary with the same platform-tools: PASS and a note',
        () async {
      final r = await compare(pathVersion: () => ok(versionText()));
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), contains(pathAdb));
      expect(r.line('adb'), contains(adbPath));
      expect(r.line('adb'), contains('same version'));
      expect(r.line('adb'), contains('37.0.1-15733141'));
      expect(r.hint('adb'), isNull);
      expect(r.code, 0);
    });

    test('the PATH adb is asked for its version, through the same runner',
        () async {
      final r = await compare(pathVersion: () => ok(versionText()));
      expect(r.calls, contains(equals(<String>[pathAdb, 'version'])));
    });

    test('platform-tools equal wins over a different bridge version', () async {
      final r = await compare(
        pathVersion: () => ok(versionText(bridge: '1.0.39')),
      );
      expect(r.status('adb'), 'PASS');
    });

    test('neither reports platform-tools: the bridge versions are compared',
        () async {
      final r = await doctor(
        existing: <String>{'/android/sdk', '/opt/perch/bin/perch', adbPath},
        adb: adbPath,
        handler: (e, a) {
          if (e == 'which') return ok('$pathAdb\n');
          if (e == pathAdb) return ok(versionText(tools: null));
          if (e == adbPath && a.first == 'version') {
            return ok(versionText(tools: null));
          }
          return null;
        },
      );
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), contains('1.0.41'));
    });

    test('only one reports platform-tools: the bridge versions are compared',
        () async {
      final same = await compare(
        pathVersion: () => ok(versionText(tools: null)),
      );
      expect(same.status('adb'), 'PASS');

      final different = await compare(
        pathVersion: () => ok(versionText(tools: null, bridge: '1.0.39')),
      );
      expect(different.status('adb'), 'WARN');
    });
  });

  group('A2: different versions', () {
    test('WARN naming both paths and both versions', () async {
      final r = await compare(
        pathVersion: () => ok(versionText(tools: '35.0.2-12147458')),
      );
      expect(r.status('adb'), 'WARN');
      final line = r.line('adb')!;
      expect(line, contains('adb on PATH ($pathAdb)'));
      expect(line, contains(adbPath));
      expect(line, contains('35.0.2-12147458'));
      expect(line, contains('37.0.1-15733141'));
      expect(line, contains('differs'));
      expect(
        line,
        contains(
          "two adb versions can restart each other's server and drop wireless "
          'connections',
        ),
      );
      expect(r.hint('adb'), isNotEmpty);
      expect(r.code, 0);
    });

    test('bridge versions that differ, when platform-tools is not reported',
        () async {
      final r = await doctor(
        existing: <String>{'/android/sdk', '/opt/perch/bin/perch', adbPath},
        adb: adbPath,
        handler: (e, a) {
          if (e == 'which') return ok('$pathAdb\n');
          if (e == pathAdb) {
            return ok(versionText(tools: null, bridge: '1.0.39'));
          }
          if (e == adbPath && a.first == 'version') {
            return ok(versionText(tools: null));
          }
          return null;
        },
      );
      expect(r.status('adb'), 'WARN');
      expect(r.line('adb'), contains('1.0.39'));
      expect(r.line('adb'), contains('1.0.41'));
    });

    test('the other checks are unaffected', () async {
      final r = await compare(
        pathVersion: () => ok(versionText(tools: '35.0.2-12147458')),
      );
      expect(r.status('Devices'), 'PASS');
      expect(r.status('Flutter SDK'), 'PASS');
    });
  });

  group('A2: the PATH adb version cannot be read', () {
    Future<void> warnsWithoutVersions(Report r) async {
      expect(r.status('adb'), 'WARN');
      final line = r.line('adb')!;
      expect(
          line,
          contains('adb on PATH ($pathAdb) differs from the one perch '
              'uses ($adbPath)'));
      expect(r.code, 0);
    }

    test('it fails', () async {
      await warnsWithoutVersions(
        await compare(pathVersion: () => ProcessResult(0, 1, '', 'boom')),
      );
    });

    test('it prints something else', () async {
      await warnsWithoutVersions(
        await compare(pathVersion: () => ok('hello')),
      );
    });

    test('it cannot be run', () async {
      await warnsWithoutVersions(
        await compare(
          pathVersion: () =>
              throw ProcessException(pathAdb, <String>['version'], 'x', 2),
        ),
      );
    });

    test('it does not answer: WARN, and doctor does not hang', () async {
      final watch = Stopwatch()..start();
      final r = await compare(
        hangPathVersion: true,
        timeout: const Duration(milliseconds: 100),
      );
      await warnsWithoutVersions(r);
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('the default fake knows no such command either: same WARN', () async {
      // Without a handler for the PATH adb the runner answers exit 127.
      final r = await compare();
      expect(r.status('adb'), 'WARN');
    });
  });

  group('A2: Windows', () {
    const exe = r'D:\sdk\platform-tools\adb.exe';
    const pathExe = r'C:\Android\platform-tools\adb.exe';

    Future<Report> onWindows(String toolsOfPathAdb) => doctor(
          operatingSystem: 'windows',
          environment: <String, String>{
            'ANDROID_HOME': r'D:\sdk',
            'APPDATA': r'C:\Users\me\AppData\Roaming',
            'LOCALAPPDATA': r'C:\Users\me\AppData\Local',
          },
          files: <String, String>{
            r'C:\Users\me\AppData\Roaming\.flutter_custom_devices.json':
                '{"custom-devices": []}',
          },
          existing: <String>{r'D:\sdk', exe},
          adb: exe,
          resolveLinks: (path) => path,
          handler: (e, a) {
            if (e == 'where' && a.first == 'adb') return ok('$pathExe\r\n');
            if (e == pathExe && a.first == 'version') {
              return ok(versionText(tools: toolsOfPathAdb));
            }
            return null;
          },
        );

    test('the same version, another adb.exe: PASS', () async {
      final r = await onWindows('37.0.1-15733141');
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), contains(pathExe));
    });

    test('another version: WARN naming both', () async {
      final r = await onWindows('35.0.2-12147458');
      expect(r.status('adb'), 'WARN');
      expect(r.line('adb'), contains('35.0.2-12147458'));
      expect(r.line('adb'), contains('37.0.1-15733141'));
    });
  });
}
