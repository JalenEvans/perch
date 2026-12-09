import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'adb_parse.dart';
import 'build_hooks.dart';
import 'common.dart';
import 'device_label.dart' show sanitizeForTerminal;
import 'host_env.dart';
import 'jdk.dart';
import 'paths.dart';
import 'sdk.dart';
import 'serve/control_client.dart';
import 'serve/serve.dart' show ServeException, readServeState, serveStatePath;

/// How a doctor check came out.
enum CheckStatus {
  /// Fine.
  pass,

  /// Works, but something may get in the way; exit code stays 0.
  warn,

  /// Perch can't work like this; `perch doctor` exits 1.
  fail,
}

/// One line of `perch doctor`.
class DoctorCheck {
  /// Creates a result; [hint] is for WARN and FAIL.
  const DoctorCheck(this.name, this.status, this.detail, [this.hint]);

  /// What was checked, e.g. `adb`.
  final String name;

  /// The outcome.
  final CheckStatus status;

  /// What was found.
  final String detail;

  /// How to fix it; null for PASS.
  final String? hint;
}

/// Checks the `adb devices -l` [devices]: PASS when there is at least one
/// and all are ready, else WARN naming the problem devices with a hint.
DoctorCheck checkAdbDevices(List<AdbDevice> devices) {
  String describe(AdbDevice d) {
    // The model is what the device reports about itself.
    final model = d.model;
    return model == null
        ? d.serial
        : '${d.serial} (${sanitizeForTerminal(model)})';
  }

  if (devices.isEmpty) {
    return const DoctorCheck(
      'Devices',
      CheckStatus.warn,
      'no device attached',
      'Connect a device with USB debugging on, or pair one over Wi-Fi '
          '(Developer options > Wireless debugging, then `adb pair`), and '
          'check `adb devices`.',
    );
  }
  final bad = devices.where((d) => !d.isReady).toList();
  if (bad.isEmpty) {
    return DoctorCheck(
      'Devices',
      CheckStatus.pass,
      devices.map(describe).join(', '),
    );
  }
  final hints = <String>{};
  for (final d in bad) {
    if (d.state == 'unauthorized') {
      hints.add(
        'Unlock ${d.serial} and tap Allow on the "Allow USB debugging?" '
        'prompt (reconnect it if there is none).',
      );
    } else if (d.state == 'offline') {
      hints.add(
        'Reconnect ${d.serial} (or run `adb kill-server` and try again).',
      );
    } else if (d.state == 'no permissions') {
      hints.add(
        'Give your user access to ${d.serial} (Linux: udev rules and the '
        'plugdev group), then reconnect it.',
      );
    } else {
      hints.add('Bring ${d.serial} back to normal (it is in ${d.state}).');
    }
  }
  return DoctorCheck(
    'Devices',
    CheckStatus.warn,
    devices.map((d) => d.isReady ? describe(d) : '${d.serial} ${d.state}').join(
          ', ',
        ),
    hints.join(' '),
  );
}

/// Where the Flutter tool keeps its custom devices config, by its own rule:
/// on Windows `%APPDATA%\.flutter_custom_devices.json`; elsewhere the legacy
/// `$HOME/.flutter_custom_devices.json` if it exists, else
/// `$XDG_CONFIG_HOME/custom_devices.json`, else
/// `$HOME/.config/flutter/custom_devices.json` (`.` without a HOME).
String customDevicesConfigPath({
  required Map<String, String> environment,
  required String operatingSystem,
  required bool Function(String path) fileExists,
}) {
  String? env(String key) =>
      envValue(environment, key, operatingSystem: operatingSystem);

  if (operatingSystem == 'windows') {
    return '${env('APPDATA') ?? '.'}\\.flutter_custom_devices.json';
  }
  final home = env('HOME') ?? '.';
  final legacy = '$home/.flutter_custom_devices.json';
  if (fileExists(legacy)) return legacy;
  final xdg = env('XDG_CONFIG_HOME');
  if (xdg != null) return '$xdg/custom_devices.json';
  return '$home/.config/flutter/custom_devices.json';
}

