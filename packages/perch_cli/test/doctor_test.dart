import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart' show TestSdk, makeSdkRoot, sdk3106, sdk3500;

/// `perch doctor` runs seven checks and prints one line per check, after the
/// `Host OS:` line:
///
///   `PASS  <name>: <detail>`      (or WARN / FAIL; two spaces after the status)
///   `      Fix: <hint>`           (WARN and FAIL only)
///
/// Names, in order: `Flutter SDK`, `adb`, `Devices`, `JDK 17`,
/// `Custom devices`, `Perch device`, `Android SDK`. Everything goes to `out`;
/// exit 1 if any check FAILs, else 0. The checks keep running after a FAIL.
///
/// Pinned `run()` seams: `FileReader? readFile` and `bool Function(String)?
/// fileExists` (default: the real file system), plus the existing `environment`
/// and `projectDir`. The Flutter custom-devices config is read at
/// `customDevicesConfigPath(...)`.
const String okJson = '{"frameworkVersion":"3.50.0","channel":"stable"}';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

ProcessResult ok(String stdout) => ProcessResult(0, 0, stdout, '');
ProcessResult failed(int code, [String stderr = '']) =>
    ProcessResult(0, code, '', stderr);

/// The command the captured custom-devices config points at (the capture's
/// temp path is swapped for this one, which exists in no file system).
const String perchCommand = '/opt/perch/bin/perch';
const String capturedCommand = '/tmp/perch-test/perch';

String customDevicesConfig() => fixture('flutter/custom_devices.json')
    .replaceAll(capturedCommand, perchCommand);
const String configPath = '/home/dev/.config/custom_devices.json';

class Report {
  Report(this.code, this.out, this.err, this.calls);
  final int code;
  final String out;
  final String err;
  final List<List<String>> calls;

  List<String> get lines => out.split('\n');

  /// The `<STATUS>  <name>: ...` line of check [name], or null.
  String? line(String name) {
    for (final l in lines) {
      if (RegExp('^(PASS|WARN|FAIL)  ${RegExp.escape(name)}: ').hasMatch(l)) {
        return l;
      }
    }
    return null;
  }

  String? status(String name) => line(name)?.substring(0, 4);

  /// The hint line right under check [name].
  String? hint(String name) {
    final at = lines.indexWhere((l) => l == line(name));
    if (at == -1 || at + 1 >= lines.length) return null;
    final next = lines[at + 1];
    return next.startsWith('      Fix: ') ? next.substring(11) : null;
  }

  List<String> get statuses => lines
      .where((l) => RegExp(r'^(PASS|WARN|FAIL)  ').hasMatch(l))
      .map((l) => l.substring(0, 4))
      .toList();
}

const List<String> checkNames = <String>[
  'Flutter SDK',
  'adb',
  'Devices',
  'JDK 17',
  'Custom devices',
  'Perch device',
  'Android SDK',
];

/// Runs `perch doctor` with fakes for everything outside the process.
/// [handler] overrides single commands (return null to keep the default).
/// [path] with `/` separators: the code under test normalizes paths to `/`,
/// whatever the platform, while the temp directory has native ones.
String _slashes(String path) => path.replaceAll('\\', '/');

