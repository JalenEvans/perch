import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'android_ids.dart';
import 'common.dart';
import 'logcat.dart';
import 'plugins.dart' show projectId;
import 'project_build.dart';
import 'project_inputs.dart';
import 'sdk.dart';
import 'shell_build.dart';
import 'shell_choice.dart';
import 'shell_options.dart';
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

/// The shell's asset overlay root (relative to its data dir); AssetOverlay
/// serves `<it>/assets/flutter_assets`.
const String _appResDir = 'files/perch/res';

/// The pushed kernel's version stamp, read by KernelSwap.
const String _kernelStampPath = 'files/perch/kernel.shell';

/// Printed by `perch android forward` once the port forward is in place.
const String kForwardReadyMarker = 'perch: forwarding ready';

const String _kernelBlob = 'kernel_blob.bin';

/// Returns adb [args], prefixed with `-s <serial>` when [serial] is given.
List<String> adbArgs(List<String> args, {String? serial}) =>
    serial == null ? List<String>.of(args) : <String>['-s', serial, ...args];

/// The `android` options that take a value, before the subcommand.
const List<String> _androidOptions = <String>['serial', 'shell', 'flavor'];

/// Whether [args] (the full `perch` command line) is a long-running command:
/// `prepare ...`, `serve ...`, `wifi run`, or
/// `android [--serial <id>] [--shell <s>] [--flavor <f>] run|forward ...`.
///
/// Such commands handle SIGINT/SIGTERM themselves to clean up; everything
/// else keeps the default signal behavior. An option value that is named
/// like a subcommand is still just the value.
bool isLongRunningCommand(List<String> args) {
  if (args.isNotEmpty && (args.first == 'prepare' || args.first == 'serve')) {
    return true;
  }
  if (args.length >= 2 && args[0] == 'wifi' && args[1] == 'run') return true;
  if (args.isEmpty || args.first != 'android') return false;
  var i = 1;
  while (i < args.length) {
    final arg = args[i];
    if (_androidOptions.any((o) => arg == '--$o')) {
      i += 2; // the option and its value
    } else if (_androidOptions.any((o) => arg.startsWith('--$o='))) {
      i += 1;
    } else {
      return arg == 'run' || arg == 'forward';
    }
  }
  return false;
}

