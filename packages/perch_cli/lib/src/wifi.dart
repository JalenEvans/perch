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
import 'android.dart' show projectDebugApplicationId;
import 'project_build.dart' show planProjectShell, projectUsesKotlin;
import 'project_inputs.dart' show nativePluginNames;
import 'device_label.dart';
import 'project_settings.dart';
import 'quiet_phone.dart';
import 'shell_build.dart' show ShellHost, planGenericShell, resolveFlutterSdk;
import 'shell_choice.dart';
import 'shell_options.dart';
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
ArgParser buildWifiParser() {
  final parser = ArgParser()
    ..addCommand('ping')
    ..addCommand('install')
    ..addCommand('run')
    ..addCommand('uninstall');
  // Which shell the phone runs the project in, as with the adb device.
  addShellOptions(parser);
  return parser;
}

/// Usage text for `perch wifi`.
String wifiUsage(ArgParser parser) => '''
Usage: perch wifi [--shell generic|project|auto] [--flavor <name>] <subcommand>

The commands the Flutter tool runs for the Wi-Fi device `perch-wifi` (see
`perch setup --wifi`); they talk to a running `perch serve`.

Subcommands:
  ping                 Whether a paired phone is in touch.
  install <bundle>     Publish a built bundle to the paired phones.
  run                  Wait for a phone to run it; print its VM service.
  uninstall            Nothing to do over Wi-Fi.

Options:
${parser.usage}''';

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

  final preference = shellOption(results);
  final flavor = flavorOption(results, usage);
  if (flavor != null && preference == ShellPreference.generic) {
    throw UsageException(
      '--flavor is for the project shell; it cannot be used with --shell '
      'generic.',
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
      return _guard(
        err,
        () => _install(host, rest.single, out, err,
            preference: preference, flavor: flavor, now: clock()),
      );
    default: // run
      return _guard(err, () async {
        final client = await _client(host);
        return _run(client, out, err, terminate, runTimeout,
            clock: clock, freshness: freshness);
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
      out.writeln(
          '${sanitizeForTerminal(device.model)} is connected to perch serve.');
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
  StringSink err, {
  required ShellPreference preference,
  required String? flavor,
  required DateTime now,
}) async {
  final bundle = localPath.length > 1
      ? localPath.replaceFirst(RegExp(r'[/\\]+$'), '')
      : localPath;
  final kernel = File('$bundle/kernel_blob.bin');
  if (!kernel.existsSync()) {
    err.writeln('No kernel_blob.bin found in "$localPath".');
    return exitProblem;
  }

  final client = await _client(host);
  final project = Directory(host.projectDir).absolute.path;
  // The shell is chosen like the adb flow chooses it.
  final choice = chooseShell(
    project,
    preference: preference,
    pluginNames: nativePluginNames(project),
  );
  if (choice.kind == ShellKind.project) {
    return _installProject(
        host, client, project, bundle, kernel, out, err, flavor, now);
  }

  final devices = await client.devices();
  if (devices.isEmpty) {
    err.writeln('No phone is paired with perch serve. $_openPerch');
    return exitProblem;
  }

  final sdk = await resolveFlutterSdk(host);
  if (sdk == null) return exitProblem;
  final engine = sdk.engineRev12;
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
    err.writeln(_mismatch(devices, wanted, now));
    return exitProblem;
  }

  return _publish(
    client,
    project,
    bundle,
    kernel,
    out,
    err,
    matching,
    <String, Object?>{
      'engineRev': engine,
      // The phone refuses to run it in a shell with another key.
      'shellKey': plan.key,
    },
  );
}

/// Publishes the bundle in [bundle] with the build fields [fields] (engine,
/// shell key, kind, ...) for the [matching] phones.
Future<int> _publish(
  ControlClient client,
  String project,
  String bundle,
  File kernel,
  StringSink out,
  StringSink err,
  Iterable<ControlDevice> matching,
  Map<String, Object?> fields,
) async {
  final name = _projectName(project);
  final staging = await Directory.systemTemp.createTemp('perch_wifi_');
  try {
    await _stageAssets(Directory(bundle), staging);
    final rev = await client.publish(<String, Object?>{
      'projectId': projectId(project),
      'projectName': name,
      ...fields,
      'kernelPath': kernel.absolute.path,
      'assetsDir': staging.path,
    });
    out.writeln(
      'Published $name to perch serve as rev $rev '
      '(${matching.map((d) => sanitizeForTerminal(d.model)).join(', ')} will '
      'pick it up).',
    );
    return exitOk;
  } on FileSystemException catch (e) {
    err.writeln(
      'Could not read the bundle in "$bundle": '
      '${e.osError?.message ?? e.message} (${e.path}).',
    );
    return exitProblem;
  } finally {
    await staging.delete(recursive: true);
  }
}

/// `perch setup --shell project[ --flavor <f>]`.
String _setupCommand(String? flavor) =>
    'perch setup --shell project${flavor == null ? '' : ' --flavor $flavor'}';

/// `wifi install` with the project shell: the phone must run the project's
/// own debug app built for this project (`-p<fingerprint>`).
Future<int> _installProject(
  ShellHost host,
  ControlClient client,
  String project,
  String bundle,
  File kernel,
  StringSink out,
  StringSink err,
  String? optionFlavor,
  DateTime now,
) async {
  // The Wi-Fi loader is Kotlin: a Java-only app has only the adb loader.
  if (!projectUsesKotlin(project)) {
    err.writeln(
      'This project needs the project shell (its own app), and its Android '
      'app has no Kotlin, which the Perch Wi-Fi loader needs. Run it over '
      'adb instead (`${_setupCommand(optionFlavor)}`, then `flutter run -d '
      'perch`), or add Kotlin to android/app to use Wi-Fi.',
    );
    return exitProblem;
  }
  // One perch-wifi entry serves every project: the flavor is this
  // project's (see resolveProjectFlavor).
  final resolved = resolveProjectFlavor(
    project,
    option: optionFlavor,
    projectsFile: projectsFilePath(
      environment: host.environment,
      operatingSystem: host.operatingSystem,
    ),
  );
  if (resolved.problem != null) {
    err.writeln(resolved.problem);
    return exitProblem;
  }
  final flavor = resolved.flavor;
  final sdk = await resolveFlutterSdk(host);
  if (sdk == null) return exitProblem;
  final plan = planProjectShell(host, sdk, projectDir: project, flavor: flavor);
  if (plan == null) return exitProblem;
  final appId = projectDebugApplicationId(project, flavor, err);
  if (appId == null) return exitProblem;

  final engine = sdk.engineRev12;
  final key = plan.fingerprint.fp8;
  final devices = await client.devices();
  final matching = devices.where((d) {
    final id = parseProjectBuildId(d.shellVersionName);
    return id != null && id.engineRev12 == engine && id.fingerprint == key;
  });
  if (matching.isEmpty) {
    // So the app can pair: the landing page offers it from now on.
    await client.registerApp(appId, _projectName(project));
    err
      ..writeln(
        devices.isEmpty
            ? 'No phone is paired with perch serve.'
            : 'No paired phone has the project shell this project needs '
                '(${plan.buildName}): '
                '${devices.map((d) => _described(d, now)).join('; ')}.',
      )
      ..writeln(
        'Install it once over adb (USB or adb wireless debugging): run '
        '`${_setupCommand(flavor)}`, then `flutter run -d perch`. Then scan '
        'the QR code `perch serve` shows with the phone and tap "Open '
        '${_projectName(project)}" to pair the app. $_reinstalled',
      );
    return exitProblem;
  }
  return _publish(
    client,
    project,
    bundle,
    kernel,
    out,
    err,
    matching,
    <String, Object?>{
      'engineRev': engine,
      'shellKey': key,
      'shellKind': kProjectShell,
      if (flavor != null) 'flavor': flavor,
      'appId': appId,
    },
  );
}

/// [d] named for people ([deviceLabel]) with the build it runs.
String _described(ControlDevice d, DateTime now) {
  final label = deviceLabel(
    model: d.model,
    shellVersionName: d.shellVersionName,
    appId: d.appId,
    lastSeen: d.lastSeen,
    now: now,
  );
  return parseShellBuildId(d.shellVersionName) == null &&
          parseProjectBuildId(d.shellVersionName) == null
      ? '$label has ${sanitizeForTerminal(d.shellVersionName)} (not a Perch build)'
      : '$label has ${sanitizeForTerminal(d.shellVersionName)}';
}

/// A phone keeps its pairing when its app is reinstalled; it reports the new
/// build with its next request.
const String _reinstalled =
    'If you just reinstalled it, open the app on the phone once after '
    'reinstalling (with perch serve running): it then reports its new build, '
    'no new pairing needed, and this works.';

String _mismatch(List<ControlDevice> devices, String wanted, DateTime now) {
  final described = devices.map((d) => _described(d, now)).join('; ');
  return 'No paired phone has the Perch shell this project needs '
      '($wanted): $described. Install the matching shell once over adb '
      '(USB or adb wireless debugging): run `perch prepare`, then '
      '`flutter run -d perch`. Then open Perch on the phone again. '
      '$_reinstalled';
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
  Duration runTimeout, {
  required DateTime Function() clock,
  required Duration freshness,
}) async {
  final session = await client.session();
  final rev = session.rev;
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

  // Only phones with the build the session is for: another app's (or
  // another shell's) status says nothing about this run.
  bool forThisSession(ControlDevice device) {
    final kind = session.shellKind;
    final key = session.shellKey;
    if (kind == null || key == null) return true;
    // Another project app with the same build (same native code) is not
    // this run's, when both apps are known.
    final app = session.appId;
    if (app != null && device.appId != null && device.appId != app) {
      return false;
    }
    final name = device.shellVersionName;
    if (kind == kProjectShell) {
      final id = parseProjectBuildId(name);
      return id != null &&
          id.fingerprint == key &&
          (session.engineRev == null || id.engineRev12 == session.engineRev);
    }
    final id = parseShellBuildId(name);
    return id != null &&
        id.templateHash == key &&
        (session.engineRev == null || id.engineRev12 == session.engineRev);
  }

  while (!stopping) {
    final devices = (await client.devices()).where(forThisSession);
    ControlDevice? failed;
    for (final device in devices) {
      final status = device.status;
      if (status == null || status.rev < rev) continue;
      final uri = status.vmServiceUri;
      if (status.state == DeviceState.running && uri != null) {
        out.writeln('The Dart VM service is listening on $uri');
        if (terminate == null) return exitOk;
        await _watchQuiet(client, forThisSession, out, stop, clock, freshness,
            () => stopping);
        return exitOk;
      }
      if (status.state == DeviceState.error) failed ??= device;
      final message = status.message;
      if (status.state == DeviceState.syncing &&
          message != null &&
          relayed[device.model] != message) {
        relayed[device.model] = message;
        out.writeln('${sanitizeForTerminal(device.model)}: '
            '${sanitizeForTerminal(message)}');
      }
    }
    if (failed != null) {
      final message = failed.status!.message;
      err.writeln(
        '${sanitizeForTerminal(failed.model)} could not run rev $rev: '
        '${message == null || message.isEmpty ? 'an error' : sanitizeForTerminal(message)}.',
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

/// While `flutter run` holds the session (until [stop]): when a phone of the
/// session ([watched]) that runs it goes quiet for [freshness] (the app went
/// to the background, the phone locked), says so once per lapse of that
/// phone (by its id: two phones of one model are two), and once per run how
/// to start again. A phone in touch never does.
Future<void> _watchQuiet(
  ControlClient client,
  bool Function(ControlDevice device) watched,
  StringSink out,
  Future<void> stop,
  DateTime Function() clock,
  Duration freshness,
  bool Function() stopping,
) async {
  final quiet = QuietPhoneWatch(freshness);
  while (!stopping()) {
    await Future.any(<Future<void>>[
      Future<void>.delayed(_runPollInterval),
      stop,
    ]);
    if (stopping()) return;
    final List<ControlDevice> devices;
    try {
      devices = await client.devices();
    } on ControlException {
      continue; // perch serve went away for a moment: look again.
    }
    for (final device in devices.where(watched)) {
      final status = device.status;
      quiet
          .check(
            device.id.isEmpty ? device.model : device.id,
            model: device.model,
            running: status != null &&
                status.state == DeviceState.running &&
                status.vmServiceUri != null,
            lastSeen: device.lastSeen,
            now: clock(),
          )
          .forEach(out.writeln);
    }
  }
}