Future<Report> doctor({
  ProcessResult? Function(String executable, List<String> args)? handler,
  Map<String, String>? environment,
  Map<String, String> files = const <String, String>{},
  Set<String>? existing,
  String? projectWrapper = '9.5.0',
  String operatingSystem = 'macos',
  List<String> args = const <String>[],
  String? flutterRoot,
  Duration? doctorTimeout,
  bool Function(String executable, List<String> args)? hang,
  Map<String, List<String>> dirs = const <String, List<String>>{},

  /// The adb the machine has when it is not on the PATH: calls to it behave
  /// like the default fake `adb`.
  String? adb,

  /// The `resolveLinks` seam (default: follows no link).
  String Function(String path)? resolveLinks,

  /// Leave `resolveLinks` out, so `run` uses its real default.
  bool useRealLinks = false,

  /// The project's Flutter SDK (the fake root and `flutter --version`).
  TestSdk sdk = sdk3500,

  /// Files written into the project directory first (relative path -> text).
  Map<String, String> projectFiles = const <String, String>{},
}) async {
  final calls = <List<String>>[];
  final out = StringBuffer();
  final err = StringBuffer();
  final tmp = Directory.systemTemp.createTempSync('perch_doctor_');
  addTearDown(() => tmp.deleteSync(recursive: true));

  final project = Directory('${tmp.path}/project')..createSync();
  if (projectWrapper != null) {
    File('${project.path}/android/gradle/wrapper/gradle-wrapper.properties')
      ..createSync(recursive: true)
      ..writeAsStringSync(
        'distributionUrl=https\\://services.gradle.org/distributions/'
        'gradle-$projectWrapper-all.zip\n',
      );
  }
  projectFiles.forEach((path, text) {
    File('${project.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
  });
  final root = flutterRoot ?? makeSdkRoot(tmp, sdk);

  ProcessResult? defaults(String executable, List<String> a) {
    final joined = '${executable == adb ? 'adb' : executable} ${a.join(' ')}';
    if (joined == 'flutter --version --machine') {
      return ok('{"frameworkVersion":"${sdk.version}","channel":"stable"}');
    }
    if (joined == 'adb version') return ok(fixture('adb/version.txt'));
    if (joined == 'adb devices -l') return ok(fixture('adb/devices_l.txt'));
    if (joined == 'flutter custom-devices list') {
      return ok(fixture('flutter/custom_devices_list.txt'));
    }
    if (executable == 'which' || executable == 'where') return failed(1);
    return null;
  }

  final env = <String, String>{
    'HOME': '/home/dev',
    'XDG_CONFIG_HOME': '/home/dev/.config',
    'ANDROID_HOME': '/android/sdk',
    'FLUTTER_ROOT': root,
    ...?environment,
  };
  final fileMap = <String, String>{
    configPath: customDevicesConfig(),
    ...files,
  };
  final exist = existing ?? <String>{'/android/sdk', perchCommand};

  final named = <Symbol, dynamic>{
    #doctorTimeout: doctorTimeout,
    #runner: (String executable, List<String> a) async {
      calls.add(<String>[executable, ...a]);
      if (hang != null && hang(executable, a)) {
        return Completer<ProcessResult>().future; // never completes
      }
      final custom = handler == null ? null : handler(executable, a);
      if (custom != null) return custom;
      final fallback = defaults(executable, a);
      if (fallback != null) return fallback;
      return failed(127, 'unexpected command: $executable ${a.join(' ')}');
    },
    #out: out,
    #err: err,
    #operatingSystem: operatingSystem,
    #environment: env,
    #projectDir: project.path,
    // Files inside this test's temp dir (the project, the fake SDK) are real;
    // everything else comes from the maps.
    #readFile: (String path) =>
        fileMap[path] ??
        (File(path).existsSync() ? File(path).readAsStringSync() : null),
    #fileExists: (String path) =>
        exist.contains(path) ||
        (_slashes(path).startsWith(_slashes(tmp.path)) &&
            (File(path).existsSync() || Directory(path).existsSync())),
  };
  // `listDir` (M7) and `resolveLinks` (M8) are seams of `run`. Each is passed
  // whenever `run` has it, and left out while it does not, so the doctor
  // tests keep compiling. `resolveLinks` is hermetic by default (no symlink
  // of the machine the tests run on is followed).
  Future<int> invoke(Map<Symbol, dynamic> arguments) async =>
      await Function.apply(
        run,
        <Object?>[
          <String>['doctor', ...args],
        ],
        arguments,
      ) as int;
  List<String> listDirOf(String directory) =>
      dirs[directory] ?? const <String>[];
  final attempts = <Map<Symbol, dynamic>>[
    <Symbol, dynamic>{
      #listDir: listDirOf,
      if (!useRealLinks) #resolveLinks: resolveLinks ?? (String path) => path,
    },
    <Symbol, dynamic>{#listDir: listDirOf},
    <Symbol, dynamic>{},
  ];
  int? code;
  for (final extra in attempts) {
    try {
      code = await invoke(<Symbol, dynamic>{...named, ...extra});
      break;
    } on NoSuchMethodError {
      continue;
    }
  }
  return Report(code!, out.toString(), err.toString(), calls);
}

ProcessException missing(String executable, List<String> args) =>
    ProcessException(executable, args, 'not found', 2);

void main() {
  group('customDevicesConfigPath', () {
    // Flutter's own rule (flutter_tools base/config.dart, Config._configPath):
    // - macOS/Linux: the legacy `$HOME/.flutter_custom_devices.json` when that
    //   file exists, else `$XDG_CONFIG_HOME/custom_devices.json`, else
    //   `$HOME/.config/flutter/custom_devices.json`;
    // - Windows: `%APPDATA%\.flutter_custom_devices.json`.
    // The real config on this machine is ~/.config/custom_devices.json
    // (XDG_CONFIG_HOME=~/.config).
    String path(
      Map<String, String> env,
      String os, {
      Set<String> files = const <String>{},
    }) =>
        customDevicesConfigPath(
          environment: env,
          operatingSystem: os,
          fileExists: files.contains,
        );

    test('XDG_CONFIG_HOME wins on macOS and Linux', () {
      final env = <String, String>{
        'HOME': '/Users/me',
        'XDG_CONFIG_HOME': '/Users/me/.config',
      };
      expect(path(env, 'macos'), '/Users/me/.config/custom_devices.json');
      expect(path(env, 'linux'), '/Users/me/.config/custom_devices.json');
    });

    test('without XDG_CONFIG_HOME it is ~/.config/flutter/', () {
      final env = <String, String>{'HOME': '/home/me'};
      expect(
          path(env, 'linux'), '/home/me/.config/flutter/custom_devices.json');
      expect(
          path(env, 'macos'), '/home/me/.config/flutter/custom_devices.json');
    });

    test('the legacy home file wins when it exists', () {
      final env = <String, String>{
        'HOME': '/home/me',
        'XDG_CONFIG_HOME': '/home/me/.config',
      };
      expect(
        path(env, 'linux',
            files: <String>{'/home/me/.flutter_custom_devices.json'}),
        '/home/me/.flutter_custom_devices.json',
      );
    });

    test('a missing HOME falls back to the current directory', () {
      expect(
        path(<String, String>{}, 'linux'),
        './.config/flutter/custom_devices.json',
      );
    });

    test('Windows uses APPDATA and the legacy name', () {
      expect(
        path(<String, String>{'APPDATA': r'C:\Users\me\AppData\Roaming'},
            'windows'),
        r'C:\Users\me\AppData\Roaming\.flutter_custom_devices.json',
      );
    });

    test('Windows ignores XDG_CONFIG_HOME', () {
      expect(
        path(
          <String, String>{'APPDATA': r'C:\a', 'XDG_CONFIG_HOME': r'C:\x'},
          'windows',
        ),
        r'C:\a\.flutter_custom_devices.json',
      );
    });
  });

  group('the report', () {
    test('all good: seven PASS lines in order, exit 0', () async {
      final r = await doctor();
      expect(r.code, 0);
      expect(r.err, isEmpty);
      expect(r.lines.first, startsWith('Host OS:'));
      expect(r.statuses, List<String>.filled(checkNames.length, 'PASS'));
      for (final name in checkNames) {
        expect(r.line(name), isNotNull, reason: name);
      }
      final order = checkNames.map((n) => r.lines.indexOf(r.line(n)!)).toList();
      expect(order, <int>[...order]..sort());
    });

    test('PASS lines carry no fix hint', () async {
      final r = await doctor();
      expect(r.out, isNot(contains('Fix:')));
    });

    test('details: version, adb, devices, perch command', () async {
      final r = await doctor();
      expect(r.line('Flutter SDK'), contains('3.50.0'));
      expect(r.line('adb'), contains('1.0.41'));
      expect(r.line('Devices'), contains('emulator-5556'));
      expect(r.line('Perch device'), contains(perchCommand));
    });

    test('the commands it runs', () async {
      final r = await doctor();
      for (final call in <List<String>>[
        <String>['flutter', '--version', '--machine'],
        <String>['adb', 'version'],
        <String>['adb', 'devices', '-l'],
        <String>['flutter', 'custom-devices', 'list'],
      ]) {
        expect(r.calls, contains(equals(call)));
      }
    });

    test('the custom devices config is read at the computed path', () async {
      final read = <String>[];
      final tmp = Directory.systemTemp.createTempSync('perch_doctor_cfg_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final out = StringBuffer();
      await run(
        <String>['doctor'],
        runner: (String executable, List<String> a) async {
          final joined = '$executable ${a.join(' ')}';
          if (joined == 'flutter --version --machine') return ok(okJson);
          if (joined == 'adb version') return ok(fixture('adb/version.txt'));
          if (joined == 'adb devices -l') {
            return ok(fixture('adb/devices_l.txt'));
          }
          if (joined == 'flutter custom-devices list') {
            return ok(fixture('flutter/custom_devices_list.txt'));
          }
          return failed(1);
        },
        out: out,
        err: StringBuffer(),
        operatingSystem: 'linux',
        environment: <String, String>{
          'HOME': '/h',
          'XDG_CONFIG_HOME': '/xdg',
        },
        projectDir: tmp.path,
        readFile: (String path) {
          read.add(path);
          return null;
        },
        fileExists: (String path) => false,
      );
      expect(read, contains('/xdg/custom_devices.json'));
    });

    test('doctor with an extra argument exits 64 and runs nothing', () async {
      final r = await doctor(args: <String>['extra']);
      expect(r.code, 64);
      expect(r.calls, isEmpty);
    });
  });

  group('Flutter SDK (the old C4-C7)', () {
    test('success reports the version and exits 0', () async {
      final r = await doctor();
      expect(r.code, 0);
      expect(r.status('Flutter SDK'), 'PASS');
      expect(r.out, contains('3.50.0'));
    });

    test('ProcessException: FAIL naming flutter, exit 1, checks go on',
        () async {
      final r = await doctor(
        handler: (e, a) => e == 'flutter' && a.first == '--version'
            ? throw missing(e, a)
            : null,
      );
      expect(r.code, 1);
      expect(r.status('Flutter SDK'), 'FAIL');
      expect('${r.out}${r.err}'.toLowerCase(), contains('flutter'));
      expect(r.hint('Flutter SDK'), isNotNull);
      expect(r.calls, contains(equals(<String>['adb', 'version'])),
          reason: 'the other checks still run');
    });

    test('a non-zero exit: FAIL, exit 1, no version', () async {
      final r = await doctor(
        handler: (e, a) =>
            e == 'flutter' && a.first == '--version' ? failed(3, 'boom') : null,
      );
      expect(r.code, 1);
      expect(r.status('Flutter SDK'), 'FAIL');
      expect(r.out, isNot(contains('3.50.0')));
    });

    for (final entry in <String, String>{
      'malformed JSON': 'this is not json',
      'missing frameworkVersion': '{"channel":"stable"}',
      'non-string frameworkVersion': '{"frameworkVersion":3}',
      'JSON that is not an object': '[1,2,3]',
    }.entries) {
      test('${entry.key}: FAIL without throwing', () async {
        final r = await doctor(
          handler: (e, a) =>
              e == 'flutter' && a.first == '--version' ? ok(entry.value) : null,
        );
        expect(r.code, 1);
        expect(r.status('Flutter SDK'), 'FAIL');
      });
    }

    for (final entry in <String, String>{
      'a non-JSON preamble':
          'Waiting for another flutter command to release the startup '
              'lock...\n$okJson\n',
      'trailing text': '$okJson\nSome trailing notice.\n',
    }.entries) {
      test('${entry.key} is tolerated', () async {
        final r = await doctor(
          handler: (e, a) =>
              e == 'flutter' && a.first == '--version' ? ok(entry.value) : null,
        );
        expect(r.status('Flutter SDK'), 'PASS');
        expect(r.line('Flutter SDK'), contains('3.50.0'));
        expect(r.code, 0);
      });
    }

    for (final os in <String>['macos', 'linux', 'windows']) {
      test('reports the host OS $os', () async {
        final r = await doctor(operatingSystem: os);
        expect(r.lines.first, contains(os));
      });
    }

    test('reports the host OS even when flutter is missing', () async {
      final r = await doctor(
        operatingSystem: 'linux',
        handler: (e, a) => e == 'flutter' ? throw missing(e, a) : null,
      );
      expect(r.lines.first, contains('linux'));
    });
  });

  group('adb', () {
    test('missing: FAIL with a platform-tools hint, exit 1', () async {
      final r = await doctor(
        handler: (e, a) => e == 'adb' ? throw missing(e, a) : null,
      );
      expect(r.code, 1);
      expect(r.status('adb'), 'FAIL');
      expect(r.hint('adb')!.toLowerCase(), contains('platform-tools'));
      expect(r.status('Flutter SDK'), 'PASS');
    });

    test('a non-zero exit: FAIL', () async {
      final r = await doctor(
        handler: (e, a) =>
            e == 'adb' && a.first == 'version' ? failed(1, 'broken') : null,
      );
      expect(r.code, 1);
      expect(r.status('adb'), 'FAIL');
    });

    test('output that is not adb version output: FAIL', () async {
      final r = await doctor(
        handler: (e, a) =>
            e == 'adb' && a.first == 'version' ? ok('hello') : null,
      );
      expect(r.status('adb'), 'FAIL');
    });

    test('adb devices failing is only a WARN for Devices', () async {
      final r = await doctor(
        handler: (e, a) =>
            e == 'adb' && a.first == 'devices' ? failed(1, 'no server') : null,
      );
      expect(r.status('adb'), 'PASS');
      expect(r.status('Devices'), 'WARN');
      expect(r.code, 0);
    });
  });

  group('Devices', () {
    Future<Report> withDevices(String output) => doctor(
          handler: (e, a) =>
              e == 'adb' && a.first == 'devices' ? ok(output) : null,
        );

    test('none attached: WARN with a hint, exit 0', () async {
      final r = await withDevices('List of devices attached\n\n');
      expect(r.status('Devices'), 'WARN');
      expect(r.hint('Devices'), isNotNull);
      expect(r.code, 0);
    });

    test('unauthorized: WARN naming the serial and the state', () async {
      final r = await withDevices(
        'List of devices attached\nABC123\tunauthorized\n\n',
      );
      expect(r.status('Devices'), 'WARN');
      expect(r.line('Devices'), contains('ABC123'));
      expect(r.line('Devices'), contains('unauthorized'));
      expect(r.hint('Devices')!.toLowerCase(), contains('allow'));
    });

    test('offline: WARN naming it', () async {
      final r = await withDevices(
        'List of devices attached\nABC123\toffline\n\n',
      );
      expect(r.status('Devices'), 'WARN');
      expect(r.line('Devices'), contains('offline'));
    });

    test('a wireless serial is shown whole', () async {
      final r = await doctor();
      expect(
        r.line('Devices'),
        contains('adb-R5CY0000000-AbCdEf._adb-tls-connect._tcp'),
      );
    });
  });

  group('JDK 17', () {
    Directory jdk(String version) {
      final dir = Directory.systemTemp.createTempSync('perch_doctor_jdk_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/release')
          .writeAsStringSync('JAVA_VERSION="$version"\n');
      return dir;
    }

    bool askedJavaHome(Report r) =>
        r.calls.any((c) => c.first == '/usr/libexec/java_home');

    test("the project's Gradle 9.5.0 does not need it: PASS, no lookup",
        () async {
      final r = await doctor();
      expect(r.status('JDK 17'), 'PASS');
      expect(r.line('JDK 17'), contains('not needed'));
      expect(askedJavaHome(r), isFalse);
    });

    test('Gradle 7.6.3 and no JDK 17: WARN pointing at PERCH_JAVA_HOME',
        () async {
      final r = await doctor(projectWrapper: '7.6.3');
      expect(r.status('JDK 17'), 'WARN');
      expect(r.hint('JDK 17'), contains('PERCH_JAVA_HOME'));
      expect(r.code, 0, reason: 'the build proceeds without it');
    });

    test('Gradle 7.6.3 and a JDK 17 found: PASS naming it', () async {
      final home = jdk('17.0.9');
      final r = await doctor(
        projectWrapper: '7.6.3',
        handler: (e, a) =>
            e == '/usr/libexec/java_home' ? ok('${home.path}\n') : null,
      );
      expect(r.status('JDK 17'), 'PASS');
      expect(r.line('JDK 17'), contains(home.path));
    });

    test('a JDK 21 is not a JDK 17: WARN', () async {
      final home = jdk('21.0.1');
      final r = await doctor(
        projectWrapper: '7.6.3',
        handler: (e, a) =>
            e == '/usr/libexec/java_home' ? ok('${home.path}\n') : null,
      );
      expect(r.status('JDK 17'), 'WARN');
    });

    test('PERCH_JAVA_HOME is named, without a lookup', () async {
      final r = await doctor(
        projectWrapper: '7.6.3',
        environment: <String, String>{'PERCH_JAVA_HOME': '/opt/jdk17'},
      );
      expect(r.status('JDK 17'), 'PASS');
      expect(r.line('JDK 17'), contains('/opt/jdk17'));
      expect(askedJavaHome(r), isFalse);
    });

    test('without a project wrapper the SDK template decides (3.10.6)',
        () async {
      final tmp = Directory.systemTemp.createTempSync('perch_doctor_sdk_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final r = await doctor(
        projectWrapper: null,
        flutterRoot: makeSdkRoot(tmp, sdk3106),
      );
      expect(r.status('JDK 17'), 'WARN');
    });
  });

  group('Custom devices and the Perch device', () {
    test('the feature is disabled: WARN with the fix, no perch device',
        () async {
      final r = await doctor(
        handler: (e, a) => e == 'flutter' && a.first == 'custom-devices'
            ? failed(
                1,
                'Custom devices feature must be enabled. Enable using '
                '`flutter config --enable-custom-devices`.',
              )
            : null,
      );
      expect(r.status('Custom devices'), 'WARN');
      expect(r.hint('Custom devices'), contains('perch setup'));
      expect(r.status('Perch device'), 'WARN');
      expect(r.code, 0);
    });

    test('enabled but perch is not registered: WARN with perch setup',
        () async {
      final r = await doctor(
        handler: (e, a) => e == 'flutter' && a.first == 'custom-devices'
            ? ok('List of custom devices in "$configPath":\n'
                '  id: other, label: Other, enabled: true\n')
            : null,
      );
      expect(r.status('Custom devices'), 'PASS');
      expect(r.status('Perch device'), 'WARN');
      expect(r.hint('Perch device'), contains('perch setup'));
      expect(r.code, 0);
    });

    test('registered and the command exists: PASS', () async {
      final r = await doctor();
      expect(r.status('Custom devices'), 'PASS');
      expect(r.status('Perch device'), 'PASS');
    });

    test('registered but the command path is gone: FAIL, exit 1', () async {
      final r = await doctor(existing: <String>{'/android/sdk'});
      expect(r.status('Perch device'), 'FAIL');
      expect(r.line('Perch device'), contains(perchCommand));
      expect(r.hint('Perch device'), contains('perch setup'));
      expect(r.code, 1);
    });

    test('a bare `perch` command is looked up on the PATH', () async {
      final config = jsonDecode(customDevicesConfig()) as Map<String, Object?>;
      final device =
          ((config['custom-devices']! as List).single as Map<String, Object?>);
      device['runDebug'] = <String>['perch', 'android', 'run'];
      final r = await doctor(
        files: <String, String>{configPath: jsonEncode(config)},
        handler: (e, a) => e == 'which' ? ok('/usr/local/bin/perch\n') : null,
      );
      expect(r.calls, contains(equals(<String>['which', 'perch'])));
      expect(r.status('Perch device'), 'PASS');
    });

    test('a bare `perch` that is not on the PATH: FAIL', () async {
      final config = jsonDecode(customDevicesConfig()) as Map<String, Object?>;
      final device =
          ((config['custom-devices']! as List).single as Map<String, Object?>);
      device['runDebug'] = <String>['perch', 'android', 'run'];
      final r = await doctor(
        files: <String, String>{configPath: jsonEncode(config)},
      );
      expect(r.status('Perch device'), 'FAIL');
      expect(r.code, 1);
    });

    test('Windows looks a bare command up with `where`', () async {
      final config = jsonDecode(customDevicesConfig()) as Map<String, Object?>;
      final device =
          ((config['custom-devices']! as List).single as Map<String, Object?>);
      device['runDebug'] = <String>['perch', 'android', 'run'];
      final r = await doctor(
        operatingSystem: 'windows',
        environment: <String, String>{'APPDATA': r'C:\Users\me'},
        files: <String, String>{
          r'C:\Users\me\.flutter_custom_devices.json': jsonEncode(config),
        },
        handler: (e, a) => e == 'where' ? ok(r'C:\tools\perch.exe') : null,
      );
      expect(r.calls, contains(equals(<String>['where', 'perch'])));
      expect(r.status('Perch device'), 'PASS');
    });

    test('the config cannot be read: WARN, never a crash', () async {
      final r = await doctor(files: <String, String>{configPath: 'not json'});
      expect(r.status('Perch device'), 'WARN');
      expect(r.code, 0);
    });

    test('the config file is missing though the list says perch exists',
        () async {
      final r = await doctor(environment: <String, String>{
        'XDG_CONFIG_HOME': '/nowhere',
      });
      expect(r.status('Perch device'), 'WARN');
    });
  });

  group('Android SDK', () {
    test('ANDROID_HOME set and present: PASS naming it', () async {
      final r = await doctor();
      expect(r.status('Android SDK'), 'PASS');
      expect(r.line('Android SDK'), contains('/android/sdk'));
    });

    test('ANDROID_SDK_ROOT is the fallback', () async {
      final r = await doctor(
        environment: <String, String>{
          'ANDROID_HOME': '',
          'ANDROID_SDK_ROOT': '/legacy/sdk',
        },
        existing: <String>{'/legacy/sdk', perchCommand},
      );
      expect(r.status('Android SDK'), 'PASS');
      expect(r.line('Android SDK'), contains('/legacy/sdk'));
    });

    test('set but the directory is missing: WARN', () async {
      final r = await doctor(existing: <String>{perchCommand});
      expect(r.status('Android SDK'), 'WARN');
      expect(r.hint('Android SDK'), isNotNull);
    });

    test('unset but adb works on the PATH: PASS, no hint', () async {
      final r = await doctor(
        environment: <String, String>{'ANDROID_HOME': ''},
      );
      expect(r.status('adb'), 'PASS');
      expect(r.status('Android SDK'), 'PASS');
      expect(
        r.line('Android SDK'),
        contains('ANDROID_HOME not set; adb found on PATH'),
      );
      expect(r.hint('Android SDK'), isNull);
      expect(r.code, 0);
    });

    test('unset and adb is missing too: WARN with an export hint', () async {
      final r = await doctor(
        environment: <String, String>{'ANDROID_HOME': ''},
        handler: (e, a) => e == 'adb' ? throw missing(e, a) : null,
      );
      expect(r.status('adb'), 'FAIL');
      expect(r.status('Android SDK'), 'WARN');
      expect(r.hint('Android SDK'), contains('ANDROID_HOME'));
    });

    test('unset and adb not responding: no PASS claim', () async {
      final r = await doctor(
        environment: <String, String>{'ANDROID_HOME': ''},
        doctorTimeout: const Duration(milliseconds: 30),
        hang: (e, a) => e == 'adb' && a.first == 'version',
      );
      expect(r.status('adb'), 'WARN');
      expect(r.status('Android SDK'), 'WARN');
    });
  });

  group('doctorTimeout', () {
    const short = Duration(milliseconds: 40);
    const flutterHint =
        'timed out; another flutter command may hold the startup lock';
    const adbHint = 'adb did not respond; try `adb kill-server`';

    test('flutter --version hangs: WARN, the rest still runs, exit 0',
        () async {
      final r = await doctor(
        doctorTimeout: short,
        hang: (e, a) => e == 'flutter' && a.first == '--version',
      );
      expect(r.status('Flutter SDK'), 'WARN');
      expect(r.hint('Flutter SDK'), contains(flutterHint));
      for (final name in <String>['adb', 'Devices', 'Android SDK']) {
        expect(r.status(name), 'PASS', reason: name);
      }
      // The same startup lock would hold the next flutter call too: skipped
      // (see doctor_hardening_test.dart).
      expect(r.status('Custom devices'), 'WARN');
      expect(r.code, 0);
    });

    test('flutter custom-devices list hangs: WARN with the flutter hint',
        () async {
      final r = await doctor(
        doctorTimeout: short,
        hang: (e, a) => e == 'flutter' && a.first == 'custom-devices',
      );
      expect(r.status('Custom devices'), 'WARN');
      expect(r.hint('Custom devices'), contains(flutterHint));
      expect(r.status('Perch device'), isNot('FAIL'));
      expect(r.status('Flutter SDK'), 'PASS');
      expect(r.status('adb'), 'PASS');
      expect(r.code, 0);
    });

    test('adb version hangs: WARN with the adb hint', () async {
      final r = await doctor(
        doctorTimeout: short,
        hang: (e, a) => e == 'adb' && a.first == 'version',
      );
      expect(r.status('adb'), 'WARN');
      expect(r.hint('adb'), contains(adbHint));
      expect(r.status('Flutter SDK'), 'PASS');
      expect(r.status('Devices'), 'PASS');
      expect(r.code, 0);
    });

    test('adb devices hangs: Devices WARN with the adb hint', () async {
      final r = await doctor(
        doctorTimeout: short,
        hang: (e, a) => e == 'adb' && a.first == 'devices',
      );
      expect(r.status('adb'), 'PASS');
      expect(r.status('Devices'), 'WARN');
      expect(r.hint('Devices'), contains(adbHint));
      expect(r.code, 0);
    });

    test('everything hangs: all WARN, never a crash, exit 0', () async {
      final r = await doctor(
        doctorTimeout: short,
        hang: (e, a) => e == 'flutter' || e == 'adb',
      );
      expect(r.status('Flutter SDK'), 'WARN');
      expect(r.status('adb'), 'WARN');
      expect(r.status('Devices'), 'WARN');
      expect(r.status('Custom devices'), 'WARN');
      expect(r.code, 0);
    });

    test('a hang plus another FAIL still exits 1', () async {
      final r = await doctor(
        doctorTimeout: short,
        hang: (e, a) => e == 'flutter' && a.first == '--version',
        handler: (e, a) => e == 'adb' ? throw missing(e, a) : null,
      );
      expect(r.status('Flutter SDK'), 'WARN');
      expect(r.status('adb'), 'FAIL');
      expect(r.code, 1);
    });

    test('a call that finishes in time is not affected', () async {
      final r = await doctor(doctorTimeout: const Duration(seconds: 5));
      expect(r.statuses, List<String>.filled(checkNames.length, 'PASS'));
      expect(r.code, 0);
    });
  });

  group('exit code and hints', () {
    test('WARN only: exit 0', () async {
      final r = await doctor(
        environment: <String, String>{'ANDROID_HOME': ''},
        handler: (e, a) => e == 'adb' && a.first == 'devices'
            ? ok('List of devices attached\n\n')
            : null,
      );
      expect(r.statuses, contains('WARN'));
      expect(r.statuses, isNot(contains('FAIL')));
      expect(r.code, 0);
    });

    test('a single FAIL: exit 1', () async {
      final r = await doctor(existing: <String>{'/android/sdk'});
      expect(r.statuses.where((s) => s == 'FAIL'), hasLength(1));
      expect(r.code, 1);
    });

    test('several FAILs: exit 1, every one with a hint', () async {
      final r = await doctor(
        handler: (e, a) => e == 'adb'
            ? throw missing(e, a)
            : e == 'flutter' && a.first == '--version'
                ? throw missing(e, a)
                : null,
      );
      expect(r.code, 1);
      for (final name in <String>['Flutter SDK', 'adb']) {
        expect(r.status(name), 'FAIL');
        expect(r.hint(name), isNotNull, reason: name);
      }
    });

    test('every WARN and FAIL line has a hint, every PASS has none', () async {
      final r = await doctor(
        environment: <String, String>{'ANDROID_HOME': ''},
        existing: <String>{perchCommand},
        handler: (e, a) => e == 'adb' && a.first == 'devices'
            ? ok('List of devices attached\nABC\toffline\n\n')
            : null,
      );
      for (final name in checkNames) {
        final status = r.status(name);
        expect(status, isNotNull, reason: name);
        if (status == 'PASS') {
          expect(r.hint(name), isNull, reason: name);
        } else {
          expect(r.hint(name), isNotEmpty, reason: name);
        }
      }
    });
  });
}
