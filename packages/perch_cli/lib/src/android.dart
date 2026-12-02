import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'common.dart';
import 'logcat.dart';
import 'shell_build.dart';
import 'shell_version.dart';
import 'vm_service.dart';

/// Android package name of the prebuilt Perch shell APK.
const String kShellPackage = 'dev.perch.shell';

/// Component name used to launch the Perch shell with `am start -n`.
const String kShellActivity = '$kShellPackage/.MainActivity';

/// World-writable device path the kernel is pushed to before `run-as` copies
/// it into the app (adb can't write the app's own dirs directly).
///
/// It embeds the host's [hostPid] so concurrent installs from different
/// `perch` processes never share (or delete) each other's staged file.
String stagingPath(int hostPid) =>
    '/data/local/tmp/perch_kernel_blob_$hostPid.bin';

/// Where the shell reads a pushed kernel from, relative to the app's data dir
/// (the working directory of `run-as`): `context.filesDir/perch`.
const String kAppKernelPath = 'files/perch/kernel_blob.bin';

const String _appKernelDir = 'files/perch';

/// Printed by `perch android forward` once the port forward is in place.
const String kForwardReadyMarker = 'perch: forwarding ready';

const String _kernelBlob = 'kernel_blob.bin';

/// Returns adb [args], prefixed with `-s <serial>` when [serial] is given.
List<String> adbArgs(List<String> args, {String? serial}) =>
    serial == null ? List<String>.of(args) : <String>['-s', serial, ...args];

/// Whether [args] (the full `perch` command line) is a long-running command:
/// `android [--serial <id>] run|forward ...`.
///
/// Such commands handle SIGINT/SIGTERM themselves to clean up; everything
/// else keeps the default signal behavior. A `--serial` value that is named
/// like a subcommand is still just the value.
bool isLongRunningCommand(List<String> args) {
  if (args.isEmpty || args.first != 'android') return false;
  var i = 1;
  while (i < args.length) {
    final arg = args[i];
    if (arg == '--serial') {
      i += 2; // the option and its value
    } else if (arg.startsWith('--serial=')) {
      i += 1;
    } else {
      return arg == 'run' || arg == 'forward';
    }
  }
  return false;
}

/// Builds the parser for `perch android ...`.
ArgParser buildAndroidParser() {
  return ArgParser()
    ..addOption('serial', help: 'adb serial of the target device.')
    ..addCommand('ping')
    ..addCommand(
      'install',
      ArgParser()
        ..addFlag(
          'no-auto-shell',
          negatable: false,
          help: 'Fail instead of building/installing a matching shell.',
        ),
    )
    ..addCommand('uninstall')
    ..addCommand('run')
    ..addCommand('forward');
}

/// Usage text for `perch android`.
String androidUsage(ArgParser parser) => '''
Usage: perch android [--serial <id>] <subcommand>

Subcommands:
  ping                         Exit 0 if a device is ready over adb.
  install <localPath> [--no-auto-shell]
                               Make sure the installed shell matches the
                               project's Flutter SDK (building it if needed),
                               then copy <localPath>/kernel_blob.bin into it.
  uninstall                    Remove the pushed kernel.
  run                          Restart the shell and print its VM service URL.
  forward <hostPort> <devPort> Forward a port until terminated.

Options:
${parser.usage}''';

