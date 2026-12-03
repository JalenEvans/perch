import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart' as sr;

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

ProcessResult devices(String body) => ok('List of devices attached\n$body\n');

const int kHostPid = 777;
const String kShellPid = '4321';

/// `dumpsys package` output of a shell whose engine revision and template hash
/// match the 3.50.0 test SDK (derived from a real capture of the shell).
final String matchingDump = sr.fixture('dumpsys/installed.txt').replaceFirst(
      'versionName=0.1.0',
      'versionName=3.50.0-perch-371f77202a73-t${sr.buildKey8}',
    );

class Rig {
  Rig({this.handler, List<String>? pidofOutputs})
      : pidofOutputs = pidofOutputs ?? <String>['', '$kShellPid\n'];

  /// Decides the result of a runner call; null means "use the default".
  final ProcessResult? Function(Call call)? handler;

  /// Successive stdout values returned by `adb shell pidof`; the last repeats.
  /// The first one is the pidof taken BEFORE the shell is force-stopped.
  final List<String> pidofOutputs;

  final List<Call> calls = <Call>[];
  final List<Call> starts = <Call>[];

  /// How many runner calls had happened when the starter was invoked.
  final List<int> runnerCallsAtStart = <int>[];
  final FakeProcess process = FakeProcess();
  final Completer<void> terminate = Completer<void>();
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  int pidofCalls = 0;

  Future<ProcessResult> _runner(
      String executable, List<String> arguments) async {
    // `run` may look for the project's Flutter SDK (to compare engines); the
    // fake knows none, so the comparison is skipped. Not an adb call.
    if (executable == 'which') return ok();
    final call = Call(executable, arguments);
    calls.add(call);
    final h = handler;
    final custom = h == null ? null : h(call);
    if (custom != null) return custom;
    // `run` first checks that a perch shell build is installed.
    if (call.arguments.contains('dumpsys')) return ok(matchingDump);
    if (call.arguments.contains('pidof')) {
      final i = pidofCalls++;
      final index = i < pidofOutputs.length ? i : pidofOutputs.length - 1;
      return ok(pidofOutputs[index]);
    }
    return ok();
  }

  ProcessStarter get _starter =>
      (String executable, List<String> arguments) async {
        runnerCallsAtStart.add(calls.length);
        starts.add(Call(executable, arguments));
        return process;
      };

  Future<int> go(
    List<String> args, {
    Duration? bannerTimeout,
    Duration pidPollInterval = const Duration(milliseconds: 1),
    Duration pidTimeout = const Duration(seconds: 2),
    int hostPid = kHostPid,
  }) {
    return run(
      args,
      runner: _runner,
      out: out,
      err: err,
      operatingSystem: 'macos',
      starter: _starter,
      terminate: terminate.future,
      environment: const <String, String>{},
      listDir: sr.noDirectories,
      fileExists: sr.noFiles,
      bannerTimeout: bannerTimeout,
      pidPollInterval: pidPollInterval,
      pidTimeout: pidTimeout,
      hostPid: hostPid,
    ).timeout(const Duration(seconds: 5));
  }

  List<String> get outLines => const LineSplitter()
      .convert(out.toString())
      .where((l) => l.trim().isNotEmpty)
      .toList();

  List<List<String>> get runnerArgs => calls.map((c) => c.arguments).toList();
}

/// Waits in real time (1ms steps, 10s deadline: a Windows runner is slow) so
/// timer-based lib behavior,
/// such as pid polling, has a chance to run.
Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('condition was never met within 10s');
    }
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
}

