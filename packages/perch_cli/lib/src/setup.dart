import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'android.dart';
import 'build_hooks.dart';
import 'common.dart';
import 'host_env.dart';
import 'project_settings.dart';
import 'sdk.dart' show FileReader, SdkDetectionException, readFlutterSdk;
import 'shell_choice.dart' show ShellPreference;
import 'shell_options.dart';

/// Returns the Flutter 3.50 custom-device entry that drives Perch over adb.
///
/// Every command array starts with [perchCommand] (how to invoke `perch`).
/// When [serial] is given, it is passed as `android --serial <serial>`; a
/// [shell] of `generic` or `project` (`auto`, the default, is left out) and
/// a [flavor] follow as `--shell <shell>` and `--flavor <flavor>`, before the
/// subcommand. Optional entries the Flutter tool doesn't need are explicit
/// nulls.
Map<String, Object?> perchCustomDeviceJson({
  List<String> perchCommand = const <String>['perch'],
  String? serial,
  String? shell,
  String? flavor,
}) {
  List<String> android(List<String> args) => <String>[
        ...perchCommand,
        'android',
        if (serial != null) ...<String>['--serial', serial],
        if (shell != null && shell != 'auto') ...<String>['--shell', shell],
        if (flavor != null) ...<String>['--flavor', flavor],
        ...args,
      ];

  return <String, Object?>{
    'id': 'perch',
    'label': 'Perch Dev Client (Android)',
    'sdkNameAndVersion': 'Perch',
    'enabled': true,
    'platform': 'linux-arm64',
    'ping': android(<String>['ping']),
    'pingSuccessRegex': null,
    'postBuild': null,
    'install': android(<String>['install', r'${localPath}']),
    'uninstall': android(<String>['uninstall']),
    'runDebug': android(<String>['run']),
    'forwardPort':
        android(<String>['forward', r'${hostPort}', r'${devicePort}']),
    'forwardPortSuccessRegex': RegExp.escape(kForwardReadyMarker),
    'screenshot': null,
    'readLogs': null,
  };
}

/// Returns the Flutter custom-device entry `perch-wifi`, which drives Perch
/// over Wi-Fi through a running `perch serve` (`perch wifi ...`).
///
/// Every command array starts with [perchCommand]. There is no port
/// forwarding: the shell's VM service is reachable over the LAN as it is.
/// Optional entries the Flutter tool doesn't need are explicit nulls. Nothing
/// in it is per project: `perch wifi install` chooses the shell for the
/// project it runs in, with the flavor saved for it (`setup --wifi --flavor`).
Map<String, Object?> perchWifiCustomDeviceJson({
  List<String> perchCommand = const <String>['perch'],
}) {
  List<String> wifi(List<String> args) =>
      <String>[...perchCommand, 'wifi', ...args];

  return <String, Object?>{
    'id': 'perch-wifi',
    'label': 'Perch Dev Client (Wi-Fi)',
    'sdkNameAndVersion': 'Perch',
    'enabled': true,
    'platform': 'linux-arm64',
    'ping': wifi(<String>['ping']),
    'pingSuccessRegex': null,
    'postBuild': null,
    'install': wifi(<String>['install', r'${localPath}']),
    'uninstall': wifi(<String>['uninstall']),
    'runDebug': wifi(<String>['run']),
    'forwardPort': null,
    'forwardPortSuccessRegex': null,
    'screenshot': null,
    'readLogs': null,
  };
}

const Set<String> _dartVmNames = <String>{
  'dart',
  'dart.exe',
  'dartaotruntime',
  'dartaotruntime.exe',
};

/// The command the custom device should run perch with, given the running
/// binary [resolvedExecutable]: `perch` when it is the Dart VM (`dart run`,
/// `dart pub global run`, ...; basename `dart`/`dartaotruntime`, `.exe` on
/// Windows, any case), otherwise the binary's own absolute path, so the
/// device keeps working without perch on the Flutter tool's PATH.
String defaultPerchCommand(
  String resolvedExecutable, {
  required String operatingSystem,
}) {
  final base = resolvedExecutable.split(RegExp(r'[/\\]')).last.toLowerCase();
  return _dartVmNames.contains(base) ? 'perch' : resolvedExecutable;
}

/// How many entries of one id setup deletes before giving up (the config can
/// hold duplicates, and each delete removes one).
const int _maxDeletes = 10;