/// Runs `perch android` with already-parsed [results].
///
/// Throws [UsageException] for bad usage before running anything.
Future<int> runAndroid(
  ArgResults results, {
  required ArgParser parser,
  required ProcessRunner runner,
  required ProcessStarter starter,
  required StringSink out,
  required StringSink err,
  required Future<void>? terminate,
  required Duration bannerTimeout,
  required int hostPid,
  required Duration pidPollInterval,
  required Duration pidTimeout,
  required ShellHost host,
}) async {
  final usage = androidUsage(parser);
  final command = results.command;
  if (command == null) {
    throw UsageException(
      results.rest.isEmpty
          ? 'Missing android subcommand.'
          : 'Unknown android subcommand "${results.rest.first}".',
      usage,
    );
  }

  final serial = results['serial'] as String?;
  final rest = command.rest;
  void expectArgs(int count, String shape) {
    if (rest.length != count) {
      throw UsageException(
        'Usage: perch android ${command.name}$shape',
        usage,
      );
    }
  }

  Future<ProcessResult?> adb(List<String> args) =>
      runChecked(runner, err, 'adb', adbArgs(args, serial: serial));

  switch (command.name) {
    case 'ping':
      expectArgs(0, '');
      return _ping(adb, serial, out, err);
    case 'install':
      expectArgs(1, ' <localPath>');
      return _install(
        adb,
        rest.single,
        stagingPath(hostPid),
        out,
        err,
        host: host,
        serial: serial,
        autoShell: !(command['no-auto-shell'] as bool),
      );
    case 'uninstall':
      expectArgs(0, '');
      // Non-zero (e.g. shell not installed, so run-as fails) exits 1.
      final removed = await adb(_runAs(<String>['rm', '-f', kAppKernelPath]));
      return removed == null ? exitProblem : exitOk;
    case 'run':
      expectArgs(0, '');
      return _run(
        runner: runner,
        adb: adb,
        starter: starter,
        serial: serial,
        out: out,
        err: err,
        terminate: terminate,
        bannerTimeout: bannerTimeout,
        pidPollInterval: pidPollInterval,
        pidTimeout: pidTimeout,
      );
    case 'forward':
      expectArgs(2, ' <hostPort> <devicePort>');
      final hostPort = _port(rest[0], 'hostPort', usage);
      final devicePort = _port(rest[1], 'devicePort', usage);
      return _forward(adb, hostPort, devicePort, out, terminate);
  }
  throw StateError('unreachable: ${command.name}');
}

typedef _Adb = Future<ProcessResult?> Function(List<String> args);

int _port(String text, String name, String usage) {
  final port = int.tryParse(text);
  if (port == null || port < 1 || port > 65535) {
    throw UsageException('$name must be a port number, got "$text".', usage);
  }
  return port;
}

Future<int> _ping(
    _Adb adb, String? serial, StringSink out, StringSink err) async {
  final result = await adb(<String>['devices']);
  if (result == null) return exitProblem;

  // `adb devices` prints daemon noise, a header, then `<id>\t<state>` lines.
  final ready = <String>[];
  var inList = false;
  for (final raw in const LineSplitter().convert('${result.stdout}')) {
    final line = raw.trim();
    if (line.startsWith('List of devices attached')) {
      inList = true;
      continue;
    }
    if (!inList || line.isEmpty || line.startsWith('*')) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length >= 2 && parts[1] == 'device') ready.add(parts[0]);
  }

  // Without --serial, more than one ready device is ambiguous: every later
  // adb call would fail with "more than one device/emulator".
  if (serial == null && ready.length > 1) {
    err
      ..writeln('More than one Android device is ready: ${ready.join(', ')}.')
      ..writeln(
        'Pin one with `perch setup --serial <id>` '
        '(or pass `perch android --serial <id> ...`).',
      );
    return exitProblem;
  }

  final found = serial == null
      ? (ready.isEmpty ? null : ready.first)
      : (ready.contains(serial) ? serial : null);
  if (found == null) {
    err.writeln(
      serial == null
          ? 'No Android device is ready over adb.'
          : 'Android device "$serial" is not ready over adb.',
    );
    return exitProblem;
  }
  out.writeln('Android device ready: $found');
  return exitOk;
}

