// Verifies, for each Flutter SDK, that
//  - the CLI's Gradle/manifest patches still apply to the Android project its
//    `flutter create` generates, and
//  - the generated `values/styles.xml` and `values-night/styles.xml` still
//    equal the copies embedded in apps/perch_shell (so a Flutter release that
//    changes its launch theme is noticed).
// No Gradle build is run. Not part of check.dart: it needs the SDKs installed
// and is slow.
//
// Usage, from the repo root:
//   dart run tool/verify_templates.dart [--sdk <dir>] [<flutter-version>...]
// Default: every SDK under ${FVM_CACHE_PATH:-$HOME/fvm}/versions
// (%LOCALAPPDATA%\fvm\versions on Windows). `--sdk <dir>` uses that SDK
// instead (for example CI's FLUTTER_ROOT); it needs exactly one version, which
// must match the SDK's version (flutter.version.json, or the `version` file).
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_tool/perch_tool.dart';

const String _shellRes = 'apps/perch_shell/android/app/src/main/res';

Future<void> main(List<String> args) async {
  final env = Platform.environment;
  final os = Platform.operatingSystem;
  final root = _repoRoot();

  final VerifyArgs parsed;
  try {
    parsed = parseVerifyArgs(args);
  } on VerifyUsageError catch (e) {
    stderr.writeln('error: ${e.message}');
    stderr.writeln(
      'usage: dart run tool/verify_templates.dart '
      '[--sdk <dir>] [<flutter-version>...]',
    );
    exit(e.exitCode);
  }
  final sdkArg = parsed.sdkDir;
  final requested = parsed.versions;
  if (sdkArg != null) {
    final problem = checkSdkDir(sdkArg, requested.single, os: os);
    if (problem != null) {
      stderr.writeln('error: --sdk $problem');
      exit(1);
    }
  }

  final versions = <String>[];
  if (requested.isNotEmpty) {
    versions.addAll(requested);
  } else {
    final probe = resolveSdk(version: 'x', env: env, os: os).sdkDir;
    final versionsDir = Directory(File(probe).parent.path);
    if (!versionsDir.existsSync()) {
      stderr.writeln('error: no SDKs found: ${versionsDir.path} is missing.');
      exit(1);
    }
    for (final entry in versionsDir.listSync(followLinks: false)) {
      if (entry is! Directory) continue;
      final name = entry.uri.pathSegments.where((s) => s.isNotEmpty).last;
      final sdk = resolveSdk(version: name, env: env, os: os);
      if (File(sdk.flutter).existsSync()) versions.add(name);
    }
    versions.sort();
  }
  if (versions.isEmpty) {
    stderr.writeln('error: no Flutter SDKs to verify.');
    exit(1);
  }

  var failures = 0;
  for (final version in versions) {
    final error = await _verify(version, root, env, os, sdkDir: sdkArg);
    if (error == null) {
      stdout.writeln('PASS  $version');
    } else {
      failures++;
      stdout.writeln('FAIL  $version: $error');
    }
  }

  stdout.writeln(
    failures == 0
        ? 'All ${versions.length} SDK(s) passed.'
        : '$failures of ${versions.length} SDK(s) failed.',
  );
  exit(failures == 0 ? 0 : 1);
}

/// The repo root, from this script's location, else the current directory.
String _repoRoot() {
  if (Platform.script.scheme == 'file') {
    final dir = File.fromUri(Platform.script).parent.parent;
    if (Directory('${dir.path}/apps/perch_shell').existsSync()) return dir.path;
  }
  return Directory.current.path;
}

/// Returns null on success, else a description of the failure.
Future<String?> _verify(
  String version,
  String root,
  Map<String, String> env,
  String os, {
  String? sdkDir,
}) async {
  final SdkPaths sdk;
  try {
    sdk = resolveSdk(version: version, sdkDir: sdkDir, env: env, os: os);
  } on ArgumentError catch (e) {
    return '${e.message}';
  }
  if (!File(sdk.flutter).existsSync()) {
    return 'no ${sdk.flutter}. Run: fvm install $version';
  }

  final tmp = Directory.systemTemp.createTempSync('perch_verify_');
  final project = '${tmp.path}/perch_shell';
  try {
    // --no-pub: the checks only need the generated files, not resolution.
    final result = await Process.run(
      sdk.flutter,
      [
        'create',
        '--no-pub',
        '--platforms=android',
        '--org',
        'dev.perch',
        '--project-name',
        'perch_shell',
        project,
      ],
      runInShell: Platform.isWindows,
    );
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

    // The T-717 guard: styles the SDK generates vs the shell's copies.
    for (final dir in const ['values', 'values-night']) {
      final generated =
          File('$project/android/app/src/main/res/$dir/styles.xml');
      final ours = File('$root/$_shellRes/$dir/styles.xml');
      if (!generated.existsSync()) {
        return 'no $dir/styles.xml generated';
      }
      if (!ours.existsSync()) return 'no $dir/styles.xml in $_shellRes';
      final message = stylesDriftMessage(
        sdkName: version,
        generated: generated.readAsStringSync(),
        ours: ours.readAsStringSync(),
      );
      if (message != null) {
        return message.replaceFirst('values/styles.xml', '$dir/styles.xml');
      }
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