Future<void> settle() async {
  for (var i = 0; i < 20; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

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

List<String> fixtureLines(String name) => File('test/fixtures/logcat/$name')
    .readAsLinesSync()
    .where((l) => l.trim().isNotEmpty)
    .toList();

/// Starts `android run`, waits for logcat to start, and returns the future.
Future<int> startRun(Rig rig, {Duration? bannerTimeout}) async {
  final done = rig.go(<String>['android', 'run'], bannerTimeout: bannerTimeout);
  await until(() => rig.starts.isNotEmpty);
  return Future<int>.value(done);
}

void main() {
  group('kernel staging path', () {
    test('stagingPath embeds the host pid', () {
      expect(stagingPath(777), '/data/local/tmp/perch_kernel_blob_777.bin');
      expect(stagingPath(1), '/data/local/tmp/perch_kernel_blob_1.bin');
      expect(stagingPath(1), isNot(stagingPath(2)));
    });
  });

  group('install (matching shell, staged via /data/local/tmp)', () {
    final staging = stagingPath(kHostPid);
    final dumpsysCall = <String>['shell', 'dumpsys', 'package', kShellPackage];
    List<String> pushCall(Directory dir) => <String>[
          'push',
          '${dir.path}/kernel_blob.bin',
          staging,
        ];
    // adb push leaves the file readable only by the shell user; the app's
    // run-as cp needs it world-readable.
    final chmodCall = <String>['shell', 'chmod', 'a+r', staging];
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
      staging,
      kAppKernelPath,
    ];
    final cleanupCall = <String>['shell', 'rm', '-f', staging];
    // The stamp records the installed shell's versionName (here: the one
    // dumpsys reported, since the shell matches).
    final stampCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'sh',
      '-c',
      "'echo 3.50.0-perch-371f77202a73-t${sr.buildKey8} > files/perch/kernel.shell'",
    ];

    // The generic shell also keeps the project id on the device: it is read
    // after the version check and written after the stamp. The project dir is
    // the cwd in these tests, and the default fake reports no stored id.
    final catCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'cat',
      'files/perch/project',
    ];
    final idWriteCall = <String>[
      'shell',
      'run-as',
      kShellPackage,
      'sh',
      '-c',
      "'echo ${projectId(Directory.current.path)} > files/perch/project'",
    ];

    /// A rig whose installed shell matches the project SDK, so install goes
    /// straight to the kernel push flow. [other] handles non-dumpsys calls.
    Future<sr.ShellRig> matchingRig({
      ProcessResult? Function(sr.Call)? other,
    }) {
      return sr.ShellRig.create(
        handler: (call) {
          if (call.arguments.contains('dumpsys')) return sr.ok(matchingDump);
          return other == null ? null : other(call);
        },
      );
    }

    /// Fails exactly the runner call whose arguments equal [target].
    ProcessResult? Function(sr.Call) failOn(List<String> target) {
      return (call) => call.arguments.join('\u0000') == target.join('\u0000')
          ? sr.failed()
          : null;
    }

    test('stages with the host-pid path, then copies with run-as', () async {
      final dir = await bundleDir();
      final rig = await matchingRig();
      final code = await rig.go(<String>['android', 'install', dir.path]);
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall,
        catCall,
        pushCall(dir),
        chmodCall,
        mkdirCall,
        cpCall,
        cleanupCall,
        stampCall,
        idWriteCall,
      ]);
      expect(rig.calls.every((c) => c.executable == 'adb'), isTrue);
      expect(rig.builds, isEmpty);
    });

    test('push, cp and rm all use the same host-pid path', () async {
      final dir = await bundleDir();
      for (final pid in <int>[1, 99999]) {
        final rig = await matchingRig();
        await rig.go(<String>['android', 'install', dir.path], hostPid: pid);
        final path = stagingPath(pid);
        expect(rig.runnerArgs[2].last, path);
        expect(rig.runnerArgs[3].last, path);
        expect(rig.runnerArgs[5], contains(path));
        expect(rig.runnerArgs[6].last, path);
        final others = rig.runnerArgs
            .expand((a) => a)
            .where((a) => a.startsWith('/data/local/tmp/') && a != path);
        expect(others, isEmpty);
      }
    });

    test('never pushes the snapshot files', () async {
      final dir = await bundleDir();
      final rig = await matchingRig();
      await rig.go(<String>['android', 'install', dir.path]);
      final all = rig.runnerArgs.expand((a) => a).join(' ');
      expect(all, isNot(contains('vm_snapshot_data')));
      expect(all, isNot(contains('isolate_snapshot_data')));
    });

    test('missing kernel_blob.bin exits 1 with no adb call', () async {
      final dir = await bundleDir(withKernel: false);
      final rig = await matchingRig();
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.calls, isEmpty);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('nonexistent localPath exits 1 with no adb call', () async {
      final dir = await bundleDir();
      final rig = await matchingRig();
      final missing = '${dir.path}/does_not_exist';
      expect(await rig.go(<String>['android', 'install', missing]), 1);
      expect(rig.calls, isEmpty);
    });

    test('push failure exits 1 and stops (no further calls)', () async {
      final dir = await bundleDir();
      final rig = await matchingRig(other: failOn(pushCall(dir)));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall,
        catCall,
        pushCall(dir),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('run-as mkdir failure exits 1, skips cp, still cleans up', () async {
      final dir = await bundleDir();
      final rig = await matchingRig(other: failOn(mkdirCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall,
        catCall,
        pushCall(dir),
        chmodCall,
        mkdirCall,
        cleanupCall,
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('run-as cp failure exits 1 and still cleans up', () async {
      final dir = await bundleDir();
      final rig = await matchingRig(other: failOn(cpCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall,
        catCall,
        pushCall(dir),
        chmodCall,
        mkdirCall,
        cpCall,
        cleanupCall,
      ]);
    });

    test('cleanup failure after success still exits 0', () async {
      final dir = await bundleDir();
      final rig = await matchingRig(other: failOn(cleanupCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, hasLength(9));
      expect(rig.runnerArgs[7], stampCall);
      expect(rig.runnerArgs.last, idWriteCall);
    });

    test('cp failure stays exit 1 even if cleanup also fails', () async {
      final dir = await bundleDir();
      final rig = await matchingRig(
        other: (call) {
          final joined = call.arguments.join('\u0000');
          return joined == cpCall.join('\u0000') ||
                  joined == cleanupCall.join('\u0000')
              ? sr.failed()
              : null;
        },
      );
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs.last, cleanupCall);
    });

    test('a failed chmod exits 1, skips mkdir and cp, still cleans up',
        () async {
      final dir = await bundleDir();
      final rig = await matchingRig(other: failOn(chmodCall));
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall,
        catCall,
        pushCall(dir),
        chmodCall,
        cleanupCall,
      ]);
      expect(rig.runnerArgs, isNot(contains(stampCall)));
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failed cp writes no version stamp', () async {
      final dir = await bundleDir();
      final rig = await matchingRig(other: failOn(cpCall));
      await rig.go(<String>['android', 'install', dir.path]);
      expect(rig.runnerArgs, isNot(contains(stampCall)));
    });

    for (final serial in <String?>['emu-1', null]) {
      test('install ${serial == null ? 'without' : 'with'} --serial', () async {
        final dir = await bundleDir();
        final rig = await matchingRig();
        final code = await rig.go(<String>[
          'android',
          if (serial != null) ...<String>['--serial', serial],
          'install',
          dir.path,
        ]);
        expect(code, 0);

        expect(rig.calls, hasLength(9));
        for (final call in rig.calls) {
          expect(call.executable, 'adb', reason: '$call');
          if (serial != null) {
            expect(
              call.arguments.take(2).toList(),
              <String>['-s', serial],
              reason: '$call',
            );
          } else {
            expect(call.arguments.first, isNot('-s'), reason: '$call');
          }
        }
      });
    }
  });

  group('run start sequence', () {
    final dumpsysCall = <String>['shell', 'dumpsys', 'package', kShellPackage];
    final pidofCall = <String>['shell', 'pidof', kShellPackage];
    final forceStopCall = <String>['shell', 'am', 'force-stop', kShellPackage];
    final startCall = <String>[
      'shell',
      'am',
      'start',
      '-W',
      '-n',
      kShellActivity,
    ];

    Future<void> runUntilLogcat(Rig rig, {List<String>? args}) async {
      final done = rig.go(args ?? <String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process.finish();
      await done;
    }

    test(
        'dumpsys, pidof, force-stop, am start -W, pidof, then logcat --pid '
        '(no -c, no -s)', () async {
      final rig = Rig();
      await runUntilLogcat(rig);

      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall,
        pidofCall,
        forceStopCall,
        startCall,
        pidofCall,
      ]);
      expect(rig.starts.single.executable, 'adb');
      expect(
        rig.starts.single.arguments,
        <String>['logcat', '--pid=$kShellPid', '-v', 'brief'],
      );
      expect(rig.runnerCallsAtStart.single, 5);
      for (final call in rig.calls) {
        expect(call.arguments, isNot(contains('logcat')), reason: '$call');
      }
    });

    final notYet = <String, List<String>>{
      'empty output': <String>['', '', '', '$kShellPid\n'],
      'blank lines': <String>['\n', ' \n', '\n', '$kShellPid\n'],
    };
    notYet.forEach((name, outputs) {
      test('polls pidof until it returns a pid ($name)', () async {
        final rig = Rig(pidofOutputs: outputs);
        await runUntilLogcat(rig);

        expect(rig.pidofCalls, 4, reason: '1 before + 3 polls');
        expect(rig.runnerCallsAtStart.single, 7);
        expect(rig.starts.single.arguments[1], '--pid=$kShellPid');
      });
    });

    test('pidof exiting non-zero (process not found yet) keeps polling',
        () async {
      var pidofSeen = 0;
      final rig = Rig(
        handler: (call) {
          if (!call.arguments.contains('pidof')) return null;
          pidofSeen++;
          return pidofSeen < 3 ? failed(1, '') : ok('$kShellPid\n');
        },
      );
      await runUntilLogcat(rig);

      expect(pidofSeen, 3, reason: 'before (not running) + 2 polls');
      expect(rig.starts.single.arguments[1], '--pid=$kShellPid');
    });

    test('a pid with a trailing CRLF is accepted', () async {
      final rig = Rig(pidofOutputs: <String>['', '$kShellPid\r\n']);
      await runUntilLogcat(rig);
      expect(rig.starts.single.arguments[1], '--pid=$kShellPid');
    });

    test('pidof never succeeds: exit 1 with a message, no logcat', () async {
      final rig = Rig(pidofOutputs: <String>['']);
      final code = await rig.go(
        <String>['android', 'run'],
        pidPollInterval: const Duration(milliseconds: 5),
        pidTimeout: const Duration(milliseconds: 60),
      );
      expect(code, 1);
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.starts, isEmpty);
      expect(rig.pidofCalls, greaterThan(2));
    });

    test('the pid from before force-stop is ignored while polling', () async {
      const oldPid = '1111';
      final rig = Rig(
        pidofOutputs: <String>[
          '$oldPid\n', // before force-stop: the old process
          '$oldPid\n', // still the old process
          '$oldPid\n',
          '$kShellPid\n', // the restarted process
        ],
      );
      await runUntilLogcat(rig);

      expect(rig.pidofCalls, 4);
      expect(rig.starts.single.arguments[1], '--pid=$kShellPid');
      expect(rig.starts.single.arguments, isNot(contains('--pid=$oldPid')));
      expect(rig.runnerCallsAtStart.single, 7);
    });

    test('a pid that never changes from the old one times out with exit 1',
        () async {
      final rig = Rig(pidofOutputs: <String>['1111\n']);
      final code = await rig.go(
        <String>['android', 'run'],
        pidPollInterval: const Duration(milliseconds: 5),
        pidTimeout: const Duration(milliseconds: 60),
      );
      expect(code, 1);
      expect(rig.starts, isEmpty);
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.pidofCalls, greaterThan(2));
    });

    test('a new pid right away is accepted without extra polling', () async {
      final rig = Rig(pidofOutputs: <String>['1111\n', '2222\n']);
      await runUntilLogcat(rig);
      expect(rig.pidofCalls, 2);
      expect(rig.starts.single.arguments[1], '--pid=2222');
    });

    test('--serial prefixes every adb call and logcat', () async {
      final rig = Rig();
      await runUntilLogcat(
        rig,
        args: <String>['android', '--serial', 'emu-1', 'run'],
      );

      expect(rig.runnerArgs, <List<String>>[
        <String>['-s', 'emu-1', ...dumpsysCall],
        <String>['-s', 'emu-1', ...pidofCall],
        <String>['-s', 'emu-1', ...forceStopCall],
        <String>['-s', 'emu-1', ...startCall],
        <String>['-s', 'emu-1', ...pidofCall],
      ]);
      expect(
        rig.starts.single.arguments,
        <String>['-s', 'emu-1', 'logcat', '--pid=$kShellPid', '-v', 'brief'],
      );
    });
  });

  group('run relays app log lines', () {
    test('strips the prefix, keeps order, relays the VM line once', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('I/flutter ( 4321): hello\n')
        ..emit('I/flutter ( 4321): $_vmLine http://127.0.0.1:43523/abc=/\n')
        ..emit('I/flutter ( 4321): world\n');
      await until(() => rig.outLines.length >= 3);
      rig.process.finish();

      expect(await done, 0);
      expect(rig.outLines, <String>[
        'hello',
        '$_vmLine http://127.0.0.1:43523/abc=/',
        'world',
      ]);
    });

    test('does not relay other tags', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('D/EGL_emulation( 4321): eglCreateContext\n')
        ..emit('I/Perch   ( 4321): Swapped kernel: a -> b\n')
        ..emit('I/flutter ( 4321): kept\n')
        ..emit('--------- beginning of main\n');
      await until(() => rig.outLines.isNotEmpty);
      rig.process.finish();
      await done;

      expect(rig.outLines, <String>['kept']);
    });

    test('an empty print() is relayed as an empty line', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('I/flutter ( 4321): before\n')
        ..emit('I/flutter ( 4321): \n')
        ..emit('I/flutter ( 4321): after\n');
      await until(() => rig.out.toString().contains('after'));
      rig.process.finish();
      await done;

      expect(rig.out.toString(), 'before\n\nafter\n');
    });

    test('threadtime-style empty message is relayed as an empty line',
        () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('12-01 16:43:46.285  5545  5579 I flutter : a\n')
        ..emit('12-01 16:43:46.286  5545  5579 I flutter : \n')
        ..emit('12-01 16:43:46.287  5545  5579 I flutter : b\n');
      await until(() => rig.out.toString().contains('b'));
      rig.process.finish();
      await done;

      expect(rig.out.toString(), 'a\n\nb\n');
    });

    test('unparseable and non-flutter lines produce no output at all',
        () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('--------- beginning of main\n')
        ..emit('D/EGL_emulation( 4321): noise\n')
        ..emit('garbage with no logcat prefix\n')
        ..emit('\n');
      await settle();
      rig.process.finish();
      await done;

      expect(rig.out.toString(), isEmpty);
    });

    test('real brief logcat: only flutter-tag lines, prefix stripped',
        () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      for (final line in fixtureLines('brief.txt')) {
        rig.process.emit('$line\n');
      }
      await until(() => rig.outLines.length >= 3);
      rig.process.finish();

      expect(await done, 0);
      expect(rig.outLines, <String>[
        '[IMPORTANT:flutter/shell/platform/android/'
            'android_context_gl_impeller.cc(105)] '
            'Using the Impeller rendering backend (OpenGLES).',
        '$_vmLine http://127.0.0.1:34395/z2kf0O0Vlvg=/',
        '[ERROR:flutter/impeller/toolkit/egl/egl.cc(56)] EGL Error: Success '
            '(12288) in ../../../flutter/impeller/toolkit/egl/display.cc:161',
      ]);
    });

    test('a line split across chunks is relayed whole', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process
        ..emit('I/flutter ( 4321): hel')
        ..emit('lo there\n');
      await until(() => rig.outLines.isNotEmpty);
      rig.process.finish();
      await done;

      expect(rig.outLines, <String>['hello there']);
    });

    test('app lines without a VM line: relayed, but exit 1 at close', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('I/flutter ( 4321): only an app line\n');
      await until(() => rig.outLines.isNotEmpty);
      rig.process.finish();

      expect(await done, 1);
      expect(rig.outLines, <String>['only an app line']);
    });

    test('stays running until the stream closes', () async {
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

    test('terminate kills logcat and exits 0', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run']);
      await until(() => rig.starts.isNotEmpty);
      rig.terminate.complete();

      expect(await done, 0);
      expect(rig.process.killed, isTrue);
      expect(rig.outLines, isEmpty);
    });
  });

  group('run: banner timeout (no VM service line)', () {
    const short = Duration(milliseconds: 50);

    test('no banner within the timeout: exit 1, hint on err, logcat killed',
        () async {
      final rig = Rig();
      final code =
          await rig.go(<String>['android', 'run'], bannerTimeout: short);

      expect(code, 1);
      expect(rig.err.toString(), contains('perch android uninstall'));
      expect(rig.process.killed, isTrue);
      expect(rig.outLines, isEmpty);
    });

    test('app log lines alone do not satisfy the banner wait', () async {
      final rig = Rig();
      final done = rig.go(<String>['android', 'run'], bannerTimeout: short);
      await until(() => rig.starts.isNotEmpty);
      rig.process.emit('I/flutter ( 4321): chatty but no banner\n');

      expect(await done, 1);
      expect(rig.err.toString(), contains('perch android uninstall'));
      expect(rig.process.killed, isTrue);
      expect(rig.outLines, <String>['chatty but no banner']);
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

  group('run: logcat stream error', () {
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

  group('--serial on every adb call', () {
    Future<void> drive(String command, Rig rig, List<String> serialArgs) async {
      switch (command) {
        case 'ping':
          await rig.go(<String>['android', ...serialArgs, 'ping']);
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
      'uninstall',
      'run',
      'forward',
    ]) {
      for (final serial in <String?>['emu-1', null]) {
        test('$command ${serial == null ? 'without' : 'with'} --serial',
            () async {
          final rig = Rig(
            handler: (call) => call.arguments.contains('devices')
                ? devices('emu-1\tdevice\n')
                : null,
          );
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
              // Only adb's global -s (first argument) is checked.
              expect(call.arguments.first, isNot('-s'), reason: '$call');
            }
          }
        });
      }
    }
  });
}