/// Builds the parser for `perch android ...`.
ArgParser buildAndroidParser() {
  final parser = ArgParser()
    ..addOption('serial', help: 'adb serial of the target device.');
  addShellOptions(parser);
  return parser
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
Usage: perch android [--serial <id>] [--shell generic|project|auto]
                     [--flavor <name>] <subcommand>

Subcommands:
  ping                         Exit 0 if a device is ready over adb.
  install <localPath> [--no-auto-shell]
                               Make sure the installed shell matches the
                               project (building it if needed), then copy
                               <localPath>/kernel_blob.bin into it.
  uninstall                    Remove the pushed kernel.
  run                          Restart the shell and print its VM service URL.
  forward <hostPort> <devPort> Forward a port until terminated.

The shell is the generic Perch shell or the project's own debug app with the
Perch loader (--shell project); auto picks what the project (the current
directory) needs.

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
  final preference = shellOption(results);
  final flavor = flavorOption(results, usage);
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

  final projectDir =
      trimTrailingSeparators(Directory(host.projectDir).absolute.path);

  /// The app the kernel goes into: the generic shell, or the project's own
  /// app when the project shell is chosen. Null after a message.
  _Target? target({required bool launcher}) {
    final choice = chooseShell(
      projectDir,
      preference: preference,
      pluginNames: preference == ShellPreference.auto
          ? nativePluginNames(projectDir)
          : const <String>[],
    );
    if (choice.kind == ShellKind.generic) return const _Target.generic();
    return _projectTarget(projectDir, flavor, err, launcher: launcher);
  }

  switch (command.name) {
    case 'ping':
      expectArgs(0, '');
      return _ping(adb, serial, out, err);
    case 'install':
      expectArgs(1, ' <localPath>');
      return _install(
        adb,
        rest.single,
        hostPid,
        out,
        err,
        host: host,
        serial: serial,
        autoShell: !(command['no-auto-shell'] as bool),
        target: () => target(launcher: true),
        projectDir: projectDir,
        flavor: flavor,
      );
    case 'uninstall':
      expectArgs(0, '');
      final app = target(launcher: false);
      if (app == null) return exitProblem;
      return _uninstall(runner, err, app.package, serial);
    case 'run':
      expectArgs(0, '');
      final app = target(launcher: true);
      if (app == null) return exitProblem;
      // The Flutter tool runs this even after a failed install: never launch
      // a shell that can't boot this project's kernel.
      if (!await _shellIsRunnable(adb, host, app, err)) return exitProblem;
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
        target: app,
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

/// Removes the pushed kernel, assets and stamp from [package]; the app itself
/// is never uninstalled.
///
/// The Flutter tool calls this before every install, so a package that isn't
/// installed (`pm path` failing or printing no `package:` line) is nothing
/// to clean: exit 0, silently. A run-as "unknown package" (it went away
/// meanwhile) is success too; other failures exit 1.
Future<int> _uninstall(
  ProcessRunner runner,
  StringSink err,
  String package,
  String? serial,
) async {
  Future<ProcessResult?> call(List<String> args) async {
    try {
      return await runner('adb', adbArgs(args, serial: serial));
    } on ProcessException catch (e) {
      err.writeln(
        'Could not run adb: ${e.message}. '
        'Make sure adb is installed and on your PATH.',
      );
      return null;
    }
  }

  final path = await call(<String>['shell', 'pm', 'path', package]);
  if (path == null) return exitProblem;
  final installed = path.exitCode == 0 &&
      const LineSplitter()
          .convert('${path.stdout}')
          .any((line) => line.trim().startsWith('package:'));
  if (!installed) return exitOk;

  for (final args in <List<String>>[
    _runAs(package, <String>['rm', '-f', kAppKernelPath]),
    // Also drop the pushed assets and the kernel's version stamp, so the
    // shell boots fully back to its own app.
    _runAs(package, <String>['rm', '-rf', _appResDir, _kernelStampPath]),
  ]) {
    final result = await call(args);
    if (result == null) return exitProblem;
    if (result.exitCode == 0) continue;
    final stderrText = '${result.stderr}'.trim();
    // Uninstalled since `pm path`: nothing left to clean.
    if (stderrText.contains('unknown package')) return exitOk;
    err.writeln(
      '`adb ${adbArgs(args, serial: serial).join(' ')}` failed with exit code '
      '${result.exitCode}.',
    );
    if (stderrText.isNotEmpty) err.writeln(stderrText);
    return exitProblem;
  }
  return exitOk;
}

/// Whether the installed [app] is a perch build of the right kind (generic
/// or project) for the project SDK's engine. The build key and the native
/// fingerprint are not compared (install handles those); the engine check is
/// skipped when the SDK can't be found. Writes the refusal to [err].
Future<bool> _shellIsRunnable(
  _Adb adb,
  ShellHost host,
  _Target app,
  StringSink err,
) async {
  final dump = await adb(<String>['shell', 'dumpsys', 'package', app.package]);
  if (dump == null) return false;
  final versionName = parseShellVersionName('${dump.stdout}');
  final engine = versionName == null
      ? null
      : app.isProject
          ? parseProjectBuildId(versionName)?.engineRev12
          : parseShellBuildId(versionName)?.engineRev12;
  final sdkEngine = await _quietSdkEngine(host);
  if (engine != null && (sdkEngine == null || sdkEngine == engine)) {
    return true;
  }
  err
    ..writeln(
      "The Perch shell for this project isn't installed or is out of date; "
      'see the install error above.',
    )
    ..writeln(
      versionName == null
          ? '${app.package} is not installed on the device.'
          : '${app.package} on the device is $versionName'
              '${sdkEngine == null ? '' : ', but the project needs a perch '
                  '${app.isProject ? 'project' : 'shell'} build for engine '
                  '$sdkEngine'}.',
    );
  return false;
}

/// The project SDK's engine revision (12 hex), or null when the SDK can't be
/// found or read. Silent.
Future<String?> _quietSdkEngine(ShellHost host) async {
  try {
    final root = await locateFlutterRoot(
      env: host.environment,
      runner: host.runner,
      operatingSystem: host.operatingSystem,
    );
    if (root == null) return null;
    return readFlutterSdk(root).engineRev12;
  } on SdkDetectionException {
    return null;
  } on FileSystemException {
    return null;
  } on ProcessException {
    return null;
  }
}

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
  int hostPid,
  StringSink out,
  StringSink err, {
  required ShellHost host,
  required String? serial,
  required bool autoShell,
  required _Target? Function() target,
  required String projectDir,
  required String? flavor,
}) async {
  // The shell's own snapshots match its engine, so only the kernel and the
  // project's assets are pushed.
  final base = localPath.replaceFirst(RegExp(r'[/\\]+$'), '');
  final kernel = '$base/$_kernelBlob';
  if (!File(kernel).existsSync()) {
    err.writeln('No $_kernelBlob found in "$localPath".');
    return exitProblem;
  }

  if (isPubWorkspaceMember(projectDir)) {
    reportPubWorkspace(projectDir, err);
    return exitProblem;
  }

  final app = target();
  if (app == null) return exitProblem;
  final package = app.package;

  // The kernel only boots on a shell built from the same engine (and, for
  // the project shell, the same native code), so make sure the installed
  // shell matches first.
  final String? shellVersion;
  if (app.isProject) {
    shellVersion = await _ensureMatchingProjectShell(
      adb,
      host,
      package: package,
      serial: serial,
      autoShell: autoShell,
      projectDir: projectDir,
      flavor: flavor,
    );
  } else {
    shellVersion = await _ensureMatchingShell(
      adb,
      host,
      serial: serial,
      autoShell: autoShell,
      projectDir: projectDir,
    );
  }
  if (shellVersion == null) return exitProblem;

  // The generic shell is shared by every project: its app data (prefs,
  // databases, files) must not leak from one project into the next.
  final id = projectId(projectDir);
  if (!app.isProject) {
    final stored = await _readStoredProjectId(host.runner, serial);
    if (stored != null && stored != id) {
      if (await adb(<String>['shell', 'pm', 'clear', kShellPackage]) == null) {
        return exitProblem;
      }
      out.writeln(
        'Cleared the app data of $kShellPackage (it belonged to another '
        'project).',
      );
    }
  }

  // adb can't write the app's private dirs, so stage in /data/local/tmp and
  // let `run-as` (which runs as the app, cwd = its data dir) copy it in.
  final staging = stagingPath(hostPid);
  if (await adb(<String>['push', kernel, staging]) == null) {
    return exitProblem;
  }
  final copied =
      // adb push leaves the file readable only by the shell user; the app's
      // run-as cp needs it world-readable.
      await adb(<String>['shell', 'chmod', 'a+r', staging]) != null &&
          await adb(_runAs(package, <String>['mkdir', '-p', _appKernelDir])) !=
              null &&
          // Plain cp (no -p) on purpose: the loader's skip-copy check relies
          // on cp NOT preserving mtime, so a re-pushed kernel looks newer.
          await adb(_runAs(package, <String>['cp', staging, kAppKernelPath])) !=
              null;

  // Always remove the staged copy. A failed cleanup is reported by adb() but
  // doesn't fail an otherwise successful install.
  await adb(<String>['shell', 'rm', '-f', staging]);

  if (!copied) return exitProblem;

  // Record which shell this kernel is for. The shell ignores a kernel whose
  // stamp doesn't match its own versionName (e.g. after a shell reinstall),
  // so a missing stamp means the kernel won't be used: stop here.
  final stamp = "'echo $shellVersion > $_kernelStampPath'";
  if (await adb(_runAs(package, <String>['sh', '-c', stamp])) == null) {
    return exitProblem;
  }
  if (!app.isProject) {
    final record = "'echo $id > $_projectIdPath'";
    if (await adb(_runAs(package, <String>['sh', '-c', record])) == null) {
      return exitProblem;
    }
  }
  out.writeln('Installed $kernel to $package:$kAppKernelPath');

  if (!await _pushAssets(adb, package, base, hostPid, out)) {
    return exitProblem;
  }
  return exitOk;
}

