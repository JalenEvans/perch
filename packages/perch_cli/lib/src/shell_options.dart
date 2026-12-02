import 'package:args/args.dart';
import 'package:args/command_runner.dart' show UsageException;

import 'shell_choice.dart';

final RegExp _flavor = RegExp(r'^[A-Za-z][A-Za-z0-9_]*$');

/// Adds `--shell generic|project|auto` and `--flavor <name>` to [parser].
void addShellOptions(ArgParser parser) {
  parser
    ..addOption(
      'shell',
      allowed: <String>['auto', 'generic', 'project'],
      defaultsTo: 'auto',
      help: 'Which shell runs the project: the generic Perch shell, the '
          "project's own debug app with the Perch loader, or whichever the "
          'project needs.',
    )
    ..addOption(
      'flavor',
      help: 'Product flavor of the project shell (letters, digits and _, '
          'starting with a letter).',
    );
}

/// The `--shell` choice in [results] (parsed with [addShellOptions]).
ShellPreference shellOption(ArgResults results) =>
    parseShellPreference(results['shell'] as String)!;

/// The validated `--flavor` in [results], or null when not given.
///
/// Throws [UsageException] (with [usage]) for an invalid flavor name.
String? flavorOption(ArgResults results, String usage) {
  final flavor = results['flavor'] as String?;
  if (flavor == null) return null;
  if (!_flavor.hasMatch(flavor)) {
    throw UsageException(
      '--flavor must start with a letter and hold only letters, digits and '
      '_, got "$flavor".',
      usage,
    );
  }
  return flavor;
}
