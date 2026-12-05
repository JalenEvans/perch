import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;
import 'package:yaml/yaml.dart';

import 'android.dart' show kNativeAssetsDir, kNativeAssetsManifest;
import 'common.dart';
import 'paths.dart';
import 'plugins.dart' show projectId;
import 'protocol/protocol.dart';
import 'serve/control_client.dart';
import 'serve/serve.dart';
import 'shell_build.dart' show ShellHost, planGenericShell, resolveFlutterSdk;
import 'shell_version.dart';

/// The top-level entries of a built bundle that are not published: the
/// kernel goes as the kernel, the shell has its own snapshots, and the native
/// assets Flutter builds for the Linux custom device must not shadow the
/// APK's own (flutter/flutter#187980).
const Set<String> _notAssets = <String>{
  'kernel_blob.bin',
  'vm_snapshot_data',
  'isolate_snapshot_data',
  kNativeAssetsManifest,
  kNativeAssetsDir,
};

/// How often `wifi run` looks at the phones while it waits.
const Duration _runPollInterval = Duration(milliseconds: 100);

/// Builds the parser for `perch wifi ...`.
ArgParser buildWifiParser() => ArgParser()
  ..addCommand('ping')
  ..addCommand('install')
  ..addCommand('run')
  ..addCommand('uninstall');

/// Usage text for `perch wifi`.
String wifiUsage(ArgParser parser) => '''
Usage: perch wifi <subcommand>

The commands the Flutter tool runs for the Wi-Fi device `perch-wifi` (see
`perch setup --wifi`); they talk to a running `perch serve`.

Subcommands:
  ping                 Whether a paired phone is in touch.
  install <bundle>     Publish a built bundle to the paired phones.
  run                  Wait for a phone to run it; print its VM service.
  uninstall            Nothing to do over Wi-Fi.''';

/// Runs `perch wifi ...` with already-parsed [results]. Throws
/// [UsageException] for bad usage.
Future<int> runWifi(
  ArgResults results, {
  required ArgParser parser,
  required ShellHost host,
  required StringSink out,
  required StringSink err,
  required DateTime Function() clock,
  required Future<void>? terminate,
  required Duration runTimeout,
  required Duration freshness,
}) async {
  final usage = wifiUsage(parser);
  final command = results.command;
  if (command == null) {
    throw UsageException(
      results.rest.isEmpty
          ? 'perch wifi needs a subcommand.'
          : 'Unknown wifi subcommand "${results.rest.first}".',
      usage,
    );
  }
  final rest = command.rest;
  if (command.name == 'install') {
    if (rest.length != 1) {
      throw UsageException(
        'wifi install takes exactly one path (the built bundle).',
        usage,
      );
    }
  } else if (rest.isNotEmpty) {
    throw UsageException(
      'wifi ${command.name} takes no arguments, got "${rest.join(' ')}".',
      usage,
    );
  }

  switch (command.name) {
    case 'uninstall':
      // A Wi-Fi session is replaced by the next install; nothing to remove.
      return exitOk;
    case 'ping':
      return _guard(err, () async {
        final client = await _client(host);
        return _ping(client, out, err, clock, freshness);
      });
    case 'install':
      return _guard(err, () => _install(host, rest.single, out, err));
    default: // run
      return _guard(err, () async {
        final client = await _client(host);
        return _run(client, out, err, terminate, runTimeout);
      });
  }
}

/// Runs [body]; a [ControlException] is its message and exit 1.
Future<int> _guard(StringSink err, Future<int> Function() body) async {
  try {
    return await body();
  } on ControlException catch (e) {
    err.writeln(e.message);
    return exitProblem;
  }
}

Future<ControlClient> _client(ShellHost host) {
  final String path;
  try {
    path = serveStatePath(
      environment: host.environment,
      operatingSystem: host.operatingSystem,
    );
  } on ServeException catch (e) {
    throw ControlException(ControlProblem.noState, e.message);
  }
  return ControlClient.open(path);
}

const String _openPerch =
    'Open Perch on your phone and connect it to `perch serve` (scan the QR '
    'code it shows); keep the phone unlocked and on the same Wi-Fi.';

Future<int> _ping(
  ControlClient client,
  StringSink out,
  StringSink err,
  DateTime Function() clock,
  Duration freshness,
) async {
  final devices = await client.devices();
  final now = clock();
  for (final device in devices.reversed) {
    final seen = device.lastSeen;
    if (device.status != null &&
        seen != null &&
        now.difference(seen) <= freshness) {
      out.writeln('${device.model} is connected to perch serve.');
      return exitOk;
    }
  }
  err.writeln(
    devices.isEmpty
        ? 'No phone is paired with perch serve. $_openPerch'
        : 'No paired phone has checked in within the last '
            '${freshness.inSeconds} s. $_openPerch',
  );
  return exitProblem;
}