/// Which project the generic shell's app data belongs to (relative to its
/// data dir).
const String _projectIdPath = 'files/perch/project';

/// The project id the generic shell on the device holds, or null when there
/// is none: no file, an empty one, or `cat` (or adb) failing.
Future<String?> _readStoredProjectId(
  ProcessRunner runner,
  String? serial,
) async {
  final ProcessResult result;
  try {
    result = await runner(
      'adb',
      adbArgs(
        _runAs(kShellPackage, <String>['cat', _projectIdPath]),
        serial: serial,
      ),
    );
  } on ProcessException {
    return null;
  }
  if (result.exitCode != 0) return null;
  final id = '${result.stdout}'.trim();
  return id.isEmpty ? null : id;
}

/// The app perch pushes kernels into and launches.
class _Target {
  /// The generic Perch shell.
  const _Target.generic()
      : package = kShellPackage,
        component = kShellActivity,
        isProject = false;

  /// The project's own debug app.
  const _Target.project(this.package, this.component) : isProject = true;

  /// Its Android package.
  final String package;

  /// `<package>/<activity>` to launch; null when not needed.
  final String? component;

  /// Whether it is the project shell.
  final bool isProject;

  /// How messages name it.
  String get label => isProject
      ? 'The project shell ($package)'
      : 'The Perch shell ($kShellPackage)';
}

