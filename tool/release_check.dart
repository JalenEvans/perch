// Checks that a release is consistent. Needs no SDK; run it from the repo root:
//
//   dart run tool/release_check.dart [--tag <ref_name>]
//
// It checks that
//  - perchVersion (packages/perch_cli/lib/perch_cli.dart) is the version in
//    packages/perch_cli/pubspec.yaml (without `+build`),
//  - packages/perch_cli/CHANGELOG.md and LICENSE equal the root ones,
//  - the root CHANGELOG.md has a non-empty `## <version>` section (the one
//    used as the release notes), and
//  - with --tag, the tag is `v<version>`. Pass the bare tag name, as
//    `github.ref_name` has it (not `refs/tags/...`).
//
// Exit codes: 0 consistent, 1 inconsistent (every problem is printed), 64 bad
// usage.
import 'dart:io';

import 'package:perch_tool/perch_tool.dart';

const String _package = 'packages/perch_cli';

void main(List<String> args) {
  final String? tag;
  try {
    tag = parseReleaseCheckArgs(args);
  } on VerifyUsageError catch (e) {
    stderr.writeln('error: ${e.message}');
    stderr
        .writeln('usage: dart run tool/release_check.dart [--tag <ref_name>]');
    exit(e.exitCode);
  }

  final pubspecVersion = pubspecVersionOf(_read('$_package/pubspec.yaml'));
  final cliVersion = perchVersionOf(_read('$_package/lib/perch_cli.dart'));
  if (pubspecVersion == null || cliVersion == null) {
    stderr.writeln(
      'error: could not read the versions '
      '(pubspec: $pubspecVersion, perchVersion: $cliVersion).',
    );
    exit(1);
  }

  final problems = releaseProblems(
    pubspecVersion: pubspecVersion,
    cliVersion: cliVersion,
    rootChangelog: _read('CHANGELOG.md'),
    packageChangelog: _read('$_package/CHANGELOG.md'),
    rootLicense: _read('LICENSE'),
    packageLicense: _read('$_package/LICENSE'),
    tag: tag,
  );
  if (problems.isNotEmpty) {
    for (final problem in problems) {
      stderr.writeln('error: $problem');
    }
    exit(1);
  }
  stdout.writeln(
    'Release is consistent: version $pubspecVersion'
    '${tag == null ? '' : ' (tag $tag)'}.',
  );
}

String _read(String path) {
  final file = File(path);
  if (!file.existsSync()) {
    stderr.writeln('error: $path not found. Run this from the repo root.');
    exit(1);
  }
  return file.readAsStringSync();
}