Future<int> _install(
  ShellHost host,
  String localPath,
  StringSink out,
  StringSink err,
) async {
  final bundle = localPath.length > 1
      ? localPath.replaceFirst(RegExp(r'[/\\]+$'), '')
      : localPath;
  final kernel = File('$bundle/kernel_blob.bin');
  if (!kernel.existsSync()) {
    err.writeln('No kernel_blob.bin found in "$localPath".');
    return exitProblem;
  }

  final client = await _client(host);
  final devices = await client.devices();
  if (devices.isEmpty) {
    err.writeln('No phone is paired with perch serve. $_openPerch');
    return exitProblem;
  }

  final sdk = await resolveFlutterSdk(host);
  if (sdk == null) return exitProblem;
  final engine = sdk.engineRev12;
  final project = Directory(host.projectDir).absolute.path;
  // The generic shell perch would build for this project (the adb flow's
  // plan): a phone runs the project only with that engine AND that key
  // (template, recipe, native plugins, manifest additions).
  final plan = planGenericShell(host, sdk, projectDir: project);
  if (plan == null) return exitProblem;
  final wanted = '${sdk.version}-perch-$engine-t${plan.key}';
  final matching = devices.where((d) {
    final id = parseShellBuildId(d.shellVersionName);
    return id != null &&
        id.engineRev12 == engine &&
        id.templateHash == plan.key;
  });
  if (matching.isEmpty) {
    err.writeln(_mismatch(devices, wanted));
    return exitProblem;
  }

  final name = _projectName(project);
  final staging = await Directory.systemTemp.createTemp('perch_wifi_');
  try {
    await _stageAssets(Directory(bundle), staging);
    final rev = await client.publish(<String, Object?>{
      'projectId': projectId(project),
      'projectName': name,
      'engineRev': engine,
      // The phone refuses to run it in a shell with another key.
      'shellKey': plan.key,
      'kernelPath': kernel.absolute.path,
      'assetsDir': staging.path,
    });
    out.writeln(
      'Published $name to perch serve as rev $rev '
      '(${matching.map((d) => d.model).join(', ')} will pick it up).',
    );
    return exitOk;
  } on FileSystemException catch (e) {
    err.writeln(
      'Could not read the bundle in "$localPath": '
      '${e.osError?.message ?? e.message} (${e.path}).',
    );
    return exitProblem;
  } finally {
    await staging.delete(recursive: true);
  }
}

String _mismatch(List<ControlDevice> devices, String wanted) {
  final described = devices.map((d) {
    final id = parseShellBuildId(d.shellVersionName);
    return id == null
        ? '${d.model} has ${d.shellVersionName} (not a Perch shell build)'
        : '${d.model} has ${d.shellVersionName}';
  }).join('; ');
  return 'No paired phone has the Perch shell this project needs '
      '($wanted): $described. Install the matching shell once over adb '
      '(USB or adb wireless debugging): run `perch prepare`, then '
      '`flutter run -d perch`. Then open Perch on the phone again.';
}

/// The `name:` of the project's pubspec, else the directory's name.
String _projectName(String project) {
  try {
    final file = File('$project/pubspec.yaml');
    if (file.existsSync()) {
      final yaml = loadYaml(file.readAsStringSync());
      final name = yaml is YamlMap ? yaml['name'] : null;
      if (name is String && name.trim().isNotEmpty) return name.trim();
    }
  } on YamlException {
    // Fall back to the directory name.
  } on FileSystemException {
    // The same.
  }
  final parts = normalizePath(project).split('/')
    ..removeWhere((p) => p.isEmpty);
  return parts.isEmpty ? 'app' : parts.last;
}

/// Copies the assets of [bundle] (everything but [_notAssets] at its top) into
/// [staging], keeping the relative paths.
Future<void> _stageAssets(Directory bundle, Directory staging) async {
  final root = bundle.absolute.path;
  await for (final entity in bundle.absolute.list(recursive: true)) {
    if (entity is! File) continue;
    final relative = entity.path
        .substring(root.length)
        .replaceAll(r'\', '/')
        .replaceFirst(RegExp('^/+'), '');
    // By the top-level name: `native_assets/...` goes as a whole.
    final top = relative.split('/').first;
    if (_notAssets.contains(relative) ||
        (top == kNativeAssetsDir && relative.contains('/'))) {
      continue;
    }
    final target = File('${staging.path}/$relative');
    await target.parent.create(recursive: true);
    await entity.copy(target.path);
  }
}

Future<int> _run(
  ControlClient client,
  StringSink out,
  StringSink err,
  Future<void>? terminate,
  Duration runTimeout,
) async {
  final rev = await client.sessionRev();
  if (rev == 0) {
    err.writeln(
      'Nothing is published to perch serve yet: run `perch wifi install '
      '<bundle>` first (`flutter run -d perch-wifi` does both).',
    );
    return exitProblem;
  }

  var stopping = false;
  unawaited(terminate?.then((_) => stopping = true));
  final stop = terminate ?? Completer<void>().future;
  final watch = Stopwatch()..start();
  final relayed = <String, String>{};

  while (!stopping) {
    final devices = await client.devices();
    ControlDevice? failed;
    for (final device in devices) {
      final status = device.status;
      if (status == null || status.rev < rev) continue;
      final uri = status.vmServiceUri;
      if (status.state == DeviceState.running && uri != null) {
        out.writeln('The Dart VM service is listening on $uri');
        if (terminate == null) return exitOk;
        await terminate;
        return exitOk;
      }
      if (status.state == DeviceState.error) failed ??= device;
      final message = status.message;
      if (status.state == DeviceState.syncing &&
          message != null &&
          relayed[device.model] != message) {
        relayed[device.model] = message;
        out.writeln('${device.model}: $message');
      }
    }
    if (failed != null) {
      final message = failed.status!.message;
      err.writeln(
        '${failed.model} could not run rev $rev: '
        '${message == null || message.isEmpty ? 'an error' : message}.',
      );
      return exitProblem;
    }

    final left = runTimeout - watch.elapsed;
    if (left <= Duration.zero) {
      err.writeln(
        'No phone ran rev $rev within ${runTimeout.inSeconds} s. $_openPerch',
      );
      return exitProblem;
    }
    await Future.any(<Future<void>>[
      Future<void>.delayed(left < _runPollInterval ? left : _runPollInterval),
      stop,
    ]);
  }
  // Stopped by the Flutter tool (or Ctrl-C) while waiting: a normal end.
  return exitOk;
}
