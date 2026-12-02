import 'dart:convert';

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
          'not split on spaces).',
      defaultsTo: 'perch',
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
}) async {
  if (results.rest.isNotEmpty) {
    throw UsageException(
      'setup takes no arguments, got "${results.rest.join(' ')}".',
      setupUsage(parser),
    );
  }
  // One element, never split: it is usually a path, which may hold spaces.
  final perchCommand = <String>[(results['perch-command'] as String).trim()];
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
  if (await runChecked(
        runner,
        err,
        'flutter',
        <String>['custom-devices', 'add', '--json', jsonEncode(json)],
      ) ==
      null) {
    return exitProblem;
  }
  out.writeln(
    'Added the "perch" custom device. Run `flutter devices` to see it.',
  );
  return exitOk;
}