/// Runs `perch doctor`: prints the host OS, then one line per check (with a
/// `Fix:` line for WARN and FAIL), and returns 1 if any check FAILed.
///
/// [readFile] and [fileExists] reach the file system (the project's Gradle
/// wrapper, the SDK, the custom devices config, the perch command). Every
/// command gets [timeout]; one that hangs makes its check a WARN.
Future<int> runDoctor({
  required ProcessRunner runner,
  required StringSink out,
  required StringSink err,
  required String os,
  required Map<String, String> environment,
  required String projectDir,
  required FileReader readFile,
  required bool Function(String path) fileExists,
  required Duration timeout,
  List<String> Function(String directory)? listDir,
  String adb = 'adb',
  String Function(String path)? resolveLinks,
}) async {
  out.writeln('Host OS: $os');

  // Each command gets [timeout]: a hung flutter (waiting on the startup
  // lock) or adb server must not hang the doctor. Once a flutter command
  // has timed out, the next one would wait for the same lock: none runs.
  var flutterTimedOut = false;
  Future<ProcessResult?> tryRun(String executable, List<String> args) async {
    try {
      return await runner(executable, args).timeout(timeout);
    } on TimeoutException {
      if (executable == 'flutter') flutterTimedOut = true;
      return _timedOut;
    } on ProcessException {
      return null;
    }
  }

  // For the helpers that take a plain runner (the JDK and SDK lookups): a
  // timeout stays a [TimeoutException], so the check can say so.
  Future<ProcessResult> timedRunner(String executable, List<String> args) =>
      runner(executable, args).timeout(timeout);

  final flutter = await _flutterSdk(tryRun);
  final adbRun = await _adb(tryRun, adb);
  final adbRuns = adbRun.check;
  final adbInfo = adbRun.info;
  final adbCheck = adbInfo != null
      ? await _compareWithPathAdb(
          tryRun,
          adbRuns,
          adbInfo,
          adb,
          os,
          resolveLinks ?? _realPath,
        )
      : adbRuns;
  final devices = await _devices(tryRun);
  final jdk = await _jdk(
    timedRunner,
    environment,
    os,
    projectDir,
    readFile,
    listDir: listDir,
    fileExists: fileExists,
  );
  final DoctorCheck customDevicesCheck;
  final DoctorCheck perchDevice;
  if (flutterTimedOut) {
    customDevicesCheck = _skipped('Custom devices');
    perchDevice = _skipped('Perch device');
  } else {
    final customDevices = await _customDevices(tryRun);
    customDevicesCheck = customDevices.check;
    perchDevice = await _perchDevice(
      tryRun,
      customDevices,
      environment,
      os,
      readFile,
      fileExists,
    );
  }
  final checks = <DoctorCheck>[
    flutter,
    adbCheck,
    devices,
    jdk,
    customDevicesCheck,
    perchDevice,
    _androidSdk(
      environment,
      fileExists,
      os: os,
      adbWorks: adbRuns.status == CheckStatus.pass,
      adb: adb,
    ),
    // Only for those who use the Wi-Fi launcher (a serve.json exists).
    // Flutter 3.38..3.49 cannot run build hooks on a custom device.
    if (_buildHooks(flutter, projectDir, readFile, fileExists)
        case final hooks?)
      hooks,
    if (await _wifi(environment, os, timeout) case final wifi?) wifi,
  ];

  var failed = false;
  for (final c in checks) {
    final tag = switch (c.status) {
      CheckStatus.pass => 'PASS',
      CheckStatus.warn => 'WARN',
      CheckStatus.fail => 'FAIL',
    };
    out.writeln('$tag  ${c.name}: ${c.detail}');
    final hint = c.hint;
    if (c.status != CheckStatus.pass && hint != null) {
      out.writeln('      Fix: $hint');
    }
    if (c.status == CheckStatus.fail) failed = true;
  }
  return failed ? exitProblem : exitOk;
}

