import 'dart:io';

import 'package:test/test.dart';

import 'doctor_test.dart' show Report, doctor;

/// Two adb binaries on one machine can restart each other's server and drop
/// wireless connections. `perch doctor`'s adb line therefore compares the adb
/// perch uses (the resolved one, see adb_resolve_test.dart) with the one the
/// PATH gives (`which adb`, `where adb` on Windows; the first line of its
/// output):
///
/// - different binaries: WARN, with the detail `adb on PATH (<x>) differs from
///   the one perch uses (<y>); two adb versions can restart each other's server
///   and drop wireless connections` and a fix hint; the exit code stays 0;
/// - the same binary (`\` and `/` alike, the case of a drive letter ignored;
///   on Windows the whole path is compared ignoring case), or no adb on the
///   PATH (no output, a failing or hanging lookup): PASS as before;
/// - perch's adb is the bare `adb` (nothing found elsewhere): there is nothing
///   to compare and no lookup is made;
/// - a FAIL of the adb check (adb does not run) stays a FAIL.
const String adbPath = '/android/sdk/platform-tools/adb';
const String pathAdb = '/usr/local/bin/adb';

ProcessResult ok(String stdout) => ProcessResult(0, 0, stdout, '');

Future<Report> withPath(
  String? pathOutput, {
  Set<String>? existing,
  String? adb = adbPath,
  Duration? timeout,
  bool Function(String, List<String>)? hang,
  bool lookupFails = false,
}) {
  return doctor(
    existing:
        existing ?? <String>{'/android/sdk', '/opt/perch/bin/perch', adbPath},
    adb: adb,
    doctorTimeout: timeout,
    hang: hang,
    handler: (e, a) {
      if (e == 'which' && a.isNotEmpty && a.first == 'adb') {
        if (lookupFails) {
          throw ProcessException(e, a, 'not found', 2);
        }
        return pathOutput == null
            ? ProcessResult(0, 1, '', '')
            : ok(pathOutput);
      }
      return null;
    },
  );
}

void main() {
  group('a different adb on the PATH', () {
    test('WARN, naming both and the consequence', () async {
      final r = await withPath('$pathAdb\n');
      expect(r.status('adb'), 'WARN');
      expect(
        r.line('adb'),
        contains(
          'adb on PATH ($pathAdb) differs from the one perch uses '
          '($adbPath)',
        ),
      );
      expect(
        r.line('adb'),
        contains(
          "two adb versions can restart each other's server and drop wireless "
          'connections',
        ),
      );
      expect(r.hint('adb'), isNotEmpty);
    });

    test('the exit code stays 0 and the other checks are unaffected', () async {
      final r = await withPath('$pathAdb\n');
      expect(r.code, 0);
      expect(r.status('Devices'), 'PASS');
      expect(r.status('Flutter SDK'), 'PASS');
      expect(r.status('Android SDK'), 'PASS');
    });

    test('the lookup is `which adb`', () async {
      final r = await withPath('$pathAdb\n');
      expect(r.calls, contains(equals(<String>['which', 'adb'])));
    });

    test('perch still runs its own adb', () async {
      final r = await withPath('$pathAdb\n');
      expect(r.calls, contains(equals(<String>[adbPath, 'version'])));
      expect(r.calls, contains(equals(<String>[adbPath, 'devices', '-l'])));
    });

    test('several lines: the first one is the adb of the PATH', () async {
      final r = await withPath('$pathAdb\n/opt/old/adb\n');
      expect(r.line('adb'), contains('adb on PATH ($pathAdb)'));
      expect(r.line('adb'), isNot(contains('/opt/old/adb')));
    });

    test('CRLF and padding are trimmed', () async {
      final r = await withPath('  $pathAdb  \r\n');
      expect(r.line('adb'), contains('adb on PATH ($pathAdb)'));
    });

    test('a path that only looks similar is a different binary', () async {
      final r = await withPath('/android/sdk/platform-tools/adb2\n');
      expect(r.status('adb'), 'WARN');
    });
  });

  group('no problem', () {
    test('the same binary: PASS, and it says where it was found', () async {
      final r = await withPath('$adbPath\n');
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), contains('adb found at $adbPath'));
      expect(r.line('adb'), isNot(contains('differs')));
    });

    test('the same binary with a trailing newline or CRLF', () async {
      for (final output in <String>['$adbPath\r\n', '  $adbPath\n\n']) {
        final r = await withPath(output);
        expect(r.status('adb'), 'PASS', reason: output);
      }
    });

    test('no adb on the PATH (exit 1): PASS', () async {
      final r = await withPath(null);
      expect(r.status('adb'), 'PASS');
      expect(r.line('adb'), isNot(contains('differs')));
    });

    test('an empty answer: PASS', () async {
      final r = await withPath('');
      expect(r.status('adb'), 'PASS');
    });

    test('a lookup that cannot run: PASS', () async {
      final r = await withPath(null, lookupFails: true);
      expect(r.status('adb'), 'PASS');
      expect(r.code, 0);
    });

    test('a lookup that hangs: PASS, and doctor does not hang', () async {
      final watch = Stopwatch()..start();
      final r = await withPath(
        null,
        timeout: const Duration(milliseconds: 100),
        hang: (e, a) => e == 'which' && a.first == 'adb',
      );
      expect(r.status('adb'), 'PASS');
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
    });

    test('perch uses the bare adb: nothing to compare, no lookup', () async {
      final r = await doctor(adb: null);
      expect(r.status('adb'), 'PASS');
      expect(r.calls.where((c) => c.first == 'which'), isEmpty);
      expect(r.line('adb'), isNot(contains('differs')));
    });

    test('adb that does not run stays a FAIL', () async {
      final r = await doctor(
        existing: <String>{'/android/sdk', '/opt/perch/bin/perch', adbPath},
        adb: adbPath,
        handler: (e, a) {
          if (e == adbPath) throw ProcessException(e, a, 'not found', 2);
          if (e == 'which') return ok('$pathAdb\n');
          return null;
        },
      );
      expect(r.status('adb'), 'FAIL');
      expect(r.code, 1);
    });
  });

  group('Windows: where adb', () {
    const exe = r'D:\sdk\platform-tools\adb.exe';
    const pathExe = r'C:\Android\platform-tools\adb.exe';

    Future<Report> onWindows(String whereOutput) => doctor(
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
          handler: (e, a) => e == 'where' && a.isNotEmpty && a.first == 'adb'
              ? ok(whereOutput)
              : null,
        );

    test('it is `where adb` on Windows', () async {
      final r = await onWindows('$pathExe\r\n');
      expect(r.calls, contains(equals(<String>['where', 'adb'])));
      expect(r.calls.where((c) => c.first == 'which'), isEmpty);
    });

    test('a different adb.exe: WARN, naming the first line', () async {
      final r = await onWindows('$pathExe\r\n$exe\r\n');
      expect(r.status('adb'), 'WARN');
      expect(
        r.line('adb'),
        contains('adb on PATH ($pathExe) differs from the one perch uses '
            '($exe)'),
      );
    });

    test('the same file, in another case: PASS', () async {
      final r = await onWindows('d:\\SDK\\Platform-Tools\\ADB.EXE\r\n');
      expect(r.status('adb'), 'PASS');
    });

    test('the same file with `/` separators: PASS', () async {
      final r = await onWindows('D:/sdk/platform-tools/adb.exe\r\n');
      expect(r.status('adb'), 'PASS');
    });
  });
}
