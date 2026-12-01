import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

Future<void> main(List<String> arguments) async {
  exitCode = await run(arguments);
}
