// Small helpers for the release workflow. Run from the repo root:
//
//   dart run tool/release_assets.dart notes <version> [--changelog <file>]
//       Prints the `## <version>` section of CHANGELOG.md (the release notes).
//
//   dart run tool/release_assets.dart checksums <version>
//       Reads `sha256sum` output from stdin, requires exactly the five
//       archives of <version>, and prints the SHA256SUMS file.
//
// Exit codes: 0 ok, 1 cannot be released (the reason is printed), 64 bad usage.
import 'dart:convert';
import 'dart:io';

import 'package:perch_tool/perch_tool.dart';

Future<void> main(List<String> args) async {
  final ReleaseAssetsArgs parsed;
  try {
    parsed = parseReleaseAssetsArgs(args);
  } on VerifyUsageError catch (e) {
    stderr.writeln('error: ${e.message}');
    stderr.writeln(
      'usage: dart run tool/release_assets.dart notes <version> '
      '[--changelog <file>]\n'
      '       dart run tool/release_assets.dart checksums <version> '
      '< sha256sum-output',
    );
    exit(e.exitCode);
  }

  try {
    if (parsed.command == 'notes') {
      final file = File(parsed.changelog);
      if (!file.existsSync()) {
        throw ReleaseError(
          '${parsed.changelog} not found. Run this from the repo root.',
        );
      }
      stdout.writeln(releaseNotes(file.readAsStringSync(), parsed.version));
    } else {
      final text = await utf8.decodeStream(stdin);
      stdout.write(checksumsFromSha256sum(text, parsed.version));
    }
  } on ReleaseError catch (e) {
    stderr.writeln('error: ${e.message}');
    exit(1);
  }
}