/// The applicationId of the project's debug build (with [flavor]), which the
/// project shell installs as; null after a message on [err] when it can't be
/// worked out statically.
String? projectDebugApplicationId(
  String projectDir,
  String? flavor,
  StringSink err,
) =>
    _projectTarget(projectDir, flavor, err, launcher: false)?.package;

/// The project's app as the project shell: its debug applicationId (with
/// [flavor]) and, when [launcher] is set, its launcher activity. Returns
/// null after a message when either can't be worked out statically.
_Target? _projectTarget(
  String projectDir,
  String? flavor,
  StringSink err, {
  required bool launcher,
}) {
  if (!Directory('$projectDir/android').existsSync()) {
    err.writeln(
      'The project in $projectDir has no android/ directory, so it has no '
      'project shell. Use the generic shell (--shell generic).',
    );
    return null;
  }
  String? read(String path) {
    final file = File('$projectDir/$path');
    try {
      return file.existsSync() ? file.readAsStringSync() : null;
    } on FileSystemException {
      return null;
    }
  }

  final gradleName =
      File('$projectDir/android/app/build.gradle.kts').existsSync()
          ? 'android/app/build.gradle.kts'
          : 'android/app/build.gradle';
  final gradle = read(gradleName);
  final manifest = read(kMainManifest);
  final package = resolveApplicationId(
    buildGradle: gradle,
    manifest: manifest,
    flavor: flavor,
  );
  if (package == null) {
    err
      ..writeln(
        'Could not work out the applicationId of the project\'s debug build'
        '${flavor == null ? '' : ' (flavor $flavor)'} from '
        '$projectDir/$gradleName.',
      )
      ..writeln(
        'The project shell needs it as a plain string: applicationId (or '
        'namespace) and any applicationIdSuffix must be string literals'
        '${flavor == null ? '' : ', and the flavor must be defined there'}.',
      );
    return null;
  }
  if (!launcher) return _Target.project(package, null);

  final namespace = (gradle == null ? null : gradleNamespace(gradle)) ??
      resolveApplicationId(manifest: manifest) ??
      package;
  final activity = manifest == null
      ? null
      : resolveLauncherActivity(manifest, namespace: namespace);
  if (activity == null) {
    err.writeln(
      'Could not find the launcher activity (an <activity> with a MAIN/'
      'LAUNCHER intent-filter) in $projectDir/$kMainManifest; the project '
      'shell is started through it.',
    );
    return null;
  }
  return _Target.project(package, '$package/$activity');
}

/// Bundle entries that are not assets: the kernel (pushed separately), the
/// two snapshots (the shell's own must match its engine), and the native
/// assets Flutter 3.38+ builds for the Linux custom device (the APK's own
/// `NativeAssetsManifest.json` must win; flutter/flutter#187980).
const Set<String> _notAssets = <String>{
  _kernelBlob,
  'vm_snapshot_data',
  'isolate_snapshot_data',
  kNativeAssetsManifest,
  kNativeAssetsDir,
};

/// The native assets manifest Flutter writes into the bundle.
const String kNativeAssetsManifest = 'NativeAssetsManifest.json';

/// The directory of native libraries Flutter writes into the bundle.
const String kNativeAssetsDir = 'native_assets';

/// The top-level names in the `flutter_assets` [bundleDir] to push as
/// assets: everything except the kernel, the two snapshots and the native
/// assets (top level only), sorted by code unit so the push order is
/// deterministic.
List<String> assetEntriesToPush(String bundleDir) {
  final names = <String>[];
  for (final entity in Directory(bundleDir).listSync(followLinks: false)) {
    final name = entity.path.split(RegExp(r'[/\\]')).last;
    if (!_notAssets.contains(name)) names.add(name);
  }
  return names..sort();
}

