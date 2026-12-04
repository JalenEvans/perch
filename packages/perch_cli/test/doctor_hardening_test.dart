import 'dart:io';

import 'package:test/test.dart';

import 'doctor_test.dart' show Report, doctor;

/// `perch doctor` after M7 (T-709, T-712, T-713).
///
/// - The Android SDK hint, when `ANDROID_HOME` is unset and adb is not found,
///   uses the syntax of the host: macOS `export ANDROID_HOME=$HOME/Library/
///   Android/sdk`, Linux `export ANDROID_HOME=$HOME/Android/Sdk`, Windows
///   `setx ANDROID_HOME "%LOCALAPPDATA%\Android\Sdk"`.
/// - Once a `flutter` call has timed out, doctor makes no further flutter
///   call (each one would wait for the same startup lock): `Custom devices`
///   and `Perch device` are WARN with the detail `skipped: flutter timed out`
///   and the very same hint as `Flutter SDK`. The adb, JDK 17 and Android
///   SDK checks still run, the exit code stays 0 unless another check FAILs,
///   and the whole run takes less than twice `doctorTimeout`.
/// - A JDK lookup that times out is a WARN `JDK lookup timed out` with the
///   hint `set PERCH_JAVA_HOME to a JDK 17 home`: nothing about the flutter
///   startup lock or `adb kill-server`.
ProcessException missing(String executable, List<String> args) =>
    ProcessException(executable, args, 'not found', 2);