Future<int> _install(
  _Adb adb,
  String localPath,
  String staging,
  StringSink out,
  StringSink err, {
  required ShellHost host,
  required String? serial,
  required bool autoShell,
}) async {
  // Only the kernel is pushed: the shell's own snapshots match its engine.
  final base = localPath.replaceFirst(RegExp(r'[/\\]+$'), '');
  final kernel = '$base/$_kernelBlob';
  if (!File(kernel).existsSync()) {
    err.writeln('No $_kernelBlob found in "$localPath".');
    return exitProblem;
  }

  // The kernel only boots on a shell built from the same engine, so make
  // sure the installed shell matches the project's Flutter SDK first.
  if (!await _ensureMatchingShell(
    adb,
    host,
    serial: serial,
    autoShell: autoShell,
  )) {
    return exitProblem;
  }

  // adb can't write the app's private dirs, so stage in /data/local/tmp and
  // let `run-as` (which runs as the app, cwd = its data dir) copy it in.
  if (await adb(<String>['push', kernel, staging]) == null) {
    return exitProblem;
  }
  final copied =
      await adb(_runAs(<String>['mkdir', '-p', _appKernelDir])) != null &&
          // Plain cp (no -p) on purpose: KernelSwap's skip-copy check relies
          // on cp NOT preserving mtime, so a re-pushed kernel looks newer.
          await adb(_runAs(<String>['cp', staging, kAppKernelPath])) != null;

  // Always remove the staged copy. A failed cleanup is reported by adb() but
  // doesn't fail an otherwise successful install.
  await adb(<String>['shell', 'rm', '-f', staging]);

  if (!copied) return exitProblem;
  out.writeln('Installed $kernel to $kShellPackage:$kAppKernelPath');
  return exitOk;
}

/// Makes sure the installed shell was built for the project SDK's engine and
/// from this perch's shell template, (re)installing a cached or freshly
/// built one if not. Returns false after writing a message on failure, or
/// when [autoShell] is off and the shell doesn't match.
Future<bool> _ensureMatchingShell(
  _Adb adb,
  ShellHost host, {
  required String? serial,
  required bool autoShell,
}) async {
  final sdk = await resolveFlutterSdk(host);
  if (sdk == null) return false;
  final template = loadShellTemplate(host);
  if (template == null) return false;

  final dump =
      await adb(<String>['shell', 'dumpsys', 'package', kShellPackage]);
  if (dump == null) return false;
  final versionName = parseShellVersionName('${dump.stdout}');
  final installed = versionName == null ? null : parseShellBuildId(versionName);
  // The kernel format follows the engine's Dart VM, and the template hash
  // catches shells built from older perch code (e.g. a KernelSwap fix). The
  // Flutter version string itself doesn't matter.
  if (installed != null &&
      installed.engineRev12 == sdk.engineRev12 &&
      installed.templateHash == template.hash) {
    return true;
  }

  final have = versionName == null
      ? 'The Perch shell is not installed on the device.'
      : 'The installed Perch shell ($versionName) was not built for this '
          'project\'s Flutter SDK.';
  final want = 'It needs ${shellBuildName(sdk, template.hash)} '
      '(Flutter ${sdk.version}, engine ${sdk.engineRev12}).';

  if (!autoShell) {
    final cacheRoot = host.resolveCacheRoot();
    if (cacheRoot == null) return false;
    final apk = shellApkPath(cacheRoot, sdk.engineRev12, template.hash);
    host.err
      ..writeln(have)
      ..writeln(want)
      ..writeln('To fix it, run `perch shell build`, then `adb install $apk`.')
      ..writeln(
        'If that fails with INSTALL_FAILED_UPDATE_INCOMPATIBLE (a shell '
        'signed with a different debug key), run '
        '`adb uninstall $kShellPackage` first.',
      );
    return false;
  }

  host.out
    ..writeln(have)
    ..writeln(want);
  // Build (or reuse) the new shell before touching the device, so a failed
  // build never leaves the device without a shell.
  // install runs inside `flutter run`, which holds the SDK's startup lock.
  final apk = await ensureShellApk(host, sdk, alreadyLocked: true);
  if (apk == null) return false;

  // Shells built by other Flutter/AGP versions may be signed with a
  // different debug key, so `install -r` would fail with
  // INSTALL_FAILED_UPDATE_INCOMPATIBLE. Uninstall first; that fails
  // harmlessly when no shell is installed, so its result is ignored.
  try {
    await host.runner(
      'adb',
      adbArgs(<String>['uninstall', kShellPackage], serial: serial),
    );
  } on ProcessException {
    // adb itself is missing; the install below reports it.
  }
  if (await adb(<String>['install', apk]) == null) return false;
  host.out.writeln('Installed the Perch shell from $apk');
  return true;
}