/// A WARN when the project's Flutter (the version the [flutter] check
/// reports) breaks build hooks and the project has packages with them; null
/// (no line) otherwise. Never a FAIL.
DoctorCheck? _buildHooks(
  DoctorCheck flutter,
  String projectDir,
  FileReader readFile,
  bool Function(String path) fileExists,
) {
  if (flutter.status != CheckStatus.pass) return null;
  // The check's detail is `<frameworkVersion>[ (<channel>)]`.
  final version = flutter.detail.split(' ').first;
  if (!flutterBreaksBuildHooks(version)) return null;
  final config = readFile('$projectDir/.dart_tool/package_config.json');
  if (config == null) return null;
  final packages = packagesWithBuildHooks(
    packageConfigJson: config,
    projectDir: projectDir,
    fileExists: fileExists,
  );
  if (packages.isEmpty) return null;
  return DoctorCheck(
    'Build hooks',
    CheckStatus.warn,
    buildHooksSummary(packages),
    buildHooksHint,
  );
}

/// The Wi-Fi launcher: null (no line at all) without a usable
/// `<home>/.perch/serve.json`; else whether its `perch serve` answers and has
/// paired phones. Never a FAIL: Wi-Fi is optional.
Future<DoctorCheck?> _wifi(
  Map<String, String> environment,
  String os,
  Duration timeout,
) async {
  final String path;
  try {
    path = serveStatePath(environment: environment, operatingSystem: os);
  } on ServeException {
    return null;
  }
  if (await readServeState(path) == null) return null;
  final List<ControlDevice> devices;
  try {
    final client = await ControlClient.open(path, timeout: timeout);
    devices = await client.devices();
  } on ControlException catch (e) {
    if (e.problem == ControlProblem.noState) return null;
    return DoctorCheck(
      'Wi-Fi',
      CheckStatus.warn,
      'perch serve does not answer (serve.json at $path)',
      'Start it again: run `perch serve` (or delete $path if you no longer '
          'use Wi-Fi).',
    );
  }
  if (devices.isEmpty) {
    return const DoctorCheck(
      'Wi-Fi',
      CheckStatus.warn,
      'perch serve is running, no phone is paired',
      'Open Perch on your phone and scan the QR code `perch serve` shows.',
    );
  }
  return DoctorCheck(
    'Wi-Fi',
    CheckStatus.pass,
    'perch serve is running; paired: '
        '${devices.map((d) => sanitizeForTerminal(d.model)).join(', ')}',
  );
}

/// What a [_TryRun] gives for a command that did not finish in time (null:
/// the command could not run at all).
final ProcessResult _timedOut = ProcessResult(-1, -1, '', '');

bool _isTimeout(ProcessResult? result) => identical(result, _timedOut);

/// A flutter check not run because an earlier flutter command timed out.
DoctorCheck _skipped(String name) => DoctorCheck(
      name,
      CheckStatus.warn,
      'skipped: flutter timed out',
      _flutterTimeoutHint,
    );

const String _flutterTimeoutHint =
    'The command timed out; another flutter command may hold the startup '
    'lock. Let it finish (or stop it), then run `perch doctor` again.';
const String _adbTimeoutHint =
    'adb did not respond; try `adb kill-server`, then run `perch doctor` '
    'again.';

typedef _TryRun = Future<ProcessResult?> Function(
  String executable,
  List<String> args,
);

String _firstLine(Object? text) {
  final lines = const LineSplitter()
      .convert('$text')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty);
  return lines.isEmpty ? '' : lines.first;
}

Future<DoctorCheck> _flutterSdk(_TryRun run) async {
  const name = 'Flutter SDK';
  const hint = 'Install Flutter and put its bin directory on your PATH '
      '(https://docs.flutter.dev/get-started/install).';
  final result = await run('flutter', <String>['--version', '--machine']);
  if (_isTimeout(result)) {
    return const DoctorCheck(
      name,
      CheckStatus.warn,
      '`flutter --version --machine` timed out',
      _flutterTimeoutHint,
    );
  }
  if (result == null) {
    return const DoctorCheck(
      name,
      CheckStatus.fail,
      'could not run flutter',
      hint,
    );
  }
  if (result.exitCode != 0) {
    final why = _firstLine(result.stderr);
    return DoctorCheck(
      name,
      CheckStatus.fail,
      '`flutter --version --machine` failed with exit code '
      '${result.exitCode}${why.isEmpty ? '' : ': $why'}',
      hint,
    );
  }
  final info = _parseFlutterVersion(result.stdout);
  if (info == null) {
    return const DoctorCheck(
      name,
      CheckStatus.fail,
      'could not read frameworkVersion from `flutter --version --machine`',
      'Run `flutter doctor` to repair the Flutter SDK.',
    );
  }
  return DoctorCheck(name, CheckStatus.pass, info);
}

