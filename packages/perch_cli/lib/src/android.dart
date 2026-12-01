import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'common.dart';
import 'vm_service.dart';

/// Android package name of the prebuilt Perch shell APK.
const String kShellPackage = 'dev.perch.shell';

/// Component name used to launch the Perch shell with `am start -n`.
const String kShellActivity = '$kShellPackage/.MainActivity';

/// World-writable device path the kernel is pushed to before `run-as` copies
/// it into the app (adb can't write the app's own dirs directly).
const String kStagingPath = '/data/local/tmp/perch_kernel_blob.bin';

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

/// Builds the parser for `perch android ...`.
ArgParser buildAndroidParser() {
  return ArgParser()
    ..addOption('serial', help: 'adb serial of the target device.')
    ..addCommand('ping')
    ..addCommand('install')
    ..addCommand('uninstall')
    ..addCommand('run')
    ..addCommand('forward');
}

/// Usage text for `perch android`.
String androidUsage(ArgParser parser) => '''
Usage: perch android [--serial <id>] <subcommand>

Subcommands:
  ping                         Exit 0 if a device is ready over adb.
  install <localPath>          Copy <localPath>/kernel_blob.bin into the shell.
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
      return _install(adb, rest.single, out, err);
    case 'uninstall':
      expectArgs(0, '');
      // Non-zero (e.g. shell not installed, so run-as fails) exits 1.
      final removed = await adb(_runAs(<String>['rm', '-f', kAppKernelPath]));
      return removed == null ? exitProblem : exitOk;
    case 'run':
      expectArgs(0, '');
      return _run(adb, starter, serial, out, err, terminate, bannerTimeout);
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
  StringSink out,
  StringSink err,
) async {
  // Only the kernel is pushed: the shell's own snapshots match its engine.
  final base = localPath.replaceFirst(RegExp(r'[/\\]+$'), '');
  final kernel = '$base/$_kernelBlob';
  if (!File(kernel).existsSync()) {
    err.writeln('No $_kernelBlob found in "$localPath".');
    return exitProblem;
  }
  // adb can't write the app's private dirs, so stage in /data/local/tmp and
  // let `run-as` (which runs as the app, cwd = its data dir) copy it in.
  if (await adb(<String>['push', kernel, kStagingPath]) == null) {
    return exitProblem;
  }
  final copied = await adb(_runAs(<String>['mkdir', '-p', _appKernelDir])) !=
          null &&
      await adb(_runAs(<String>['cp', kStagingPath, kAppKernelPath])) != null;

  // Always remove the staged copy. A failed cleanup is reported by adb() but
  // doesn't fail an otherwise successful install.
  await adb(<String>['shell', 'rm', '-f', kStagingPath]);

  if (!copied) return exitProblem;
  out.writeln('Installed $kernel to $kShellPackage:$kAppKernelPath');
  return exitOk;
}

String _describe(Duration d) =>
    d.inMilliseconds % 1000 == 0 ? '${d.inSeconds}s' : '${d.inMilliseconds}ms';

/// `adb shell run-as <shell package> <args>`.
List<String> _runAs(List<String> args) =>
    <String>['shell', 'run-as', kShellPackage, ...args];

Future<int> _run(
  _Adb adb,
  ProcessStarter starter,
  String? serial,
  StringSink out,
  StringSink err,
  Future<void>? terminate,
  Duration bannerTimeout,
) async {
  // Clear old logs so a stale VM service line can't be picked up, then
  // restart the shell so it boots the freshly pushed kernel.
  for (final step in <List<String>>[
    <String>['logcat', '-c'],
    <String>['shell', 'am', 'force-stop', kShellPackage],
    <String>['shell', 'am', 'start', '-n', kShellActivity],
  ]) {
    if (await adb(step) == null) return exitProblem;
  }

  final Process logcat;
  try {
    logcat = await starter(
      'adb',
      adbArgs(<String>['logcat', '-s', 'flutter'], serial: serial),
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

  // Relay only the VM service line: the Flutter tool scrapes our stdout.
  unawaited(logcat.stderr.drain<void>().catchError((Object _) {}));
  final lines = logcat.stdout
      .transform(const Utf8Decoder(allowMalformed: true))
      .transform(const LineSplitter())
      .listen(
    (line) {
      final uri = parseVmServiceLine(line);
      if (uri == null) return;
      found = true;
      bannerTimer?.cancel();
      out.writeln('$vmServiceBanner $uri');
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
