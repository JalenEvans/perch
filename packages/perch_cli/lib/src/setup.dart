import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'android.dart';
import 'common.dart';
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

/// How many `perch` entries setup deletes before giving up (the config can
/// hold duplicates, and each delete removes one).
const int _maxDeletes = 10;

/// Deletes every earlier `perch` custom device: deletes until Flutter says
/// "Couldn't find device with id" (at most [_maxDeletes] times). Returns how
/// many were deleted, or null after a message on any other failure.
Future<int?> _deleteOldEntries(ProcessRunner runner, StringSink err) async {
  const args = <String>['custom-devices', 'delete', '-d', 'perch'];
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
    'Still found a "perch" custom device after deleting $_maxDeletes; '
    'remove the "perch" entries from the Flutter custom devices config by '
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

Registers Perch as a Flutter custom device.

Options:
${parser.usage}''';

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
  final flavor = flavorOption(results, setupUsage(parser));
  final shell = shellOption(results);
  final json = perchCustomDeviceJson(
    perchCommand: perchCommand,
    serial: results['serial'] as String?,
    shell: shell == ShellPreference.auto ? null : shell.name,
    flavor: flavor,
  );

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
  // Replace any earlier entries: `add` refuses an id that already exists.
  final deleted = await _deleteOldEntries(runner, err);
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
        'The previous perch device was removed; fix the error above and run '
        '`perch setup` again.',
      );
    }
    return exitProblem;
  }
  out.writeln(
    'Added the "perch" custom device. Run `flutter devices` to see it.',
  );
  return exitOk;
}
