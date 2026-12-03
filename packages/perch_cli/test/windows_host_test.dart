import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart';

/// Windows host behaviour of what already exists, proven with an injected
/// `operatingSystem` (T-707, T-708, T-709): the shell cache root, the config
/// path of Flutter's custom devices, `isStrictlyInside` with Windows-style
/// paths (it must treat absolute paths lexically, whatever the host: the
/// prune of old builds depends on it), and the first line of `where`.
///
/// Needs `lib/src/host_env.dart` (see path_helpers_test.dart) for the
/// case-insensitive environment on Windows.
void main() {
  group('isStrictlyInside with Windows-style paths', () {
    const inside = <List<String>>[
      <String>[r'C:\Users\me\.perch\shells\abc', r'C:\Users\me\.perch\shells'],
      <String>[r'C:\Users\me\.perch\shells\abc\perch_shell', r'C:\Users\me'],
      <String>['C:/Users/me/.perch/shells\\abc', r'C:\Users\me\.perch\shells'],
      <String>[r'c:\Users\me\x', r'C:\Users\me'],
      <String>[r'C:\Users\me\x', r'c:\Users\me'],
      <String>[r'C:\a\b', r'C:\a\'],
      <String>[r'C:\x', r'C:\'],
      <String>[r'\\server\share\a', r'\\server\share'],
    ];
    for (final c in inside) {
      test('${c[0]} is inside ${c[1]}', () {
        expect(isStrictlyInside(c[0], c[1]), isTrue);
      });
    }

    const outside = <List<String>>[
      <String>[r'C:\Users\me', r'C:\Users\me'],
      <String>[r'C:\Users\me\', r'C:\Users\me'],
      <String>[r'C:\Users\me2\x', r'C:\Users\me'],
      <String>[r'C:\Users\me\..\other', r'C:\Users\me'],
      <String>[r'C:\Users\me\x\..\..\y', r'C:\Users\me'],
      <String>[r'D:\Users\me\x', r'C:\Users\me'],
      <String>[r'C:\Users', r'C:\Users\me'],
      <String>[r'C:\', r'C:\x'],
    ];
    for (final c in outside) {
      test('${c[0]} is not inside ${c[1]}', () {
        expect(isStrictlyInside(c[0], c[1]), isFalse);
      });
    }

    test('POSIX paths keep their rules, case included', () {
      expect(isStrictlyInside('/a/b', '/a'), isTrue);
      expect(isStrictlyInside('/a', '/a'), isFalse);
      expect(isStrictlyInside('/ab', '/a'), isFalse);
      expect(isStrictlyInside('/A/b', '/a'), isFalse);
    });

    test('relative paths are still made absolute against the cwd', () {
      expect(isStrictlyInside('cache/x', 'cache'), isTrue);
      expect(isStrictlyInside('cache', 'cache/x'), isFalse);
    });
  });

  group('the Flutter custom devices config path on Windows', () {
    String path(Map<String, String> env) => customDevicesConfigPath(
          environment: env,
          operatingSystem: 'windows',
          fileExists: (_) => false,
        );

    test('APPDATA, in whatever case the environment spells it', () {
      expect(
        path(<String, String>{'AppData': r'C:\Users\me\AppData\Roaming'}),
        r'C:\Users\me\AppData\Roaming\.flutter_custom_devices.json',
      );
      expect(
        path(<String, String>{'appdata': r'C:\a'}),
        r'C:\a\.flutter_custom_devices.json',
      );
    });
  });

  group('the shell cache root on Windows', () {
    Future<(int, ShellRig)> build(
      String os,
      Map<String, String> Function(ShellRig rig) env,
    ) async {
      final rig = await ShellRig.create();
      rig.cacheRootOverride = '${rig.home}/.perch/shells';
      rig.putApk();
      final code = await run(
        <String>['shell', 'build'],
        runner: rig.runnerFn,
        buildRunner: rig.buildRunnerFn,
        out: rig.out,
        err: rig.err,
        operatingSystem: os,
        environment: env(rig),
        shellTemplate: shellTemplate,
        hostPid: 777,
        lockPollInterval: Duration.zero,
        listDir: noDirectories,
        fileExists: noFiles,
      ).timeout(const Duration(seconds: 20));
      return (code, rig);
    }

    test('is <USERPROFILE>/.perch/shells, and HOME is ignored', () async {
      final (code, rig) = await build(
        'windows',
        (rig) => <String, String>{
          'USERPROFILE': rig.home,
          'HOME': '/somewhere/else',
          'FLUTTER_ROOT': rig.sdkRoot,
        },
      );
      expect(code, 0, reason: rig.err.toString());
      expect(rig.outLines, contains(rig.apkPath));
      expect(rig.builds, isEmpty, reason: 'a cache hit under USERPROFILE');
    });

    test('the variable name may be in any case', () async {
      final (code, rig) = await build(
        'windows',
        (rig) => <String, String>{
          'UserProfile': rig.home,
          'FLUTTER_ROOT': rig.sdkRoot,
        },
      );
      expect(code, 0, reason: rig.err.toString());
      expect(rig.outLines, contains(rig.apkPath));
    });

    test('only HOME set: exit 1, and the message names USERPROFILE', () async {
      final (code, rig) = await build(
        'windows',
        (rig) => <String, String>{
          'HOME': rig.home,
          'FLUTTER_ROOT': rig.sdkRoot,
        },
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('USERPROFILE'));
      expect(rig.err.toString(), isNot(contains('HOME')));
    });

    test('an empty USERPROFILE counts as unset', () async {
      final (code, rig) = await build(
        'windows',
        (rig) => <String, String>{
          'USERPROFILE': '',
          'FLUTTER_ROOT': rig.sdkRoot,
        },
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('USERPROFILE'));
    });

    for (final os in <String>['macos', 'linux']) {
      test('$os: <HOME>/.perch/shells, USERPROFILE is ignored', () async {
        final (code, rig) = await build(
          os,
          (rig) => <String, String>{
            'HOME': rig.home,
            'USERPROFILE': r'C:\Users\other',
            'FLUTTER_ROOT': rig.sdkRoot,
          },
        );
        expect(code, 0, reason: rig.err.toString());
        expect(rig.outLines, contains(rig.apkPath));
      });

      test('$os: only USERPROFILE set: exit 1, and the message names HOME',
          () async {
        final (code, rig) = await build(
          os,
          (rig) => <String, String>{
            'USERPROFILE': rig.home,
            'FLUTTER_ROOT': rig.sdkRoot,
          },
        );
        expect(code, 1);
        expect(rig.err.toString(), contains('HOME'));
        expect(rig.err.toString(), isNot(contains('USERPROFILE')));
      });

      test('$os: a lower-case "home" is not HOME', () async {
        final (code, _) = await build(
          os,
          (rig) => <String, String>{
            'home': rig.home,
            'FLUTTER_ROOT': rig.sdkRoot,
          },
        );
        expect(code, 1);
      });
    }
  });

  group('where output (T-709)', () {
    Future<String?> locate(String stdout, {String os = 'windows'}) =>
        locateFlutterRoot(
          env: const <String, String>{},
          runner: (String executable, List<String> arguments) async {
            expect(executable, os == 'windows' ? 'where' : 'which');
            return ProcessResult(0, 0, stdout, '');
          },
          operatingSystem: os,
        );

    test('CRLF and several lines: the first one counts', () async {
      expect(
        await locate(
          'C:\\sdk\\flutter\\bin\\flutter.bat\r\n'
          'C:\\old\\flutter\\bin\\flutter\r\n',
        ),
        r'C:\sdk\flutter',
      );
    });

    test('a blank first line and padding are skipped', () async {
      expect(
        await locate('\r\n  C:\\sdk\\flutter\\bin\\flutter.bat  \r\n'),
        r'C:\sdk\flutter',
      );
    });

    test('LF on a POSIX host', () async {
      expect(
        await locate(
          '/opt/flutter/bin/flutter\n/usr/local/bin/flutter\n',
          os: 'linux',
        ),
        '/opt/flutter',
      );
    });
  });
}