String _describe(Duration d) =>
    d.inMilliseconds % 1000 == 0 ? '${d.inSeconds}s' : '${d.inMilliseconds}ms';

/// `adb shell run-as <shell package> <args>`.
List<String> _runAs(List<String> args) =>
    <String>['shell', 'run-as', kShellPackage, ...args];

/// Result of waiting for the shell's pid.
class _PidWait {
  const _PidWait.found(String this.pid) : terminated = false;
  const _PidWait.failed()
      : pid = null,
        terminated = false;
  const _PidWait.terminated()
      : pid = null,
        terminated = true;

  final String? pid;
  final bool terminated;
}

/// Runs `adb shell pidof` for the shell once.
///
/// Returns its pids (empty when the process isn't running, which pidof
/// reports by printing nothing or exiting non-zero), or null if adb itself
/// can't run.
Future<List<String>?> _pidsOfShell(
  ProcessRunner runner,
  String? serial,
  StringSink err,
) async {
  final ProcessResult result;
  try {
    result = await runner(
      'adb',
      adbArgs(<String>['shell', 'pidof', kShellPackage], serial: serial),
    );
  } on ProcessException catch (e) {
    err.writeln(
      'Could not run adb: ${e.message}. '
      'Make sure adb is installed and on your PATH.',
    );
    return null;
  }
  if (result.exitCode != 0) return const <String>[];
  return '${result.stdout}'
      .trim()
      .split(RegExp(r'\s+'))
      .where((pid) => int.tryParse(pid) != null)
      .toList();
}

/// Polls `adb shell pidof` until a shell process other than [oldPid] (the
/// one from before the restart, which may linger briefly) exists.
///
/// "Not running yet" just means poll again. Gives up after [timeout].
Future<_PidWait> _waitForPid({
  required ProcessRunner runner,
  required String? serial,
  required StringSink err,
  required Future<void>? terminate,
  required Duration interval,
  required Duration timeout,
  required String? oldPid,
}) async {
  var terminated = false;
  unawaited(terminate?.then((_) => terminated = true));
  final clock = Stopwatch()..start();
  while (true) {
    if (terminated) return const _PidWait.terminated();
    final pids = await _pidsOfShell(runner, serial, err);
    if (pids == null) return const _PidWait.failed();
    // Several pids are possible during a restart; take the first new one.
    for (final pid in pids) {
      if (pid != oldPid) return _PidWait.found(pid);
    }
    if (clock.elapsed >= timeout) {
      err
        ..writeln(
          'The Perch shell ($kShellPackage) did not start within '
          '${_describe(timeout)}.',
        )
        ..writeln('Check that the shell APK is installed on the device.');
      return const _PidWait.failed();
    }
    // Wake early on terminate instead of sleeping the whole interval.
    await Future.any(<Future<void>>[
      Future<void>.delayed(interval),
      if (terminate != null) terminate,
    ]);
  }
}