/// `<frameworkVersion>[ (<channel>)]` from `flutter --version --machine`
/// [stdout], or null. Text around the JSON object (a "Waiting for another
/// flutter command..." preamble, a trailing notice) is ignored.
String? _parseFlutterVersion(Object? stdout) {
  if (stdout is! String) return null;
  final start = stdout.indexOf('{');
  final end = stdout.lastIndexOf('}');
  if (start == -1 || end < start) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(stdout.substring(start, end + 1));
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final version = decoded['frameworkVersion'];
  if (version is! String) return null;
  final channel = decoded['channel'];
  return channel is String ? '$version ($channel)' : version;
}

/// The adb check, and the version it read (null unless it passed).
class _AdbRun {
  const _AdbRun(this.check, [this.info]);

  final DoctorCheck check;
  final AdbVersionInfo? info;
}

/// The adb check, running [adb] (the resolved one; the doctor's runner maps
/// `adb` to it). An adb that isn't the bare one of the PATH is named.
Future<_AdbRun> _adb(_TryRun run, String adb) async {
  const name = 'adb';
  const hint = 'Install the Android SDK platform-tools and put adb on your '
      'PATH (https://developer.android.com/tools/releases/platform-tools).';
  final result = await run('adb', <String>['version']);
  if (_isTimeout(result)) {
    return const _AdbRun(
      DoctorCheck(
        name,
        CheckStatus.warn,
        '`adb version` did not finish',
        _adbTimeoutHint,
      ),
    );
  }
  if (result == null) {
    return const _AdbRun(
      DoctorCheck(name, CheckStatus.fail, 'could not run adb', hint),
    );
  }
  if (result.exitCode != 0) {
    return _AdbRun(
      DoctorCheck(
        name,
        CheckStatus.fail,
        '`adb version` failed with exit code ${result.exitCode}',
        hint,
      ),
    );
  }
  final info = parseAdbVersion('${result.stdout}');
  if (info == null) {
    return const _AdbRun(
      DoctorCheck(
        name,
        CheckStatus.fail,
        '`adb version` did not print adb\'s version',
        hint,
      ),
    );
  }
  final extras = <String>[
    if (info.toolsVersion != null) 'platform-tools ${info.toolsVersion}',
    if (adb != 'adb')
      'adb found at $adb'
    else if (info.installedAs != null)
      '${info.installedAs}',
  ];
  return _AdbRun(
    DoctorCheck(
      name,
      CheckStatus.pass,
      '${info.bridgeVersion}'
      '${extras.isEmpty ? '' : ' (${extras.join(', ')})'}',
    ),
    info,
  );
}