/// The device dir assets are staged in, keyed like [stagingPath].
String _assetStagingDir(int hostPid) => '/data/local/tmp/perch_assets_$hostPid';

/// Pushes the bundle's assets into `files/perch/res/assets/flutter_assets`,
/// where the shell's AssetOverlay serves them over its own.
///
/// Stages in /data/local/tmp, then one `run-as` script swaps the app's copy
/// (removing assets the project no longer has). The staging dir is always
/// removed; a failed removal alone doesn't fail the install. Returns false
/// after a message on failure. Does nothing when there are no assets.
Future<bool> _pushAssets(
  _Adb adb,
  String package,
  String bundleDir,
  int hostPid,
  StringSink out,
) async {
  final entries = assetEntriesToPush(bundleDir);
  if (entries.isEmpty) return true;
  final staging = _assetStagingDir(hostPid);

  var ok = await adb(<String>['shell', 'mkdir', '-p', staging]) != null;
  for (final entry in entries) {
    if (!ok) break;
    // A trailing slash pushes files and directories alike into the dir.
    ok = await adb(<String>['push', '$bundleDir/$entry', '$staging/']) != null;
  }
  if (ok) {
    // Make the staged tree readable (and its dirs traversable) for the app's
    // run-as cp; adb push leaves it private to the shell user.
    ok = await adb(<String>['shell', 'chmod', '-R', 'a+rX', staging]) != null;
  }
  if (ok) {
    final script = 'rm -rf $_appResDir && mkdir -p $_appResDir/assets && '
        'cp -r $staging $_appResDir/assets/flutter_assets';
    ok = await adb(_runAs(package, <String>['sh', '-c', "'$script'"])) != null;
  }

  await adb(<String>['shell', 'rm', '-rf', staging]);
  if (ok) out.writeln('Installed ${entries.length} asset entries');
  return ok;
}

/// Makes sure the installed shell was built for the project SDK's engine and
/// from this perch's shell template and recipe, (re)installing a cached or
/// freshly built one if not.
///
/// Returns the versionName of the shell now on the device (the kernel's
/// stamp), or null after writing a message on failure, or when [autoShell]
/// is off and the shell doesn't match.
Future<String?> _ensureMatchingShell(
  _Adb adb,
  ShellHost host, {
  required String? serial,
  required bool autoShell,
  required String projectDir,
}) async {
  final sdk = await resolveFlutterSdk(host);
  if (sdk == null) return null;
  final plan = planGenericShell(host, sdk, projectDir: projectDir);
  if (plan == null) return null;

  final dump =
      await adb(<String>['shell', 'dumpsys', 'package', kShellPackage]);
  if (dump == null) return null;
  final versionName = parseShellVersionName('${dump.stdout}');
  final installed = versionName == null ? null : parseShellBuildId(versionName);
  // The kernel format follows the engine's Dart VM, and the build key
  // catches shells built from older perch code (e.g. a KernelSwap fix). The
  // Flutter version string itself doesn't matter.
  final sameEngine =
      installed != null && installed.engineRev12 == sdk.engineRev12;
  if (sameEngine && installed.templateHash == plan.key) {
    return versionName;
  }

  final String have;
  if (versionName == null) {
    have = 'The Perch shell is not installed on the device.';
  } else if (sameEngine) {
    have = 'The installed Perch shell ($versionName) was built by a '
        'different perch version or for other plugins or manifest entries.';
  } else {
    have = 'The installed Perch shell ($versionName) was not built for this '
        'project\'s Flutter SDK.';
  }
  final want = 'It needs ${shellBuildName(sdk, plan.key)} '
      '(Flutter ${sdk.version}, engine ${sdk.engineRev12}).';

  if (!autoShell) {
    final cacheRoot = host.resolveCacheRoot();
    if (cacheRoot == null) return null;
    final apk = shellApkPath(cacheRoot, sdk.engineRev12, plan.key);
    host.err
      ..writeln(have)
      ..writeln(want)
      ..writeln('To fix it, run `perch shell build`, then `adb install $apk`.')
      ..writeln(
        'If that fails with INSTALL_FAILED_UPDATE_INCOMPATIBLE (a shell '
        'signed with a different debug key), run '
        '`adb uninstall $kShellPackage` first.',
      );
    return null;
  }

  host.out
    ..writeln(have)
    ..writeln(want);
  // Build (or reuse) the new shell before touching the device, so a failed
  // build never leaves the device without a shell.
  // install runs inside `flutter run`, which holds the SDK's startup lock.
  final apk = await ensureShellApk(host, sdk, plan, alreadyLocked: true);
  if (apk == null) return null;

  // In place first: -r keeps the shell's data (the phone's pairing, cached
  // projects and recents); -d allows a lower versionCode.
  final inPlace = <String>['install', '-r', '-d', apk];
  final ProcessResult result;
  try {
    result = await host.runner('adb', adbArgs(inPlace, serial: serial));
  } on ProcessException catch (e) {
    host.err.writeln(
      'Could not run adb: ${e.message}. '
      'Make sure adb is installed and on your PATH.',
    );
    return null;
  }
  final output = '${result.stdout}\n${result.stderr}'.trim();
  // Older adb versions exit 0 and only print the failure.
  if (result.exitCode != 0 || output.contains('Failure [')) {
    if (!output.contains('INSTALL_FAILED_UPDATE_INCOMPATIBLE')) {
      host.err.writeln(
        '`adb ${adbArgs(inPlace, serial: serial).join(' ')}` failed with '
        'exit code ${result.exitCode}.',
      );
      if (output.isNotEmpty) host.err.writeln(output);
      return null;
    }
    // A shell signed by another machine (another debug key) can only be
    // replaced by uninstalling it, which erases its data. The uninstall
    // fails harmlessly when nothing is installed, so its result is ignored.
    host.out.writeln(
      'The Perch shell on the phone was signed with a different key (another '
      'machine or an older Android build setup), so its data (pairing, cached '
      'projects) is reset: reinstalling it.',
    );
    try {
      await host.runner(
        'adb',
        adbArgs(<String>['uninstall', kShellPackage], serial: serial),
      );
    } on ProcessException {
      // adb itself is missing; the install below reports it.
    }
    if (await adb(<String>['install', apk]) == null) return null;
  }
  host.out.writeln('Installed the Perch shell from $apk');
  return shellBuildName(sdk, plan.key);
}

