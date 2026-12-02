// Verifies that the CLI's text patches still apply to the Android project that
// each Flutter SDK's `flutter create` generates. No Gradle build is run.
//
// Usage: dart run tool/verify_templates.dart <flutter-sdk-dir>...
// (normally invoked through tool/verify_templates.sh at the repo root)
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    stderr.writeln('usage: dart run tool/verify_templates.dart <sdk-dir>...');
    exit(64);
  }

  var failures = 0;
  for (final sdk in args) {
    final label =
        sdk.split(Platform.pathSeparator).where((s) => s.isNotEmpty).last;
    final error = await _verify(sdk);
    if (error == null) {
      stdout.writeln('PASS  $label');
    } else {
      failures++;
      stdout.writeln('FAIL  $label: $error');
    }
  }

  stdout.writeln(
    failures == 0
        ? 'All ${args.length} SDK(s) passed.'
        : '$failures of ${args.length} SDK(s) failed.',
  );
  exit(failures == 0 ? 0 : 1);
}

/// Returns null on success, else a description of the failure.
Future<String?> _verify(String sdk) async {
  final flutter = '$sdk/bin/flutter';
  if (!File(flutter).existsSync()) return 'no bin/flutter in $sdk';

  final tmp = Directory.systemTemp.createTempSync('perch_verify_');
  final project = '${tmp.path}/perch_shell';
  try {
    // --no-pub: the patches only need the generated files, not resolution.
    final result = await Process.run(flutter, [
      'create',
      '--no-pub',
      '--platforms=android',
      '--org',
      'dev.perch',
      '--project-name',
      'perch_shell',
      project,
    ]);
    if (result.exitCode != 0) {
      return 'flutter create exited ${result.exitCode}: '
          '${_tail('${result.stdout}\n${result.stderr}')}';
    }

    final gradle = [
      File('$project/android/app/build.gradle.kts'),
      File('$project/android/app/build.gradle'),
    ].where((f) => f.existsSync()).toList();
    if (gradle.isEmpty) return 'no android/app/build.gradle(.kts) generated';

    final manifest = File('$project/android/app/src/main/AndroidManifest.xml');
    if (!manifest.existsSync()) return 'no AndroidManifest.xml generated';

    try {
      final text = gradle.first.readAsStringSync();
      patchMinSdk(patchNamespace(patchApplicationId(text)));
      patchManifestLabel(manifest.readAsStringSync());
    } on PatchException catch (e) {
      return '${e.runtimeType}(${e.patch}): ${e.message}';
    }
    return null;
  } finally {
    tmp.deleteSync(recursive: true);
  }
}

String _tail(String text) {
  final lines = text.trim().split('\n');
  return lines.skip(lines.length > 5 ? lines.length - 5 : 0).join(' | ');
}