/// The passing adb check [check] of perch's [adb] (whose `adb version` said
/// [info]), compared with the adb of the PATH (`which adb`, `where adb` on
/// Windows; its first line). Two adb versions can restart each other's
/// server and drop wireless connections.
///
/// - The same binary, once [resolveLinks] has followed any symbolic links
///   (`\` and `/` alike, a drive letter's case ignored, the whole path's
///   case on Windows): [check] as it is.
/// - Another binary is asked for its `version` (under the doctor's timeout):
///   the platform-tools versions are compared when both report one, else
///   the bridge versions. The same version: PASS with a note naming both.
///   Another version: WARN naming both paths and versions.
/// - Its version can't be read: WARN, since sameness can't be shown.
/// - No adb on the PATH, a lookup that fails or hangs, or a bare `adb` for
///   perch (nothing to compare; no lookup): [check] as it is.
Future<DoctorCheck> _compareWithPathAdb(
  _TryRun run,
  DoctorCheck check,
  AdbVersionInfo info,
  String adb,
  String os,
  String Function(String path) resolveLinks,
) async {
  if (adb == 'adb') return check;
  final windows = os == 'windows';
  final result = await run(windows ? 'where' : 'which', <String>['adb']);
  if (result == null || _isTimeout(result) || result.exitCode != 0) {
    return check;
  }
  final onPath = _firstLine(result.stdout);
  if (onPath.isEmpty) return check;

  String real(String path) {
    try {
      return resolveLinks(path);
    } on Object {
      return path;
    }
  }

  final a = real(onPath);
  final b = real(adb);
  final same =
      windows ? samePath(a.toLowerCase(), b.toLowerCase()) : samePath(a, b);
  if (same) return check;

  const consequence = "two adb versions can restart each other's server and "
      'drop wireless connections';
  final hint = 'Use one adb everywhere: put ${_directoryOf(adb)} first on '
      'your PATH, or remove the other adb ($onPath).';
  final differs =
      'adb on PATH ($onPath) differs from the one perch uses ($adb)';

  final answer = await run(onPath, <String>['version']);
  final other = answer == null || _isTimeout(answer) || answer.exitCode != 0
      ? null
      : parseAdbVersion('${answer.stdout}');
  if (other == null) {
    // Its version can't be read: sameness can't be shown.
    return DoctorCheck(
      check.name,
      CheckStatus.warn,
      '${check.detail}; $differs; $consequence',
      hint,
    );
  }

  final ours = info.toolsVersion;
  final theirs = other.toolsVersion;
  final bothTools = ours != null && theirs != null;
  final perchVersion = bothTools ? ours : info.bridgeVersion;
  final pathVersion = bothTools ? theirs : other.bridgeVersion;
  if (pathVersion == perchVersion) {
    return DoctorCheck(
      check.name,
      CheckStatus.pass,
      '${check.detail}; adb on PATH ($onPath) is a different binary with the '
      'same version ($perchVersion) as the one perch uses ($adb)',
    );
  }
  return DoctorCheck(
    check.name,
    CheckStatus.warn,
    '${check.detail}; $differs: version $pathVersion on the PATH, '
    '$perchVersion for perch; $consequence',
    hint,
  );
}

/// [path] with its symbolic links followed (a chain too), or [path] itself
/// when that fails (no such file, no permission, ...).
String _realPath(String path) {
  try {
    return File(path).resolveSymbolicLinksSync();
  } on Object {
    return path;
  }
}

/// The directory part of [path] (`\` or `/`), or [path] when it has none.
String _directoryOf(String path) {
  final at = path.lastIndexOf(RegExp(r'[/\\]'));
  return at <= 0 ? path : path.substring(0, at);
}

Future<DoctorCheck> _devices(_TryRun run) async {
  final result = await run('adb', <String>['devices', '-l']);
  if (_isTimeout(result)) {
    return const DoctorCheck(
      'Devices',
      CheckStatus.warn,
      '`adb devices -l` did not finish',
      _adbTimeoutHint,
    );
  }
  if (result == null || result.exitCode != 0) {
    return const DoctorCheck(
      'Devices',
      CheckStatus.warn,
      'could not list devices with `adb devices -l`',
      'Check that adb works: run `adb devices`.',
    );
  }
  return checkAdbDevices(parseAdbDevices('${result.stdout}'));
}

