// Inspects a built APK for the Perch loader.
//
// Usage:
//   dart run tool/inspect_apk.dart --debug <apk> [--expect-loader adb|wifi]
//       The project shell: every loader class is defined in the dex, and the
//       manifest declares the loader's provider. `wifi` requires the Wi-Fi
//       loader (an app that compiles Kotlin); `adb` requires the Java loader
//       alone, with no connect activity or Wi-Fi class. Without the option
//       the manifest decides which of the two is checked.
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

/// The Wi-Fi loader's classes (an app that compiles Kotlin): the connect
/// activity, the Kotlin entry point and the shell's Wi-Fi client it uses.
/// Required when the manifest declares the connect activity.
const List<String> _wifiLoaderClasses = <String>[
  'dev/perch/loader/PerchConnectActivity',
  'dev/perch/loader/PerchProjectWifi',
  'dev/perch/shell/wifi/BootPlanKt',
  'dev/perch/shell/wifi/ProjectSessionLoop',
  'dev/perch/shell/wifi/ConnectActionKt',
  'dev/perch/shell/wifi/SyncEngine',
];

/// What the debug manifest must mention.
const List<String> _manifestEntries = <String>[
  'dev.perch.loader.PerchProvider'
];

/// What the debug manifest of a Wi-Fi loader must mention too.
const List<String> _wifiManifestEntries = <String>[
  'android.permission.INTERNET',
  'android.permission.ACCESS_NETWORK_STATE',
  'perch',
  'connect',
];

Future<void> main(List<String> args) async {
  final expect =
      args.length == 4 && args[0] == '--debug' && args[2] == '--expect-loader'
          ? args[3]
          : null;
  if (!(args.length == 2 && (args[0] == '--debug' || args[0] == '--release')) &&
      expect != 'adb' &&
      expect != 'wifi') {
    stderr.writeln('usage: dart run tool/inspect_apk.dart --release <apk>\n'
        '       dart run tool/inspect_apk.dart --debug <apk> '
        '[--expect-loader adb|wifi]');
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
    final declared = manifest.contains('dev.perch.loader.PerchConnectActivity');
    final wifi = expect == null ? declared : expect == 'wifi';
    if (wifi && !declared) {
      problems.add('manifest lacks dev.perch.loader.PerchConnectActivity');
    }
    if (!wifi) {
      if (declared) problems.add('the manifest declares the connect activity');
      // Prefixes, so nested classes count too.
      for (final prefix in const [
        'dev/perch/loader/PerchConnectActivity',
        'dev/perch/loader/PerchProjectWifi',
        'dev/perch/shell/',
      ]) {
        if (dump.contains("Class descriptor  : 'L$prefix")) {
          problems.add('the adb-only loader must not define $prefix*');
        }
      }
    }
    if (wifi) {
      for (final name in _wifiLoaderClasses) {
        if (!dump.contains("Class descriptor  : 'L$name;'")) {
          problems.add('class $name is not defined in the dex');
        }
      }
      for (final entry in _wifiManifestEntries) {
        if (!manifest.contains(entry)) problems.add('manifest lacks $entry');
      }
    }
    stdout.writeln(wifi
        ? 'Loader: Java + Wi-Fi (Kotlin)'
        : 'Loader: Java only (no Wi-Fi)');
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