/// Makes sure the project's own app on the device is the project shell
/// build for the project's current native code, SDK engine and [flavor],
/// (re)installing it with `adb install -r -d` (which keeps the app's data)
/// if not, also over an app that isn't a perch build.
///
/// The app is never uninstalled: when the install is refused because of a
/// different signing key, this stops and tells the user to run
/// `adb uninstall`.
///
/// Returns the versionName now on the device (the kernel's stamp), or null
/// after writing a message.
Future<String?> _ensureMatchingProjectShell(
  _Adb adb,
  ShellHost host, {
  required String package,
  required String? serial,
  required bool autoShell,
  required String projectDir,
  required String? flavor,
}) async {
  final sdk = await resolveFlutterSdk(host);
  if (sdk == null) return null;
  final plan = planProjectShell(
    host,
    sdk,
    projectDir: projectDir,
    flavor: flavor,
  );
  if (plan == null) return null;

  final adbUninstall = 'adb ${adbArgs(<String>[
        'uninstall',
        package
      ], serial: serial).join(' ')}';
  final dump = await adb(<String>['shell', 'dumpsys', 'package', package]);
  if (dump == null) return null;
  final versionName = parseShellVersionName('${dump.stdout}');
  final installed =
      versionName == null ? null : parseProjectBuildId(versionName);
  if (installed != null &&
      installed.engineRev12 == sdk.engineRev12 &&
      installed.fingerprint == plan.fingerprint.fp8) {
    return versionName;
  }

  final String have;
  if (versionName == null) {
    have = 'The project shell ($package) is not installed on the device.';
  } else if (installed == null) {
    // E.g. a normal `flutter run` debug build: replaced in place below,
    // which keeps its data.
    have = '$package on the device ($versionName) is not a Perch project '
        'shell build; it is replaced in place, keeping its data.';
  } else {
    have = 'The installed project shell ($versionName) was built from other '
        'native code, for another Flutter engine or by another perch.';
  }
  final want = 'It needs ${plan.buildName} '
      '(Flutter ${sdk.version}, engine ${sdk.engineRev12}).';

  if (!autoShell) {
    final flavorArg = flavor == null ? '' : ' --flavor $flavor';
    host.err
      ..writeln(have)
      ..writeln(want)
      ..writeln(
        'To fix it, run `perch shell build --shell project$flavorArg`, then '
        '`adb install -r -d ${plan.apk}` (it keeps the app\'s data).',
      );
    return null;
  }

  host.out
    ..writeln(have)
    ..writeln(want);
  // Build (or reuse) it before touching the device; install runs inside
  // `flutter run`, which holds the SDK's startup lock.
  final apk = await ensureProjectShellApk(
    host,
    sdk,
    plan,
    alreadyLocked: true,
  );
  if (apk == null) return null;

  // -r keeps the app's data; -d allows a lower versionCode than the
  // installed app's (e.g. the user's own build), which only the same
  // signing key can replace anyway.
  final ProcessResult result;
  try {
    result = await host.runner(
      'adb',
      adbArgs(<String>['install', '-r', '-d', apk], serial: serial),
    );
  } on ProcessException catch (e) {
    host.err.writeln(
      'Could not run adb: ${e.message}. '
      'Make sure adb is installed and on your PATH.',
    );
    return null;
  }
  final output = '${result.stdout}\n${result.stderr}'.trim();
  // Older adb versions exit 0 and only print the failure.
  if (result.exitCode != 0 || output.contains('Failure [')) {
    if (output.contains('INSTALL_FAILED_UPDATE_INCOMPATIBLE')) {
      host.err
        ..writeln(
          'The $package on the device is signed with a different key than '
          'this debug build, so it can\'t be updated in place.',
        )
        ..writeln(
          'perch never uninstalls your app, since that erases its data. Run '
          '`$adbUninstall` yourself, then try again.',
        );
    } else {
      host.err.writeln(
        '`adb install -r -d $apk` failed with exit code ${result.exitCode}.',
      );
      if (output.isNotEmpty) host.err.writeln(output);
    }
    return null;
  }
  host.out.writeln('Installed the project shell from $apk');
  return plan.buildName;
}