Future<int> _run({
  required ProcessRunner runner,
  required _Adb adb,
  required ProcessStarter starter,
  required String? serial,
  required StringSink out,
  required StringSink err,
  required Future<void>? terminate,
  required Duration bannerTimeout,
  required Duration pidPollInterval,
  required Duration pidTimeout,
}) async {
  // Note the running shell's pid first: right after force-stop, pidof can
  // still report the dying process, whose logs would be the wrong ones.
  final before = await _pidsOfShell(runner, serial, err);
  if (before == null) return exitProblem;
  final oldPid = before.isEmpty ? null : before.first;

  // Restart the shell so it boots the freshly pushed kernel. `-W` waits for
  // the launch to finish, so the new process exists when we poll.
  for (final step in <List<String>>[
    <String>['shell', 'am', 'force-stop', kShellPackage],
    <String>['shell', 'am', 'start', '-W', '-n', kShellActivity],
  ]) {
    if (await adb(step) == null) return exitProblem;
  }

  // Follow only the new shell process, so old logs (and a stale VM service
  // line from a previous run) can't be picked up.
  final wait = await _waitForPid(
    runner: runner,
    serial: serial,
    err: err,
    terminate: terminate,
    interval: pidPollInterval,
    timeout: pidTimeout,
    oldPid: oldPid,
  );
  if (wait.terminated) return exitOk;
  final pid = wait.pid;
  if (pid == null) return exitProblem;

  final Process logcat;
  try {
    logcat = await starter(
      'adb',
      adbArgs(<String>['logcat', '--pid=$pid', '-v', 'brief'], serial: serial),
    );
  } on ProcessException catch (e) {
    err.writeln('Could not start adb logcat: ${e.message}.');
    return exitProblem;
  }

  var found = false;
  final done = Completer<int>();
  Timer? bannerTimer;

  // Ends the session once: records [code], optionally kills logcat.
  void finish(int code, {required bool kill}) {
    if (done.isCompleted) return;
    bannerTimer?.cancel();
    done.complete(code);
    if (kill) logcat.kill();
  }

  // If the pushed kernel doesn't boot (e.g. built with another Flutter
  // version), the banner never appears; don't hang the Flutter tool forever.
  bannerTimer = Timer(bannerTimeout, () {
    err
      ..writeln(
        'The Perch shell did not report a Dart VM service within '
        '${_describe(bannerTimeout)}.',
      )
      ..writeln(
        'The pushed kernel probably failed to boot. The project must use the '
        "exact Flutter version the Perch shell was built with. Run "
        '`perch android uninstall` to go back to the shell\'s own app.',
      );
    finish(exitProblem, kill: true);
  });

  // Relay the app's `flutter`-tag log messages (prefix stripped) so the
  // Flutter tool shows them; it also scrapes our stdout for the VM line.
  unawaited(logcat.stderr.drain<void>().catchError((Object _) {}));
  final lines = logcat.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .listen(
    (line) {
      final message = stripLogcatPrefix(line);
      // The banner is detected on any line, tagged or not.
      final uri = parseVmServiceLine(message ?? line);
      if (uri != null) {
        found = true;
        bannerTimer?.cancel();
        out.writeln('$vmServiceBanner $uri');
      } else if (message != null) {
        // Empty and blank print() lines are relayed too.
        out.writeln(message);
      }
    },
    onError: (Object error) {
      err.writeln('Lost the adb logcat stream: $error');
      finish(exitProblem, kill: true);
    },
    onDone: () {
      if (done.isCompleted) return;
      if (!found) {
        err.writeln('adb logcat ended before the Dart VM service started.');
      }
      finish(found ? exitOk : exitProblem, kill: false);
    },
  );

  // Terminating (Ctrl-C / SIGTERM from the Flutter tool) is a normal end.
  unawaited(terminate?.then((_) => finish(exitOk, kill: true)));

  final code = await done.future;
  await lines.cancel();
  return code;
}

Future<int> _forward(
  _Adb adb,
  int hostPort,
  int devicePort,
  StringSink out,
  Future<void>? terminate,
) async {
  if (await adb(<String>['forward', 'tcp:$hostPort', 'tcp:$devicePort']) ==
      null) {
    return exitProblem;
  }
  out.writeln(kForwardReadyMarker);

  // Hold the forward until told to stop, then clean it up. A failed removal
  // is reported by adb() but does not fail the session.
  if (terminate == null) return exitOk;
  await terminate;
  await adb(<String>['forward', '--remove', 'tcp:$hostPort']);
  return exitOk;
}
