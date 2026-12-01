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

Future<Directory> bundleDir({bool withKernel = true}) async {
  final dir = await Directory.systemTemp.createTemp('perch_cli_test_');
  addTearDown(() => dir.delete(recursive: true));
  if (withKernel) {
    File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
  }
  File('${dir.path}/vm_snapshot_data').writeAsStringSync('vm');
  File('${dir.path}/isolate_snapshot_data').writeAsStringSync('isolate');
  return dir;
}

void main() {
  group('constants', () {
    test('shell identity and bundle paths', () {
      expect(kShellPackage, 'dev.perch.shell');
      expect(kShellActivity, 'dev.perch.shell/.MainActivity');
      expect(kStagingPath, '/data/local/tmp/perch_kernel_blob.bin');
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

  group('D8 parseVmServiceLine', () {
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

  group('D1/D2 android ping', () {
    test('D1 exits 0 when a device is attached', () async {
      final rig = Rig(handler: (_) => devices('emulator-5554\tdevice\n'));
      expect(await rig.go(<String>['android', 'ping']), 0);
      expect(rig.runnerArgs, <List<String>>[
        <String>['devices'],
      ]);
      expect(rig.calls.single.executable, 'adb');
    });

    test('D1 ignores adb daemon noise lines', () async {
      final rig = Rig(
        handler: (_) => ok(
          '* daemon not running; starting now at tcp:5037\n'
          '* daemon started successfully\n'
          '${_devicesHeader}R58M12345\tdevice\n\n',
        ),
      );
      expect(await rig.go(<String>['android', 'ping']), 0);
    });

    test('D1 with --serial: exits 0 when that id is attached', () async {
      final rig = Rig(
        handler: (_) => devices('other-1\tdevice\nemu-1\tdevice\n'),
      );
      expect(
        await rig.go(<String>['android', '--serial', 'emu-1', 'ping']),
        0,
      );
      expect(rig.runnerArgs.single, <String>['-s', 'emu-1', 'devices']);
    });

    test('D2 with --serial: exits 1 when only another id is attached',
        () async {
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
      test('D2 exits 1 with $name', () async {
        final rig = Rig(handler: (_) => devices(body));
        expect(await rig.go(<String>['android', 'ping']), 1);
      });
    });

    test('D2 exits 1 when adb exits non-zero', () async {
      final rig = Rig(handler: (_) => failed());
      expect(await rig.go(<String>['android', 'ping']), 1);
    });

    test('D2 ProcessException exits 1 with a message, no throw', () async {
      final rig = Rig(
        handler: (call) =>
            throw ProcessException(call.executable, call.arguments, 'nope', 2),
      );
      expect(await rig.go(<String>['android', 'ping']), 1);
      expect('${rig.out}${rig.err}', isNotEmpty);
    });
  });

  group('M2 ping with multiple devices', () {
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

  group('D3-D5 android install', () {
    List<String> pushCall(Directory dir) => <String>[
          'push',
          '${dir.path}/kernel_blob.bin',
          kStagingPath,
        ];
    final mkdirCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'mkdir',
      '-p',
      'files/perch',
    ];
    final cpCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'cp',
      kStagingPath,
      kAppKernelPath,
    ];
    final cleanupCall = <String>['shell', 'rm', '-f', kStagingPath];

    /// Fails exactly the runner call whose arguments equal [target].
    ProcessResult Function(Call) failOn(List<String> target) {
      return (call) => call.arguments.join('\u0000') == target.join('\u0000')
          ? failed()
          : ok();
    }

    test('D3 stages via /data/local/tmp then copies with run-as', () async {
      final dir = await bundleDir();
      final rig = Rig();
      final code = await rig.go(<String>['android', 'install', dir.path]);
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        pushCall(dir),
        mkdirCall,
        cpCall,
        cleanupCall,
      ]);
      expect(rig.calls.every((c) => c.executable == 'adb'), isTrue);
    });

    test('D4 never pushes the snapshot files', () async {
      final dir = await bundleDir();
      final rig = Rig();
      await rig.go(<String>['android', 'install', dir.path]);
      final all = rig.runnerArgs.expand((a) => a).join(' ');
      expect(all, isNot(contains('vm_snapshot_data')));
      expect(all, isNot(contains('isolate_snapshot_data')));
    });

    test('D5 missing kernel_blob.bin exits 1 with no adb call', () async {
      final dir = await bundleDir(withKernel: false);
      final rig = Rig();
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.calls, isEmpty);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('D5 nonexistent localPath exits 1 with no adb call', () async {
      final dir = await bundleDir();
      final rig = Rig();
      final missing = '${dir.path}/does_not_exist';
      expect(await rig.go(<String>['android', 'install', missing]), 1);
      expect(rig.calls, isEmpty);
    });

    test('A-001 push failure exits 1 and stops (no further calls)', () async {
      final dir = await bundleDir();
      final rig = Rig(handler: failOn(pushCall(dir)));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[pushCall(dir)]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('A-001 run-as mkdir failure exits 1, skips cp, still cleans up',
        () async {
      final dir = await bundleDir();
      final rig = Rig(handler: failOn(mkdirCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        pushCall(dir),
        mkdirCall,
        cleanupCall,
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('A-001 run-as cp failure exits 1 and still cleans up', () async {
      final dir = await bundleDir();
      final rig = Rig(handler: failOn(cpCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        pushCall(dir),
        mkdirCall,
        cpCall,
        cleanupCall,
      ]);
    });

    test('A-001 cleanup failure after success still exits 0', () async {
      final dir = await bundleDir();
      final rig = Rig(handler: failOn(cleanupCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, hasLength(4));
    });

    test('A-001 cp failure stays exit 1 even if cleanup also fails', () async {
      final dir = await bundleDir();
      final rig = Rig(
        handler: (call) {
          final joined = call.arguments.join('\u0000');
          return joined == cpCall.join('\u0000') ||
                  joined == cleanupCall.join('\u0000')
              ? failed()
              : ok();
        },
      );
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs.last, cleanupCall);
    });
  });

  group('D6 android uninstall', () {
    final rmCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'rm',
      '-f',
      kAppKernelPath,
    ];

    test('removes the kernel blob via run-as and exits 0', () async {
      final rig = Rig();
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(rig.runnerArgs, <List<String>>[rmCall]);
    });

    test('is repeatable: a second run also exits 0', () async {
      final rig = Rig();
      expect(await rig.go(<String>['android', 'uninstall']), 0);
      expect(await rig.go(<String>['android', 'uninstall']), 0);
    });

    test('A-001 adb non-zero (e.g. app not installed) exits 1', () async {
      final rig = Rig(handler: (_) => failed());
      expect(await rig.go(<String>['android', 'uninstall']), 1);
      expect(rig.err.toString(), isNotEmpty);
    });
  });

  group('D7-D9 android run', () {
    test('D7 resets logcat, restarts the shell, then starts logcat', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process.finish();
      await done;

      expect(rig.runnerArgs, <List<String>>[
        <String>['logcat', '-c'],
        <String>['shell', 'am', 'force-stop', kShellPackage],
        <String>['shell', 'am', 'start', '-n', kShellActivity],
      ]);
      expect(rig.starts.single.executable, 'adb');
      expect(rig.starts.single.arguments, <String>['logcat', '-s', 'flutter']);
      expect(rig.runnerCallsAtStart.single, 3);
    });

    test('D8/D9 relays only the VM service line and exits 0', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('--------- beginning of main\n')
        ..emit('I/flutter ( 1234): Hello from the app\n')
        ..emit(
          'I/flutter ( 1234): $_vmLine http://127.0.0.1:43523/abc=/\n',
        )
        ..emit('I/flutter ( 1234): more noise\n');
      await until(() => rig.outLines.isNotEmpty);
      rig.process.finish();

      expect(await done, 0);
      expect(rig.outLines, <String>['$_vmLine http://127.0.0.1:43523/abc=/']);
    });

    test('D9 handles a line split across chunks', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('I/flutter ( 1234): The Dart VM serv')
        ..emit('ice is listening on http://127.0.0.1:7/tok=/\n');
      await until(() => rig.outLines.isNotEmpty);
      rig.process.finish();

      expect(await done, 0);
      expect(rig.outLines, <String>['$_vmLine http://127.0.0.1:7/tok=/']);
    });

    test('D9 stays running until the stream closes', () async {
      final rig = Rig();
      var completed = false;
      final done = rig.go(<String>['android', 'run']).then((c) {
        completed = true;
        return c;
      });
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('$_vmLine http://127.0.0.1:9/t=/\n');
      await settle();
      expect(completed, isFalse);
      rig.process.finish();
      expect(await done, 0);
    });

    test('D9 exits 1 when the stream closes without a VM service line',
        () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('I/flutter ( 1234): nothing useful\n');
      rig.process.finish();

      expect(await done, 1);
      expect(rig.outLines, isEmpty);
    });

    test('D9 terminate kills logcat and exits 0', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.terminate.complete();

      expect(await done, 0);
      expect(rig.process.killed, isTrue);
      expect(rig.outLines, isEmpty);
    });
  });

  group('M2 banner timeout', () {
    const short = Duration(milliseconds: 50);

    test('no banner within the timeout: exit 1, hint on err, logcat killed',
        () async {
      final rig = Rig();
      // Logcat never emits the banner and never closes.
      final code =
          await rig.go(<String>['android', 'run'], bannerTimeout: short);

      expect(code, 1);
      expect(rig.err.toString(), contains('perch android uninstall'));
      expect(rig.process.killed, isTrue);
      expect(rig.outLines, isEmpty);
    });

    test('banner before the timeout: the timeout does not fire', () async {
      final rig = Rig();
      var completed = false;
      final done =
          rig.go(<String>['android', 'run'], bannerTimeout: short).then((c) {
        completed = true;
        return c;
      });
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('$_vmLine http://127.0.0.1:9/t=/\n');
      await until(() => rig.outLines.isNotEmpty);

      // Wait well past the timeout.
      await Future<void>.delayed(short * 4);
      expect(completed, isFalse);
      expect(rig.process.killed, isFalse);
      expect(rig.err.toString(), isEmpty);

      rig.process.finish();
      expect(await done, 0);
      expect(rig.err.toString(), isEmpty);
    });

    test('banner before the timeout: terminate still exits 0', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run'], bannerTimeout: short);
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('$_vmLine http://127.0.0.1:9/t=/\n');
      await until(() => rig.outLines.isNotEmpty);
      await Future<void>.delayed(short * 3);
      rig.terminate.complete();

      expect(await done, 0);
      expect(rig.process.killed, isTrue);
    });
  });

  group('M2 logcat stream error', () {
    test('a stdout error exits 1 and kills logcat, without throwing', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process.emitError(const SocketException('broken pipe'));

      expect(await done, 1);
      expect(rig.process.killed, isTrue);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('an error after a relayed banner still exits 1', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('$_vmLine http://127.0.0.1:9/t=/\n');
      await until(() => rig.outLines.isNotEmpty);
      rig.process.emitError(const SocketException('broken pipe'));

      expect(await done, 1);
      expect(rig.process.killed, isTrue);
    });
  });

  group('D10/D11 android forward', () {
    test('D10 forwards, prints the marker, then waits', () async {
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

    test('D11 removes the forward on terminate and exits 0', () async {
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

    test('D10 adb failure exits 1 without the marker', () async {
      final rig = Rig(handler: (_) => failed());
      expect(await rig.go(<String>['android', 'forward', '8100', '8101']), 1);
      expect(rig.out.toString(), isNot(contains(kForwardReadyMarker)));
      expect(rig.err.toString(), isNotEmpty);
    });
  });

  group('D13 --serial on every adb call', () {
    Future<void> drive(String command, Rig rig, List<String> serialArgs) async {
      switch (command) {
        case 'ping':
          await rig.go(<String>['android', ...serialArgs, 'ping']);
          break;
        case 'install':
          final dir = await bundleDir();
          await rig.go(<String>['android', ...serialArgs, 'install', dir.path]);
          break;
        case 'uninstall':
          await rig.go(<String>['android', ...serialArgs, 'uninstall']);
          break;
        case 'run':
          rig.process.finish();
          await rig.go(<String>['android', ...serialArgs, 'run']);
          break;
        case 'forward':
          rig.terminate.complete();
          await rig.go(
            <String>['android', ...serialArgs, 'forward', '8100', '8101'],
          );
          break;
        default:
          fail('unknown command $command');
      }
    }

    for (final command in <String>[
      'ping',
      'install',
      'uninstall',
      'run',
      'forward',
    ]) {
      for (final serial in <String?>['emu-1', null]) {
        test('$command ${serial == null ? 'without' : 'with'} --serial',
            () async {
          final rig = Rig(handler: (_) => devices('emu-1\tdevice\n'));
          await drive(command, rig, <String>[
            if (serial != null) ...<String>['--serial', serial],
          ]);

          final all = <Call>[...rig.calls, ...rig.starts];
          expect(all, isNotEmpty);
          for (final call in all) {
            expect(call.executable, 'adb', reason: '$call');
            if (serial != null) {
              expect(
                call.arguments.take(2).toList(),
                <String>['-s', serial],
                reason: '$call',
              );
            } else {
              // Only adb's global -s (first argument) is checked; logcat's own
              // `-s <tag>` filter appears later in the args.
              expect(call.arguments.first, isNot('-s'), reason: '$call');
            }
          }
        });
      }
    }
  });

  group('D15 usage errors', () {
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