String _describe(Duration d) =>
    d.inMilliseconds % 1000 == 0 ? '${d.inSeconds}s' : '${d.inMilliseconds}ms';

/// `adb shell run-as <package> <args>`.
List<String> _runAs(String package, List<String> args) =>
    <String>['shell', 'run-as', package, ...args];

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

/// Runs `adb shell pidof` for [package] once.
///
/// Returns its pids (empty when the process isn't running, which pidof
/// reports by printing nothing or exiting non-zero), or null if adb itself
/// can't run.
Future<List<String>?> _pidsOfShell(
  ProcessRunner runner,
  String package,
  String? serial,
  StringSink err,
) async {
  final ProcessResult result;
  try {
    result = await runner(
      'adb',
      adbArgs(<String>['shell', 'pidof', package], serial: serial),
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
  required _Target target,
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
    final pids = await _pidsOfShell(runner, target.package, serial, err);
    if (pids == null) return const _PidWait.failed();
    // Several pids are possible during a restart; take the first new one.
    for (final pid in pids) {
      if (pid != oldPid) return _PidWait.found(pid);
    }
    if (clock.elapsed >= timeout) {
      err
        ..writeln('${target.label} did not start within ${_describe(timeout)}.')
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
  required _Target target,
}) async {
  // Once the Flutter tool has asked us to stop, logcat ending is expected.
  var terminated = false;
  unawaited(terminate?.then((_) => terminated = true));

  // Note the running shell's pid first: right after force-stop, pidof can
  // still report the dying process, whose logs would be the wrong ones.
  final before = await _pidsOfShell(runner, target.package, serial, err);
  if (before == null) return exitProblem;
  final oldPid = before.isEmpty ? null : before.first;

  // Restart the shell so it boots the freshly pushed kernel. `-W` waits for
  // the launch to finish, so the new process exists when we poll.
  for (final step in <List<String>>[
    <String>['shell', 'am', 'force-stop', target.package],
    <String>['shell', 'am', 'start', '-W', '-n', target.component!],
  ]) {
    if (await adb(step) == null) return exitProblem;
  }

  // Follow only the new shell process, so old logs (and a stale VM service
  // line from a previous run) can't be picked up.
  final wait = await _waitForPid(
    runner: runner,
    target: target,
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
      if (!found && !terminated) {
        err.writeln('adb logcat ended before the Dart VM service started.');
      }
      finish(found || terminated ? exitOk : exitProblem, kill: false);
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
