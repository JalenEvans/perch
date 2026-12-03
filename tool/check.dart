// Runs pub get, format, analyze and tests for every Perch package against one
// Flutter SDK. Does NOT build native code.
//
// Usage, from the repo root:
//   dart run tool/check.dart <flutter-version> [--sdk <dir>]
// (run `dart pub get` in tool/ once first.)
//
// SDK selection, in order: --sdk <dir>; FLUTTER_ROOT if its `version` file
// says <flutter-version>; else FVM's cache
// (${FVM_CACHE_PATH:-$HOME/fvm}/versions/<version>, or %LOCALAPPDATA%\fvm on
// Windows).
//
// Format policy: the format check runs ONLY when the SDK's Dart is >= 3.7. The
// reason is formatter drift between SDK versions (we format with the current
// toolchain); the packages' language version (sdk >=3.0.0) keeps the short
// style even on Flutter 3.50.
import 'dart:io';

import 'package:perch_tool/perch_tool.dart';

const List<String> _candidates = <String>[
  'packages/perch_protocol',
  'packages/perch_cli',
  'apps/perch_shell',
  'tool',
];

final RegExp _flutterSdkDependency = RegExp(
  r'^[ \t]+sdk:[ \t]*flutter(?:[ \t]|\r?$)',
  multiLine: true,
);

Future<void> main(List<String> args) async {
  String? version;
  String? sdkArg;
  for (var i = 0; i < args.length; i++) {
    final arg = args[i];
    if (arg == '--sdk') {
      if (i + 1 >= args.length) _usage('--sdk needs a directory');
      sdkArg = args[++i];
    } else if (arg.startsWith('-')) {
      _usage('unknown option $arg');
    } else if (version == null) {
      version = arg;
    } else {
      _usage('unexpected argument $arg');
    }
  }
  if (version == null) _usage('missing <flutter-version>');

  final env = Platform.environment;
  final os = Platform.operatingSystem;

  final SdkPaths sdk;
  try {
    sdk = _pickSdk(version, sdkArg, env, os);
  } on ArgumentError catch (e) {
    stderr.writeln('error: ${e.message}');
    exit(1);
  }
  if (!File(sdk.flutter).existsSync()) {
    stderr.writeln(
      'error: Flutter $version not found at ${sdk.sdkDir} '
      '(no ${sdk.flutter}). Run: fvm install $version',
    );
    exit(1);
  }

  final dartOutput = await Process.run(sdk.dart, ['--version']);
  final dartVersion = parseDartVersion(
    '${dartOutput.stdout}\n${dartOutput.stderr}',
  );
  if (dartOutput.exitCode != 0 || dartVersion == null) {
    stderr.writeln(
      "error: could not read the Dart version from '${sdk.dart} --version':\n"
      '${dartOutput.stdout}${dartOutput.stderr}',
    );
    exit(1);
  }
  final checkFormat = shouldCheckFormat(dartVersion);

  final root = Directory.current.path;
  final isFlutter = <String, bool>{};
  final hasTests = <String, bool>{};
  for (final package in _candidates) {
    final dir = Directory('$root/$package');
    final pubspec = File('${dir.path}/pubspec.yaml');
    if (!pubspec.existsSync()) continue;
    isFlutter[package] = _flutterSdkDependency.hasMatch(
      pubspec.readAsStringSync(),
    );
    hasTests[package] = _hasTests(Directory('${dir.path}/test'));
  }
  if (isFlutter.isEmpty) {
    stderr.writeln('error: no packages found. Run this from the repo root.');
    exit(1);
  }

  stdout.writeln('Flutter $version (Dart $dartVersion)');
  if (!checkFormat) {
    stdout.writeln('(format check skipped: Dart $dartVersion < 3.7)');
  }

  final steps = planChecks(
    root: root,
    sdk: sdk,
    checkFormat: checkFormat,
    isFlutterPackage: isFlutter,
    hasTests: hasTests,
  );
  final code = await runChecks(
    steps: steps,
    runner: _run,
    log: (message) => stdout.writeln('\n$message'),
  );
  if (code == 0) {
    stdout.writeln('\nAll checks passed on Flutter $version.');
  }
  exit(code);
}

Never _usage(String problem) {
  stderr.writeln('error: $problem');
  stderr.writeln('usage: dart run tool/check.dart <flutter-version> '
      '[--sdk <dir>]');
  exit(64);
}

SdkPaths _pickSdk(
  String version,
  String? sdkArg,
  Map<String, String> env,
  String os,
) {
  if (sdkArg != null) {
    return resolveSdk(version: version, sdkDir: sdkArg, env: env, os: os);
  }
  final flutterRoot = env['FLUTTER_ROOT'];
  if (flutterRoot != null && flutterRoot.isNotEmpty) {
    final versionFile = File('$flutterRoot/version');
    if (versionFile.existsSync() &&
        versionFile.readAsStringSync().trim() == version) {
      return resolveSdk(
        version: version,
        sdkDir: flutterRoot,
        env: env,
        os: os,
      );
    }
  }
  return resolveSdk(version: version, env: env, os: os);
}

bool _hasTests(Directory test) {
  if (!test.existsSync()) return false;
  return test
      .listSync(recursive: true, followLinks: false)
      .any((e) => e is File && e.path.endsWith('_test.dart'));
}

Future<int> _run(CheckStep step) async {
  try {
    final process = await Process.start(
      step.executable,
      step.arguments,
      workingDirectory: step.workingDirectory,
      mode: ProcessStartMode.inheritStdio,
      // flutter.bat must go through the shell on Windows.
      runInShell: Platform.isWindows && step.executable.endsWith('.bat'),
    );
    return await process.exitCode;
  } on ProcessException catch (e) {
    stderr.writeln('error: could not run ${step.executable}: ${e.message}');
    return 1;
  }
}
