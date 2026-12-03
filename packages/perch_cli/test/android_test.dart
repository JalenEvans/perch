import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

const String _vmLine = 'The Dart VM service is listening on';

class Call {
  Call(this.executable, this.arguments);
  final String executable;
  final List<String> arguments;

  @override
  String toString() => '$executable ${arguments.join(' ')}';
}

/// A hand-written [Process] whose stdout is driven by the test.
class FakeProcess implements Process {
  final StreamController<List<int>> _stdout = StreamController<List<int>>();
  final Completer<int> _exit = Completer<int>();
  bool killed = false;

  void emit(String text) => _stdout.add(utf8.encode(text));

  /// Makes the stdout stream emit an error event, as a broken pipe would.
  void emitError(Object error) => _stdout.addError(error);

  /// Ends the stream and the process, as if adb logcat exited by itself.
  void finish([int code = 0]) {
    unawaited(_stdout.close());
    if (!_exit.isCompleted) _exit.complete(code);
  }

  @override
  Stream<List<int>> get stdout => _stdout.stream;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  Future<int> get exitCode => _exit.future;

  @override
  int get pid => 4242;

  @override
  bool kill([ProcessSignal signal = ProcessSignal.sigterm]) {
    killed = true;
    finish(-15);
    return true;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

ProcessResult ok([String stdout = '']) => ProcessResult(0, 0, stdout, '');

ProcessResult failed([int code = 1, String stderr = 'adb: error']) =>
    ProcessResult(0, code, '', stderr);

class Rig {
  Rig({this.handler});

  /// Decides the result of each runner call. May throw.
  final ProcessResult Function(Call call)? handler;

  final List<Call> calls = <Call>[];
  final List<Call> starts = <Call>[];

  /// How many runner calls had happened when the starter was invoked.
  final List<int> runnerCallsAtStart = <int>[];
  final FakeProcess process = FakeProcess();
  final Completer<void> terminate = Completer<void>();
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  Future<ProcessResult> _runner(
      String executable, List<String> arguments) async {
    final call = Call(executable, arguments);
    calls.add(call);
    final h = handler;
    return h == null ? ok() : h(call);
  }

  ProcessStarter get _starter =>
      (String executable, List<String> arguments) async {
        runnerCallsAtStart.add(calls.length);
        starts.add(Call(executable, arguments));
        return process;
      };

  Future<int> go(List<String> args, {Duration? bannerTimeout}) {
    return run(
      args,
      runner: _runner,
      out: out,
      err: err,
      operatingSystem: 'macos',
      // Hermetic: no ANDROID_HOME, so adb is the bare `adb`, never one found
      // on the machine the tests run on.
      environment: const <String, String>{},
      listDir: (String directory) => const <String>[],
      fileExists: (String path) => false,
      starter: _starter,
      terminate: terminate.future,
      bannerTimeout: bannerTimeout,
    ).timeout(const Duration(seconds: 5));
  }

  List<String> get outLines => const LineSplitter()
      .convert(out.toString())
      .where((l) => l.trim().isNotEmpty)
      .toList();

  List<List<String>> get runnerArgs => calls.map((c) => c.arguments).toList();
}

Future<void> until(bool Function() condition) async {
  for (var i = 0; i < 200; i++) {
    if (condition()) return;
    await Future<void>.delayed(Duration.zero);
  }
  fail('condition was never met');
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

const String _devicesHeader = 'List of devices attached\n';

ProcessResult devices(String body) => ok('$_devicesHeader$body\n');

void main() {
  group('constants', () {
    test('shell identity and bundle paths', () {
      expect(kShellPackage, 'dev.perch.shell');
      expect(kShellActivity, 'dev.perch.shell/.MainActivity');
      expect(kAppKernelPath, 'files/perch/kernel_blob.bin');
      expect(kForwardReadyMarker, 'perch: forwarding ready');
    });
  });

  group('adbArgs', () {
    test('prefixes -s <serial> when given', () {
      expect(
        adbArgs(<String>['devices'], serial: 'emu-1'),
        <String>['-s', 'emu-1', 'devices'],
      );
    });

    test('returns the args unchanged without a serial', () {
      expect(adbArgs(<String>['shell', 'ls']), <String>['shell', 'ls']);
    });
  });

  group('parseVmServiceLine', () {
    final matches = <String, String>{
      '$_vmLine http://127.0.0.1:43523/abc123=/':
          'http://127.0.0.1:43523/abc123=/',
      'I/flutter ( 1234): $_vmLine http://127.0.0.1:43523/Xy9Z_a=/':
          'http://127.0.0.1:43523/Xy9Z_a=/',
      '$_vmLine http://[::1]:38141/auth=/': 'http://[::1]:38141/auth=/',
      '$_vmLine http://127.0.0.1:5000': 'http://127.0.0.1:5000',
      '$_vmLine http://127.0.0.1:5000/x=/  \r': 'http://127.0.0.1:5000/x=/',
      '04-01 12:00:00.123  1234  1260 I flutter : $_vmLine '
          'http://127.0.0.1:1/tok=/': 'http://127.0.0.1:1/tok=/',
    };
    matches.forEach((line, url) {
      test('finds $url', () {
        expect(parseVmServiceLine(line), Uri.parse(url));
      });
    });

    for (final noise in <String>[
      '',
      'I/flutter ( 1234): Hello world',
      '$_vmLine ',
      'The Dart VM service is not listening',
      'http://127.0.0.1:43523/abc=/',
    ]) {
      test('returns null for "$noise"', () {
        expect(parseVmServiceLine(noise), isNull);
      });
    }
  });

  group('android ping', () {
    test('exits 0 when a device is attached', () async {
      final rig = Rig(handler: (_) => devices('emulator-5554\tdevice\n'));
      expect(await rig.go(<String>['android', 'ping']), 0);
      expect(rig.runnerArgs, <List<String>>[
        <String>['devices'],
      ]);
      expect(rig.calls.single.executable, 'adb');
    });

    test('ignores adb daemon noise lines', () async {
      final rig = Rig(
        handler: (_) => ok(
          '* daemon not running; starting now at tcp:5037\n'
          '* daemon started successfully\n'
          '${_devicesHeader}R58M12345\tdevice\n\n',
        ),
      );
      expect(await rig.go(<String>['android', 'ping']), 0);
    });

    test('with --serial: exits 0 when that id is attached', () async {
      final rig = Rig(
        handler: (_) => devices('other-1\tdevice\nemu-1\tdevice\n'),
      );
      expect(
        await rig.go(<String>['android', '--serial', 'emu-1', 'ping']),
        0,
      );
      expect(rig.runnerArgs.single, <String>['-s', 'emu-1', 'devices']);
    });

    test('with --serial: exits 1 when only another id is attached', () async {
      final rig = Rig(handler: (_) => devices('other-1\tdevice\n'));
      expect(
        await rig.go(<String>['android', '--serial', 'emu-1', 'ping']),
        1,
      );
    });

    final noTarget = <String, String>{
      'no devices': '',
      'offline only': 'emulator-5554\toffline\n',
      'unauthorized only': 'R58M12345\tunauthorized\n',
    };
    noTarget.forEach((name, body) {
      test('exits 1 with $name', () async {
        final rig = Rig(handler: (_) => devices(body));
        expect(await rig.go(<String>['android', 'ping']), 1);
      });
    });

    test('exits 1 when adb exits non-zero', () async {
      final rig = Rig(handler: (_) => failed());
      expect(await rig.go(<String>['android', 'ping']), 1);
    });

    test('ProcessException exits 1 with a message, no throw', () async {
      final rig = Rig(
        handler: (call) =>
            throw ProcessException(call.executable, call.arguments, 'nope', 2),
      );
      expect(await rig.go(<String>['android', 'ping']), 1);
      expect('${rig.out}${rig.err}', isNotEmpty);
    });
  });

  group('android ping with multiple devices', () {
    const two = 'emu-1\tdevice\nR58M12345\tdevice\n';

    test('two ready devices and no --serial: exit 1, err mentions --serial',
        () async {
      final rig = Rig(handler: (_) => devices(two));
      expect(await rig.go(<String>['android', 'ping']), 1);
      expect(rig.err.toString(), contains('--serial'));
    });

    test('two ready devices with a matching --serial: exit 0', () async {
      final rig = Rig(handler: (_) => devices(two));
      expect(
        await rig.go(<String>['android', '--serial', 'R58M12345', 'ping']),
        0,
      );
    });

    test('one ready device and no --serial: still exit 0', () async {
      final rig = Rig(handler: (_) => devices('emu-1\tdevice\n'));
      expect(await rig.go(<String>['android', 'ping']), 0);
    });

    test('one ready plus one offline device and no --serial: exit 0', () async {
      final rig = Rig(
        handler: (_) => devices('emu-1\tdevice\nR58M12345\toffline\n'),
      );
      expect(await rig.go(<String>['android', 'ping']), 0);
    });
  });

  group('android uninstall', () {
    // `perch android uninstall` first asks `adb shell pm path <pkg>`: exit 0
    // with `package:` output means installed. Anything else means there is
    // nothing to clean: silent exit 0 and NO run-as call.
    final pmPathCall = <String>['shell', 'pm', 'path', kShellPackage];
    final rmCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'rm',
      '-f',
      kAppKernelPath,
    ];

    final cleanCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'rm',
      '-rf',
      'files/perch/res',
      'files/perch/kernel.shell',
    ];

    bool isPmPath(Call call) =>
        call.arguments.contains('pm') && call.arguments.contains('path');

    ProcessResult installed(Call call) => isPmPath(call)
        ? ok('package:/data/app/~~x/$kShellPackage-y/base.apk\n')
        : ok();

    test('removes the kernel, then the assets and version stamp, exits 0',
        () async {
      final rig = Rig(handler: installed);
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(rig.runnerArgs, <List<String>>[pmPathCall, rmCall, cleanCall]);
    });

    test('a failing asset and stamp cleanup exits 1', () async {
      final rig = Rig(
        handler: (call) =>
            call.arguments.contains('-rf') ? failed() : installed(call),
      );
      expect(await rig.go(<String>['android', 'uninstall']), 1);
      expect(rig.runnerArgs, <List<String>>[pmPathCall, rmCall, cleanCall]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('is repeatable: a second run also exits 0', () async {
      final rig = Rig(handler: installed);
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(await rig.go(<String>['android', 'uninstall']), 0);
    });

    test('a run-as failure other than "unknown package" exits 1', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('run-as')
            ? failed(1, 'run-as: package not debuggable: $kShellPackage')
            : installed(call),
      );
      expect(await rig.go(<String>['android', 'uninstall']), 1);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a package that is not installed: silent exit 0, no run-as call',
        () async {
      final rig = Rig(handler: (call) => isPmPath(call) ? failed(1, '') : ok());
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(rig.runnerArgs, <List<String>>[pmPathCall]);
      expect(rig.err.toString(), isEmpty);
      expect(rig.out.toString(), isEmpty);
    });

    for (final entry in <String, ProcessResult>{
      'exit 0 and no output': ok(),
      'exit 0 and blank output': ok('\n'),
      'exit 0 without a package: line': ok('Error: something\n'),
      'exit 1 with package: output': ProcessResult(0, 1, 'package:/x', ''),
      'exit 1 and an error': ProcessResult(0, 1, '', 'error: no devices'),
    }.entries) {
      test('pm path with ${entry.key} counts as not installed', () async {
        final rig = Rig(
          handler: (call) => isPmPath(call) ? entry.value : ok(),
        );
        expect(await rig.go(<String>['android', 'uninstall']), 0);
        expect(rig.runnerArgs, <List<String>>[pmPathCall]);
        expect(rig.err.toString(), isEmpty);
      });
    }

    test('a split install (several package: lines) counts as installed',
        () async {
      final rig = Rig(
        handler: (call) => isPmPath(call)
            ? ok(
                'package:/data/app/x/base.apk\npackage:/data/app/x/split.apk\n')
            : ok(),
      );
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(rig.runnerArgs, <List<String>>[pmPathCall, rmCall, cleanCall]);
    });

    test('"unknown package" from run-as (a race) is success, silently',
        () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('run-as')
            ? failed(1, 'run-as: unknown package: $kShellPackage')
            : installed(call),
      );
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(rig.err.toString(), isEmpty);
      expect(rig.runnerArgs.first, pmPathCall);
    });

    test('"unknown package" on the second run-as is success too', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('-rf')
            ? failed(1, 'run-as: unknown package: $kShellPackage')
            : installed(call),
      );
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(rig.err.toString(), isEmpty);
    });

    test('--serial prefixes the pm path call', () async {
      final rig = Rig(handler: installed);
      expect(
        await rig.go(<String>['android', '--serial', 'emu-1', 'uninstall']),
        0,
      );
      expect(rig.runnerArgs.first, <String>['-s', 'emu-1', ...pmPathCall]);
    });

    test('a missing adb is an error, not "not installed"', () async {
      final rig = Rig(
        handler: (call) => isPmPath(call)
            ? throw ProcessException(call.executable, call.arguments, 'nope', 2)
            : ok(),
      );
      expect(await rig.go(<String>['android', 'uninstall']), 1);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('adb uninstall is never called', () async {
      final rig = Rig(handler: installed);
      await rig.go(<String>['android', 'uninstall']);
      expect(
        rig.runnerArgs
            .any((a) => a.contains('uninstall') && a.first != 'shell'),
        isFalse,
      );
    });
  });

  group('android forward', () {
    test('forwards, prints the marker, then waits', () async {
      final rig = Rig();
      var completed = false;
      final done = rig.go(<String>['android', 'forward', '8100', '8101']).then(
        (c) {
          completed = true;
          return c;
        },
      );
      await until(() => rig.out.toString().contains(kForwardReadyMarker));
      await settle();

      expect(rig.runnerArgs, <List<String>>[
        <String>['forward', 'tcp:8100', 'tcp:8101'],
      ]);
      expect(completed, isFalse);

      rig.terminate.complete();
      expect(await done, 0);
    });

    test('removes the forward on terminate and exits 0', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'forward', '8100', '8101']);
      await until(() => rig.out.toString().contains(kForwardReadyMarker));
      expect(
        rig.runnerArgs.where((a) => a.contains('--remove')),
        isEmpty,
        reason: 'must not remove before terminate',
      );

      rig.terminate.complete();
      expect(await done, 0);
      expect(rig.runnerArgs, <List<String>>[
        <String>['forward', 'tcp:8100', 'tcp:8101'],
        <String>['forward', '--remove', 'tcp:8100'],
      ]);
    });

    test('adb failure exits 1 without the marker', () async {
      final rig = Rig(handler: (_) => failed());
      expect(await rig.go(<String>['android', 'forward', '8100', '8101']), 1);
      expect(rig.out.toString(), isNot(contains(kForwardReadyMarker)));
      expect(rig.err.toString(), isNotEmpty);
    });
  });

  group('usage errors', () {
    final cases = <List<String>>[
      <String>['android'],
      <String>['android', 'bogus'],
      <String>['android', '--bogus', 'ping'],
      <String>['android', '--serial'],
      <String>['android', 'install'],
      <String>['android', 'forward'],
      <String>['android', 'forward', '8100'],
      <String>['android', 'forward', 'abc', '8101'],
      <String>['android', 'forward', '8100', 'xyz'],
    ];
    for (final args in cases) {
      test('$args exits 64 and touches nothing', () async {
        final rig = Rig();
        expect(await rig.go(args), 64);
        expect(rig.calls, isEmpty);
        expect(rig.starts, isEmpty);
        expect(rig.err.toString(), isNotEmpty);
      });
    }
  });
}