Future<DoctorCheck> _jdk(
  ProcessRunner runner,
  Map<String, String> environment,
  String os,
  String projectDir,
  FileReader readFile, {
  List<String> Function(String directory)? listDir,
  bool Function(String path)? fileExists,
}) async {
  const name = 'JDK 17';
  const hint = 'Install a JDK 17 and set PERCH_JAVA_HOME to its home (or '
      'pass --java-home to perch).';

  // Same rule as the builds: the project's Gradle wrapper decides, else the
  // SDK's app template.
  final wrapper =
      readFile('$projectDir/android/gradle/wrapper/gradle-wrapper.properties');
  bool? needs;
  String what;
  if (wrapper != null) {
    needs = gradleWrapperNeedsJdk17(wrapper);
    final version = parseGradleVersion(wrapper);
    what = "the project's Gradle${version == null ? '' : ' $version'}";
  } else {
    String? root;
    try {
      root = await locateFlutterRoot(
        env: environment,
        runner: runner,
        operatingSystem: os,
      );
    } on ProcessException {
      root = null;
    } on TimeoutException {
      root = null;
    }
    needs = root == null
        ? null
        : templateNeedsJdk17(
            readFile(
              '$root/packages/flutter_tools/lib/src/android/gradle_utils.dart',
            ),
          );
    what = "the Flutter SDK's Android template";
  }
  if (needs == false) {
    return DoctorCheck(name, CheckStatus.pass, 'not needed ($what)');
  }

  final fromEnv = envValue(environment, 'PERCH_JAVA_HOME', operatingSystem: os);
  if (fromEnv != null) {
    return DoctorCheck(name, CheckStatus.pass, 'PERCH_JAVA_HOME=$fromEnv');
  }
  String? found;
  try {
    found = await findJdk17(
      env: environment,
      runner: runner,
      operatingSystem: os,
      read: readFile,
      listDir: listDir,
      fileExists: fileExists,
    );
  } on ProcessException {
    found = null;
  } on TimeoutException {
    return const DoctorCheck(
      name,
      CheckStatus.warn,
      'JDK lookup timed out',
      'The search for a JDK did not finish in time; set PERCH_JAVA_HOME to '
          'a JDK 17 home so perch does not have to look.',
    );
  }
  if (found != null) {
    return DoctorCheck(name, CheckStatus.pass, 'found at $found');
  }
  return DoctorCheck(
    name,
    CheckStatus.warn,
    needs == true
        ? '$what needs JDK 17, and none was found'
        : 'could not tell whether $what needs JDK 17, and none was found',
    hint,
  );
}

class _CustomDevices {
  const _CustomDevices(
    this.check, {
    required this.enabled,
    this.hasPerch,
    this.timedOut = false,
  });

  final DoctorCheck check;
  final bool enabled;
  final bool? hasPerch;
  final bool timedOut;
}

const String _setupHint =
    'Run `perch setup` (it enables custom devices and registers the Perch '
    'device).';

Future<_CustomDevices> _customDevices(_TryRun run) async {
  const name = 'Custom devices';
  final result = await run('flutter', <String>['custom-devices', 'list']);
  if (_isTimeout(result)) {
    return _CustomDevices(
      const DoctorCheck(
        name,
        CheckStatus.warn,
        '`flutter custom-devices list` timed out',
        _flutterTimeoutHint,
      ),
      enabled: false,
      timedOut: true,
    );
  }
  if (result == null || result.exitCode != 0) {
    final why = result == null ? '' : _firstLine(result.stderr);
    return _CustomDevices(
      DoctorCheck(
        name,
        CheckStatus.warn,
        why.isEmpty ? 'not available' : 'not available: $why',
        _setupHint,
      ),
      enabled: false,
    );
  }
  final hasPerch = const LineSplitter()
      .convert('${result.stdout}')
      .any((l) => RegExp(r'^\s*id: perch,').hasMatch(l));
  return _CustomDevices(
    const DoctorCheck(name, CheckStatus.pass, 'enabled'),
    enabled: true,
    hasPerch: hasPerch,
  );
}