void main() {
  group('the ANDROID_HOME hint, per OS', () {
    Future<String> hint(String os, Map<String, String> env) async {
      final r = await doctor(
        operatingSystem: os,
        environment: <String, String>{'ANDROID_HOME': '', ...env},
        handler: (e, a) => e == 'adb' ? throw missing(e, a) : null,
      );
      expect(r.status('adb'), 'FAIL');
      expect(r.status('Android SDK'), 'WARN');
      return r.hint('Android SDK')!;
    }

    test('macOS', () async {
      final text = await hint('macos', const <String, String>{});
      expect(text, contains(r'export ANDROID_HOME=$HOME/Library/Android/sdk'));
      expect(text, isNot(contains('setx')));
    });

    test('Linux', () async {
      final text = await hint('linux', const <String, String>{});
      expect(text, contains(r'export ANDROID_HOME=$HOME/Android/Sdk'));
      expect(text, isNot(contains('Library')));
      expect(text, isNot(contains('setx')));
    });

    test('Windows', () async {
      final text = await hint('windows', <String, String>{
        'APPDATA': r'C:\Users\me\AppData\Roaming',
      });
      expect(
        text,
        contains(r'setx ANDROID_HOME "%LOCALAPPDATA%\Android\Sdk"'),
      );
      expect(text, isNot(contains('export')));
    });

    test('every hint still names ANDROID_HOME', () async {
      for (final os in <String>['macos', 'linux', 'windows']) {
        expect(
          await hint(os, <String, String>{
            'APPDATA': r'C:\Users\me\AppData\Roaming',
          }),
          contains('ANDROID_HOME'),
          reason: os,
        );
      }
    });
  });

  group('after a flutter timeout, no more flutter calls', () {
    const timeout = Duration(milliseconds: 500);
    const skipped = 'skipped: flutter timed out';

    bool isFlutter(String e, List<String> a) => e == 'flutter';

    test('only one flutter call is made, and the others are skipped', () async {
      final r = await doctor(doctorTimeout: timeout, hang: isFlutter);

      expect(
        r.calls.where((c) => c.first == 'flutter'),
        hasLength(1),
        reason: 'the first one timed out; no second wait for the same lock',
      );
      expect(r.calls.where((c) => c.first == 'flutter').single, <String>[
        'flutter',
        '--version',
        '--machine',
      ]);
      expect(r.status('Flutter SDK'), 'WARN');
      for (final name in <String>['Custom devices', 'Perch device']) {
        expect(r.status(name), 'WARN', reason: name);
        expect(r.line(name), contains(skipped), reason: name);
        expect(r.hint(name), r.hint('Flutter SDK'),
            reason: 'the same hint as the check that timed out');
      }
      expect(r.hint('Flutter SDK'), contains('startup lock'));
    });

    test('adb, JDK 17 and Android SDK still run', () async {
      final r = await doctor(doctorTimeout: timeout, hang: isFlutter);
      expect(r.status('adb'), 'PASS');
      expect(r.status('Devices'), 'PASS');
      expect(r.status('JDK 17'), 'PASS');
      expect(r.status('Android SDK'), 'PASS');
      expect(r.calls, contains(equals(<String>['adb', 'version'])));
      expect(r.calls, contains(equals(<String>['adb', 'devices', '-l'])));
    });

    test('the exit code stays 0', () async {
      final r = await doctor(doctorTimeout: timeout, hang: isFlutter);
      expect(r.code, 0);
    });

    test('a missing perch command is not reported: it was never looked at',
        () async {
      final r = await doctor(
        doctorTimeout: timeout,
        hang: isFlutter,
        existing: <String>{'/android/sdk'}, // the perch command is gone
      );
      expect(r.status('Perch device'), 'WARN');
      expect(r.code, 0);
    });

    test('the whole run takes less than twice the timeout', () async {
      // One flutter timeout, not two stacked: a stacked pair would take 2 x
      // the timeout or more. The timeout is long so that a loaded machine's
      // scheduling noise (tens of milliseconds) is far below the margin;
      // 'only one flutter call is made' above is the exact check.
      const slow = Duration(seconds: 2);
      final watch = Stopwatch()..start();
      await doctor(doctorTimeout: slow, hang: isFlutter);
      expect(watch.elapsed, lessThan(slow * 2));
    });

    test('another FAIL still makes the exit code 1', () async {
      final r = await doctor(
        doctorTimeout: timeout,
        hang: isFlutter,
        handler: (e, a) => e == 'adb' ? throw missing(e, a) : null,
      );
      expect(r.status('adb'), 'FAIL');
      expect(r.status('Custom devices'), 'WARN');
      expect(r.code, 1);
    });

    test('a flutter that answers in time is not skipped', () async {
      final r = await doctor(doctorTimeout: const Duration(seconds: 5));
      expect(r.calls.where((c) => c.first == 'flutter').length, 2);
      expect(r.status('Custom devices'), 'PASS');
      expect(r.status('Perch device'), 'PASS');
      expect(r.out, isNot(contains(skipped)));
    });

    test('a `flutter --version` that FAILs (not a timeout) is not a skip',
        () async {
      final r = await doctor(
        doctorTimeout: const Duration(seconds: 5),
        handler: (e, a) => e == 'flutter' && a.first == '--version'
            ? ProcessResult(0, 3, '', 'boom')
            : null,
      );
      expect(r.status('Flutter SDK'), 'FAIL');
      expect(r.out, isNot(contains(skipped)));
      expect(r.calls.where((c) => c.first == 'flutter').length, 2,
          reason: 'only a timeout stops the flutter calls');
    });

    test('only custom-devices timing out: nothing left to skip', () async {
      final r = await doctor(
        doctorTimeout: timeout,
        hang: (e, a) => e == 'flutter' && a.first == 'custom-devices',
      );
      expect(r.status('Flutter SDK'), 'PASS');
      expect(r.status('Custom devices'), 'WARN');
      expect(r.calls.where((c) => c.first == 'flutter'), hasLength(2));
      expect(r.code, 0);
    });
  });

  group('a JDK lookup that times out', () {
    const timeout = Duration(milliseconds: 100);

    Future<Report> lookup() => doctor(
          projectWrapper: '7.6.3',
          doctorTimeout: timeout,
          hang: (e, a) => e == '/usr/libexec/java_home',
        );

    test('WARN: JDK lookup timed out, set PERCH_JAVA_HOME', () async {
      final r = await lookup();
      expect(r.status('JDK 17'), 'WARN');
      expect(r.line('JDK 17'), contains('JDK lookup timed out'));
      expect(
          r.hint('JDK 17'), contains('set PERCH_JAVA_HOME to a JDK 17 home'));
    });

    test('the hint is about the JDK, not flutter or adb', () async {
      final r = await lookup();
      final hint = r.hint('JDK 17')!;
      expect(hint, isNot(contains('startup lock')));
      expect(hint, isNot(contains('kill-server')));
      expect(hint, isNot(contains('flutter')));
      expect(hint, isNot(contains('adb')));
    });

    test('the other checks run and the exit code stays 0', () async {
      final r = await lookup();
      for (final name in <String>[
        'Flutter SDK',
        'adb',
        'Devices',
        'Custom devices',
        'Perch device',
        'Android SDK',
      ]) {
        expect(r.status(name), 'PASS', reason: name);
      }
      expect(r.code, 0);
    });

    test('a JDK that is not needed is not looked up at all', () async {
      final r = await doctor(
        doctorTimeout: timeout,
        hang: (e, a) => e == '/usr/libexec/java_home',
      );
      expect(r.status('JDK 17'), 'PASS');
      expect(r.line('JDK 17'), contains('not needed'));
    });
  });
}