/// Deletes every earlier custom device [id]: deletes until Flutter says
/// "Couldn't find device with id" (at most [_maxDeletes] times). Returns how
/// many were deleted, or null after a message on any other failure.
Future<int?> _deleteOldEntries(
  ProcessRunner runner,
  StringSink err,
  String id,
) async {
  final args = <String>['custom-devices', 'delete', '-d', id];
  for (var deleted = 0; deleted < _maxDeletes; deleted++) {
    final ProcessResult result;
    try {
      result = await runner('flutter', args);
    } on ProcessException catch (e) {
      err.writeln(
        'Could not run flutter: ${e.message}. '
        'Make sure flutter is installed and on your PATH.',
      );
      return null;
    }
    final output = '${result.stdout}\n${result.stderr}';
    if (output.contains("Couldn't find device with id")) return deleted;
    if (result.exitCode == 0) continue;
    err.writeln(
      '`flutter ${args.join(' ')}` failed with exit code ${result.exitCode}.',
    );
    final text = output.trim();
    if (text.isNotEmpty) err.writeln(text);
    return null;
  }
  err.writeln(
    'Still found a "$id" custom device after deleting $_maxDeletes; '
    'remove the "$id" entries from the Flutter custom devices config by '
    'hand, then run `perch setup` again.',
  );
  return null;
}

/// Builds the parser for `perch setup`.
ArgParser buildSetupParser() {
  final parser = ArgParser()
    ..addFlag(
      'print',
      negatable: false,
      help: 'Print the custom-device JSON instead of registering it.',
    )
    ..addFlag(
      'wifi',
      negatable: false,
      help: 'Register the Wi-Fi device `perch-wifi` (used with '
          '`perch serve`) instead of the adb device.',
    )
    ..addOption('serial', help: 'adb serial to pin the device entry to.')
    ..addOption(
      'perch-command',
      help: 'The perch executable the Flutter tool should run (one path; '
          'not split on spaces). Default: this perch binary, or `perch` '
          'when running under the Dart VM.',
    );
  addShellOptions(parser);
  return parser;
}

/// Usage text for `perch setup`.
String setupUsage(ArgParser parser) => '''
Usage: perch setup [--print] [--serial <id>] [--perch-command <cmd>]
                   [--shell generic|project|auto] [--flavor <name>]
       perch setup --wifi [--print] [--perch-command <cmd>]
                          [--shell generic|project|auto] [--flavor <name>]

Registers Perch as a Flutter custom device: `perch` (over adb), or with
--wifi `perch-wifi` (over Wi-Fi, through `perch serve`).

Options:
${parser.usage}''';

/// The build-hooks summary for the project in [projectDir], when its Flutter
/// SDK (`FLUTTER_ROOT`, else the first `flutter` on `PATH`, found without
/// running anything) breaks build hooks and the project has packages with
/// them; null otherwise (also when no SDK or package config is found).
String? _buildHooksNote(
  Map<String, String> environment,
  String os,
  String projectDir,
  FileReader readFile,
  bool Function(String path) fileExists,
) {
  final root = _flutterRootWithoutRunning(environment, os, fileExists);
  if (root == null) return null;
  final String version;
  try {
    version = readFlutterSdk(root, read: readFile).version;
  } on SdkDetectionException {
    return null;
  }
  if (!flutterBreaksBuildHooks(version)) return null;
  final config = readFile('$projectDir/.dart_tool/package_config.json');
  if (config == null) return null;
  final packages = packagesWithBuildHooks(
    packageConfigJson: config,
    projectDir: projectDir,
    fileExists: fileExists,
  );
  return packages.isEmpty ? null : buildHooksSummary(packages);
}

/// `FLUTTER_ROOT`, else the SDK of the first `flutter` executable on `PATH`
/// (following a symbolic link); null when there is none.
String? _flutterRootWithoutRunning(
  Map<String, String> environment,
  String os,
  bool Function(String path) fileExists,
) {
  final fromEnv = envValue(environment, 'FLUTTER_ROOT', operatingSystem: os);
  if (fromEnv != null) return fromEnv;
  final path = envValue(environment, 'PATH', operatingSystem: os);
  if (path == null) return null;
  final windows = os == 'windows';
  for (final dir in path.split(windows ? ';' : ':')) {
    if (dir.isEmpty) continue;
    final executable = '$dir/${windows ? 'flutter.bat' : 'flutter'}';
    if (!fileExists(executable)) continue;
    var real = executable;
    try {
      if (FileSystemEntity.isLinkSync(real)) {
        real = File(real).resolveSymbolicLinksSync();
      }
    } on FileSystemException {
      // Keep the path as found.
    }
    final bin = File(real).parent.path;
    return File(bin).parent.path;
  }
  return null;
}

