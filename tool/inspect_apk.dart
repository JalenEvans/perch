// Inspects a built APK for the Perch loader.
//
// Usage:
//   dart run tool/inspect_apk.dart --debug <apk>
//       The project shell: every loader class is defined in the dex, and the
//       manifest declares the loader's provider.
//   dart run tool/inspect_apk.dart --release <apk>
//       A plain release build of the app: nothing of Perch (no dev.perch class
//       or reference in any dex, nothing "perch" in the manifest or the
//       resource table, so no activity, provider, permission or resource).
//
// Needs aapt2 and dexdump (Android build-tools, from ANDROID_HOME or
// ANDROID_SDK_ROOT) and `unzip`. Exit codes: 0 ok, 1 failed, 64 usage.
import 'dart:convert';
import 'dart:io';

/// The classes the debug project shell must define. Extend as the loader grows.
const List<String> _loaderClasses = <String>[
  'dev/perch/loader/PerchProvider',
  'dev/perch/loader/PerchFlutterActivity',
  'dev/perch/loader/PerchFlutterFragmentActivity',
];

/// What the debug manifest must mention.
const List<String> _manifestEntries = <String>[
  'dev.perch.loader.PerchProvider'
];

Future<void> main(List<String> args) async {
  if (args.length != 2 || (args[0] != '--debug' && args[0] != '--release')) {
    stderr.writeln(
        'usage: dart run tool/inspect_apk.dart --debug|--release <apk>');
    exit(64);
  }
  final apk = args[1];
  if (!File(apk).existsSync()) _fail('$apk does not exist.');
  final tools = _buildTools();

  final manifest = await _output('$tools/aapt2',
      ['dump', 'xmltree', '--file', 'AndroidManifest.xml', apk]);
  final problems = <String>[];

  if (args[0] == '--debug') {
    final dump = await _output('$tools/dexdump', [apk]);
    for (final name in _loaderClasses) {
      if (!dump.contains("Class descriptor  : 'L$name;'")) {
        problems.add('class $name is not defined in the dex');
      }
    }
    for (final entry in _manifestEntries) {
      if (!manifest.contains(entry)) problems.add('manifest lacks $entry');
    }
  } else {
    final dex = await Process.run('unzip', ['-p', apk, 'classes*.dex'],
        stdoutEncoding: latin1);
    if (dex.exitCode != 0) _fail('unzip failed: ${dex.stderr}');
    final bytes = dex.stdout as String;
    for (final needle in const ['dev/perch', 'dev.perch']) {
      if (bytes.contains(needle)) problems.add('the dex mentions $needle');
    }
    _mentions('manifest', manifest, problems);
    _mentions('resource table',
        await _output('$tools/aapt2', ['dump', 'resources', apk]), problems);
    _mentions('file list', await _output('unzip', ['-Z1', apk]), problems);
  }

  if (problems.isNotEmpty) {
    for (final problem in problems) {
      stderr.writeln('error: $apk: $problem');
    }
    exit(1);
  }
  stdout.writeln('OK (${args[0].substring(2)}): $apk');
}

void _mentions(String what, String text, List<String> problems) {
  final hits = LineSplitter.split(text)
      .where((l) => l.toLowerCase().contains('perch'))
      .take(5)
      .toList();
  if (hits.isNotEmpty) {
    problems.add('the $what mentions perch: ${hits.join(' | ').trim()}');
  }
}

Future<String> _output(String executable, List<String> arguments) async {
  final result = await Process.run(executable, arguments,
      stdoutEncoding: latin1, stderrEncoding: latin1);
  if (result.exitCode != 0) {
    _fail('$executable exited ${result.exitCode}: ${result.stderr}');
  }
  return result.stdout as String;
}

/// The newest build-tools directory of the Android SDK.
String _buildTools() {
  final env = Platform.environment;
  final home = env['ANDROID_HOME'] ?? env['ANDROID_SDK_ROOT'];
  if (home == null) _fail('Set ANDROID_HOME to the Android SDK.');
  final dir = Directory('$home/build-tools');
  if (!dir.existsSync()) _fail('${dir.path} does not exist.');
  List<int> version(String path) => path
      .split(RegExp(r'[/\\]'))
      .last
      .split(RegExp(r'[.\-]'))
      .map((p) => int.tryParse(p) ?? 0)
      .toList();
  final all = dir.listSync().whereType<Directory>().map((d) => d.path).toList()
    ..sort((a, b) {
      final x = version(a), y = version(b);
      for (var i = 0; i < x.length && i < y.length; i++) {
        if (x[i] != y[i]) return x[i] - y[i];
      }
      return x.length - y.length;
    });
  if (all.isEmpty) _fail('No build-tools under ${dir.path}.');
  return all.last;
}

Never _fail(String message) {
  stderr.writeln('error: $message');
  exit(1);
}
