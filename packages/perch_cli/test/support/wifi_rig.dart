import 'dart:async';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'project_rig.dart' show testWifiLoader;
import 'serve_rig.dart';
import 'shell_rig.dart'
    show
        TestSdk,
        buildKey8,
        makeSdkRoot,
        noDirectories,
        noFiles,
        sdk3500,
        shellTemplate;

/// Harness for `perch wifi ...`: a real [PerchServer] on loopback (through
/// [ServeRig]) that writes `<home>/.perch/serve.json`, a fake Flutter SDK
/// (3.50.0, engine `371f77202a73`), a project directory and a built bundle.
///
/// The CLI is run through `run()` with these (pinned) seams, besides the
/// existing `environment`, `projectDir`, `clock`, `terminate`, `listDir` and
/// `fileExists`:
/// - `Duration? wifiRunTimeout` (default 120 s): how long `wifi run` waits for
///   the phone;
/// - `Duration? wifiFreshness` (default 30 s): how recent a device's status
///   must be for `wifi ping`;
/// - `Duration? serveStatusInterval` (default 1 s): how often `perch serve`
///   looks at the devices to print status lines;
/// - `String Function(String data, {bool ansi})? renderQr`, `bool? stdoutIsTerminal`, `Future<List<LanInterface>>
///   Function()? networkInterfaces`, `Random? random`, for `perch serve`.
/// The server's `lastSeen` and the CLI's freshness both use the injected
/// `clock` ([FakeClock] of the rig).
class WifiRig {
  WifiRig._(this.serve, this.tmp, this.sdk);

  static Future<WifiRig> start({
    Duration longPollTimeout = const Duration(milliseconds: 400),
    TestSdk sdk = sdk3500,
  }) async {
    final tmp = Directory.systemTemp.createTempSync('perch_wifi_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final home = '${tmp.path}/home';
    Directory(home).createSync(recursive: true);
    final serve = await ServeRig.start(
      longPollTimeout: longPollTimeout,
      stateFile: '$home/.perch/serve.json',
      serverName: 'dev-laptop',
    );
    final rig = WifiRig._(serve, tmp, sdk);
    rig._writeProject();
    return rig;
  }

  final ServeRig serve;
  final Directory tmp;

  /// The fake Flutter SDK of the project (3.50.0 unless a test says so).
  final TestSdk sdk;
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  String get home => '${tmp.path}/home';
  String get statePath => '$home/.perch/serve.json';
  String get projectDir => '${tmp.path}/work/hello_proj';
  String get bundle => '${tmp.path}/work/bundle';
  late final String sdkRoot = makeSdkRoot(tmp, sdk);

  /// The engine revision of the project's SDK.
  String get engine => sdk.rev12;

  /// The id `perch` gives the project (the same one the adb flow uses).
  String get projectIdOfProject => projectId(projectDir);

  void _writeProject() {
    Directory(projectDir).createSync(recursive: true);
    File('$projectDir/pubspec.yaml')
        .writeAsStringSync('name: hello_app\nversion: 1.0.0\n');
    writeBundle();
  }

  /// A built bundle, like `flutter build bundle` leaves it: the kernel, the two
  /// snapshots (never published), and assets.
  void writeBundle({
    String kernel = 'abc',
    Map<String, String> assets = const <String, String>{
      'AssetManifest.bin': 'hello',
      'fonts/a.ttf': 'foo',
      'images/logo.png': 'bar',
    },
  }) {
    final dir = Directory(bundle);
    if (dir.existsSync()) dir.deleteSync(recursive: true);
    dir.createSync(recursive: true);
    File('$bundle/kernel_blob.bin').writeAsStringSync(kernel);
    File('$bundle/vm_snapshot_data').writeAsStringSync('snap1');
    File('$bundle/isolate_snapshot_data').writeAsStringSync('snap2');
    assets.forEach((path, text) {
      File('$bundle/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    });
  }

  Map<String, String> environment({bool withSdk = true}) => <String, String>{
        'HOME': home,
        if (withSdk) 'FLUTTER_ROOT': sdkRoot,
      };

  String get outText => out.toString();
  String get errText => err.toString();
  List<String> get outLines => outText
      .split('\n')
      .map((l) => l.trim())
      .where((l) => l.isNotEmpty)
      .toList();

  /// The version name of the shell perch builds for the project (the engine of
  /// the fake SDK, the key of `shellTemplate`): what a phone with the right
  /// shell reports.
  String get matchingShell => '${sdk.version}-perch-${sdk.rev12}-t$buildKey8';

  /// Pairs a phone; by default one with the matching shell.
  Future<String> pair({String model = 'SM-S936U', String? shellVersionName}) =>
      serve.pair(
          model: model, shellVersionName: shellVersionName ?? matchingShell);

  Future<int> go(
    List<String> args, {
    Future<void>? terminate,
    Duration? wifiRunTimeout,
    Duration? wifiFreshness,
    Map<String, String>? env,
    String? projectDirOverride,
  }) =>
      run(
        args,
        runner: (executable, arguments) async =>
            ProcessResult(0, 1, '', 'not available in this test'),
        out: out,
        err: err,
        operatingSystem: 'macos',
        listDir: noDirectories,
        fileExists: noFiles,
        environment: env ?? environment(),
        projectDir: projectDirOverride ?? projectDir,
        clock: serve.clock.call,
        shellTemplate: shellTemplate,
        loaderTemplate: testWifiLoader,
        terminate: terminate,
        wifiRunTimeout: wifiRunTimeout,
        wifiFreshness: wifiFreshness,
      ).timeout(const Duration(seconds: 20));
}

/// Waits (polling) until [condition] holds, failing after [timeout].
Future<void> waitFor(
  bool Function() condition, {
  Duration timeout = const Duration(seconds: 10),
  String reason = 'the condition',
}) async {
  final end = DateTime.now().add(timeout);
  while (!condition()) {
    if (DateTime.now().isAfter(end)) fail('timed out waiting for $reason');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// A status as the phone reports it.
DeviceStatus phoneStatus({
  int rev = 1,
  DeviceState state = DeviceState.running,
  String? vm = 'http://192.168.1.50:41234/AbC123dEf4g=/',
  String? message,
}) =>
    DeviceStatus(
      projectId: '3f9a1c2b',
      rev: rev,
      state: state,
      vmServiceUri: vm,
      message: message,
    );