Future<DoctorCheck> _perchDevice(
  _TryRun run,
  _CustomDevices customDevices,
  Map<String, String> environment,
  String os,
  FileReader readFile,
  bool Function(String path) fileExists,
) async {
  const name = 'Perch device';
  if (customDevices.timedOut) {
    return const DoctorCheck(
      name,
      CheckStatus.warn,
      'unknown (`flutter custom-devices list` timed out)',
      _flutterTimeoutHint,
    );
  }
  if (!customDevices.enabled) {
    return const DoctorCheck(
      name,
      CheckStatus.warn,
      'unknown (custom devices are not available)',
      _setupHint,
    );
  }
  if (customDevices.hasPerch != true) {
    return const DoctorCheck(
      name,
      CheckStatus.warn,
      'not registered',
      _setupHint,
    );
  }

  final path = customDevicesConfigPath(
    environment: environment,
    operatingSystem: os,
    fileExists: fileExists,
  );
  final command = _perchCommandIn(readFile(path));
  if (command == null) {
    return DoctorCheck(
      name,
      CheckStatus.warn,
      'registered, but its command could not be read from $path',
      'Run `perch setup` again to rewrite the entry.',
    );
  }

  const fix = 'Run `perch setup` again with this perch to point the device '
      'at it.';
  if (isAbsolutePath(command) || command.contains('/')) {
    return fileExists(command)
        ? DoctorCheck(name, CheckStatus.pass, 'runs $command')
        : DoctorCheck(
            name,
            CheckStatus.fail,
            'runs $command, which does not exist',
            fix,
          );
  }
  final finder = os == 'windows' ? 'where' : 'which';
  final found = await run(finder, <String>[command]);
  if (_isTimeout(found)) {
    return DoctorCheck(
      name,
      CheckStatus.warn,
      'runs `$command`; `$finder $command` did not finish',
      'Check that `$command` is on the PATH the Flutter tool uses.',
    );
  }
  final where =
      found == null || found.exitCode != 0 ? '' : _firstLine(found.stdout);
  if (where.isEmpty) {
    return DoctorCheck(
      name,
      CheckStatus.fail,
      'runs `$command`, which is not on the PATH',
      fix,
    );
  }
  return DoctorCheck(name, CheckStatus.pass, 'runs $command ($where)');
}

/// `runDebug[0]` of the `perch` entry in a custom devices config [text], or
/// null when it can't be read.
String? _perchCommandIn(String? text) {
  if (text == null) return null;
  final Object? decoded;
  try {
    decoded = jsonDecode(text);
  } on FormatException {
    return null;
  }
  if (decoded is! Map) return null;
  final devices = decoded['custom-devices'];
  if (devices is! List) return null;
  for (final device in devices) {
    if (device is! Map || device['id'] != 'perch') continue;
    final runDebug = device['runDebug'];
    if (runDebug is List && runDebug.isNotEmpty && runDebug.first is String) {
      final command = runDebug.first as String;
      return command.isEmpty ? null : command;
    }
    return null;
  }
  return null;
}

/// [adbWorks]: the adb check passed (running [adb]), so perch has what it
/// needs from the SDK even without ANDROID_HOME.
DoctorCheck _androidSdk(
  Map<String, String> environment,
  bool Function(String path) fileExists, {
  required String os,
  required bool adbWorks,
  required String adb,
}) {
  const name = 'Android SDK';
  String? env(String key) => envValue(environment, key, operatingSystem: os);

  final home = env('ANDROID_HOME');
  final legacy = env('ANDROID_SDK_ROOT');
  final dir = home ?? legacy;
  if (dir == null && adbWorks) {
    return DoctorCheck(
      name,
      CheckStatus.pass,
      adb == 'adb'
          ? 'ANDROID_HOME not set; adb found on PATH'
          : 'ANDROID_HOME not set; adb found at $adb',
    );
  }
  if (dir == null) {
    // In the host's own shell syntax, at the SDK's default place there.
    final String set;
    if (os == 'windows') {
      set = r'setx ANDROID_HOME "%LOCALAPPDATA%\Android\Sdk"';
    } else if (os == 'macos') {
      set = r'export ANDROID_HOME=$HOME/Library/Android/sdk';
    } else {
      set = r'export ANDROID_HOME=$HOME/Android/Sdk';
    }
    return DoctorCheck(
      name,
      CheckStatus.warn,
      'ANDROID_HOME is not set',
      'Set ANDROID_HOME to your Android SDK (e.g. `$set`); adb on the PATH '
          'works without it.',
    );
  }
  final variable = home != null ? 'ANDROID_HOME' : 'ANDROID_SDK_ROOT';
  if (!fileExists(dir)) {
    return DoctorCheck(
      name,
      CheckStatus.warn,
      '$variable=$dir does not exist',
      'Point ANDROID_HOME at your Android SDK directory.',
    );
  }
  return DoctorCheck(name, CheckStatus.pass, '$variable=$dir');
}
