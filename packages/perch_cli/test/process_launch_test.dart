import 'dart:io';

import 'package:perch_cli/src/process_launch.dart';
import 'package:test/test.dart';

import 'support/prepare_rig.dart';

/// `lib/src/process_launch.dart` (T-706, and the seam for T-704/T-715):
///
/// - `bool needsShell(String executable, String os)`: whether the process
///   must be started through the shell (`runInShell: true`). Only on
///   `windows`, for Flutter's batch launcher: the bare `flutter`, and any path
///   to `flutter`, `flutter.bat` (any case, `\` or `/`). Never on POSIX.
/// - `Future<Process> startProcess(String executable, List<String> arguments,
///   {String? workingDirectory, Map<String, String>? environment})`: the
///   production starter (`Process.start`, with `runInShell: needsShell(...)`
///   for `Platform.operatingSystem`).
/// - `Future<void> killProcessTree(Process process, {required String
///   operatingSystem, required ProcessRunner runner})`: stops [process] and
///   everything it started, at once. On `windows`: `runner('taskkill',
///   ['/PID', '<pid>', '/T', '/F'])`; an exit of 128 (already gone) is fine;
///   a [ProcessException] falls back to `process.kill()`. Never SIGINT.
void main() {
  group('needsShell', () {
    const windowsShell = <String>[
      'flutter',
      'flutter.bat',
      'FLUTTER.BAT',
      r'C:\sdk\bin\flutter.bat',
      r'C:\sdk\bin\flutter.BAT',
      r'C:\sdk\bin\flutter',
      r'C:\Program Files\flutter\bin\flutter.bat',
      'C:/sdk/bin/flutter.bat',
    ];
    for (final executable in windowsShell) {
      test('windows: $executable goes through the shell', () {
        expect(needsShell(executable, 'windows'), isTrue);
      });
    }

    const windowsDirect = <String>[
      'adb',
      'adb.exe',
      r'C:\Android\platform-tools\adb.exe',
      'where',
      'taskkill',
      'taskkill.exe',
      'perch',
      'perch.exe',
      'java',
      r'C:\jdk\bin\java.exe',
      'cmd',
      'fluttering',
      'flutter-extra',
    ];
    for (final executable in windowsDirect) {
      test('windows: $executable runs directly', () {
        expect(needsShell(executable, 'windows'), isFalse);
      });
    }

    for (final os in <String>['macos', 'linux', 'android', 'ios', 'fuchsia']) {
      for (final executable in <String>[
        'flutter',
        'flutter.bat',
        '/opt/flutter/bin/flutter',
        r'C:\sdk\bin\flutter.bat',
        'adb',
      ]) {
        test('$os: $executable never needs the shell', () {
          expect(needsShell(executable, os), isFalse);
        });
      }
    }
  });

  group('killProcessTree', () {
    test('windows: one taskkill of the whole tree, no signal', () async {
      final process = FakeBuildProcess();
      final calls = <List<String>>[];
      await killProcessTree(
        process,
        operatingSystem: 'windows',
        runner: (String executable, List<String> arguments) async {
          calls.add(<String>[executable, ...arguments]);
          await process.finish(1);
          return ProcessResult(0, 0, 'SUCCESS', '');
        },
      );
      expect(calls, <List<String>>[
        <String>['taskkill', '/PID', '4343', '/T', '/F'],
      ]);
      expect(process.signals, isEmpty);
    });

    test('windows: exit 128 (already gone) is not an error', () async {
      final process = FakeBuildProcess();
      await killProcessTree(
        process,
        operatingSystem: 'windows',
        runner: (String executable, List<String> arguments) async {
          await process.finish(1);
          return ProcessResult(0, 128, '', 'not found');
        },
      );
      expect(process.signals, isEmpty);
    });

    test('windows: taskkill missing falls back to process.kill()', () async {
      final process = FakeBuildProcess();
      await killProcessTree(
        process,
        operatingSystem: 'windows',
        runner: (String executable, List<String> arguments) =>
            throw ProcessException(executable, arguments, 'not found', 2),
      );
      expect(process.signals, hasLength(1));
      expect(process.signals.single, isNot(ProcessSignal.sigint));
    });

    test('POSIX never runs taskkill', () async {
      for (final os in <String>['macos', 'linux']) {
        final process = FakeBuildProcess();
        final calls = <String>[];
        await killProcessTree(
          process,
          operatingSystem: os,
          runner: (String executable, List<String> arguments) async {
            calls.add(executable);
            return ProcessResult(0, 0, '', '');
          },
        );
        expect(calls, isEmpty, reason: os);
        expect(process.killed, isTrue, reason: os);
      }
    });
  });
}