/// Runs `perch setup` with already-parsed [results].
///
/// Throws [UsageException] for bad usage before running anything.
Future<int> runSetup(
  ArgResults results, {
  required ArgParser parser,
  required ProcessRunner runner,
  required StringSink out,
  required StringSink err,
  required String resolvedExecutable,
  required String os,
  required Map<String, String> environment,
  required String projectDir,
  required FileReader readFile,
  required bool Function(String path) fileExists,
}) async {
  if (results.rest.isNotEmpty) {
    throw UsageException(
      'setup takes no arguments, got "${results.rest.join(' ')}".',
      setupUsage(parser),
    );
  }
  // One element, never split: it is usually a path, which may hold spaces.
  final explicit = results['perch-command'] as String?;
  final perchCommand = <String>[
    explicit?.trim() ??
        defaultPerchCommand(resolvedExecutable, operatingSystem: os),
  ];
  if (perchCommand.single.isEmpty) {
    throw UsageException(
      '--perch-command must not be empty.',
      setupUsage(parser),
    );
  }
  final wifi = results['wifi'] as bool;
  String? wifiFlavor;
  final Map<String, Object?> json;
  if (wifi) {
    // The adb serial means nothing over Wi-Fi: refuse it, whatever value.
    if (results.wasParsed('serial')) {
      throw UsageException(
        '--serial is an option of the adb device; it cannot be used with '
        '--wifi.',
        setupUsage(parser),
      );
    }
    // One perch-wifi entry serves every project: `perch wifi install`
    // chooses the shell per project, and takes this project's flavor from
    // projects.json.
    final shell = shellOption(results);
    if (shell != ShellPreference.auto) {
      throw UsageException(
        '--shell ${shell.name} cannot be used with --wifi: over Wi-Fi the '
        'shell is chosen per project, by `perch wifi install`.',
        setupUsage(parser),
      );
    }
    wifiFlavor = flavorOption(results, setupUsage(parser));
    if (wifiFlavor != null && !File('$projectDir/pubspec.yaml').existsSync()) {
      err.writeln(
        '--flavor is saved for the project in the current directory, and '
        '$projectDir has no pubspec.yaml. Run `perch setup --wifi --flavor '
        '$wifiFlavor` in the Flutter project.',
      );
      return exitProblem;
    }
    json = perchWifiCustomDeviceJson(perchCommand: perchCommand);
  } else {
    final flavor = flavorOption(results, setupUsage(parser));
    final shell = shellOption(results);
    json = perchCustomDeviceJson(
      perchCommand: perchCommand,
      serial: results['serial'] as String?,
      shell: shell == ShellPreference.auto ? null : shell.name,
      flavor: flavor,
    );
  }
  final id = json['id']! as String;

  if (results['print'] as bool) {
    out.writeln(const JsonEncoder.withIndent('  ').convert(json));
    return exitOk;
  }

  if (await runChecked(
        runner,
        err,
        'flutter',
        <String>['config', '--enable-custom-devices'],
      ) ==
      null) {
    return exitProblem;
  }
  // `add` appends, so remove every earlier entry first.
  final deleted = await _deleteOldEntries(runner, err, id);
  if (deleted == null) return exitProblem;
  if (await runChecked(
        runner,
        err,
        'flutter',
        <String>['custom-devices', 'add', '--json', jsonEncode(json)],
      ) ==
      null) {
    if (deleted > 0) {
      err.writeln(
        'The previous $id device was removed; fix the error above and run '
        '`perch setup${wifi ? ' --wifi' : ''}` again.',
      );
    }
    return exitProblem;
  }
  out.writeln(
    'Added the "$id" custom device. Run `flutter devices` to see it'
    '${wifi ? ' (with `perch serve` running and a phone paired)' : ''}.',
  );
  if (wifiFlavor != null) {
    final file =
        projectsFilePath(environment: environment, operatingSystem: os);
    if (file == null) {
      err.writeln('Could not save the flavor: the home directory is unknown.');
      return exitProblem;
    }
    try {
      saveFlavor(file, projectDir, wifiFlavor);
    } on FileSystemException catch (e) {
      err.writeln('Could not save the flavor to $file: '
          '${e.osError?.message ?? e.message}.');
      return exitProblem;
    }
    out.writeln('Saved flavor $wifiFlavor for $projectDir: '
        '`flutter run -d perch-wifi` uses it in this project.');
  }
  // A heads-up, never a failure: Flutter 3.38..3.49 can't run build hooks
  // on a custom device.
  final note =
      _buildHooksNote(environment, os, projectDir, readFile, fileExists);
  if (note != null) err.writeln('Note: Build hooks: $note');
  return exitOk;
}
