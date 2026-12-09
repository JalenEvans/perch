import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:perch_cli/src/serve/serve.dart';
import 'package:test/test.dart';

/// Test harness for `perch serve`: a real [PerchServer] on loopback with
/// port 0 (no firewall prompt, no clash), a fake clock, a captured log and a
/// small HTTP client.
///
/// Pinned API (`lib/src/serve/serve.dart`):
/// - `PerchServeConfig({required String host, int port = 8787, int
///   controlPort = 0, String serverName = 'perch', String? stateFile,
///   Duration pairingTtl = 10 minutes, Duration pairReplayWindow = 5 minutes,
///   String? devicesFile (default: `~/.perch/serve-devices.json`; null: not kept), int maxPairingAttempts = 5, Duration
///   longPollTimeout = 25 seconds, DateTime Function()? clock, Random? random,
///   void Function(String line)? log})`;
/// - `PerchServer(PerchServeConfig)` with `Future<void> start()`, `Future<void>
///   close()` (idempotent), `String get host`, `int get port`, `int get
///   controlPort`, `InternetAddress get address`, `InternetAddress get
///   controlAddress`, `String get controlSecret`, `String get
///   currentPairingCode`, `String issuePairingCode()` (replaces the active
///   code, resets the wrong-try counter), `String get landingUrl`, `String get
///   connectLink`, `int get rev` (0: nothing published). The getters other
///   than `host` throw `StateError` before `start()`; so does a second
///   `start()`;
/// - `ServeException` (`message`).
class FakeClock {
  DateTime now = DateTime.utc(2026, 12, 5, 12);
  DateTime call() => now;
  void advance(Duration by) => now = now.add(by);
}

class Resp {
  Resp(this.status, this.headers, this.bytes);
  final int status;
  final Map<String, String> headers;
  final List<int> bytes;

  String get text => utf8.decode(bytes);
  Object? get json => jsonDecode(text);
  Map<String, Object?> get map => json! as Map<String, Object?>;
  String? get error =>
      (json is Map) ? (json! as Map)['error'] as String? : null;
}

/// Known SHA-256 vectors, so the tests need no hashing code of their own.
const Map<String, String> sha256Of = <String, String>{
  '': 'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
  'abc': 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
  'hello': '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
  'hello world':
      'b94d27b9934d3e08a52e52d7da7dabfac484efe37a5380ee9088f7ace2efcde9',
  'a': 'ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb',
  'foo': '2c26b46b68ffc68ff99b453c1d30413413422d706483bfa0f98a5e886266e7ae',
  'bar': 'fcde2b2edba56bf408601fb721fe9b5c338d10ee429ea04fae5511b68fbf8fb9',
};

/// One HTTP request, any server (the `perch serve` of a [ServeRig] or one a
/// CLI test started).
Future<Resp> sendHttp(
  String method,
  Uri uri, {
  Object? json,
  String? bodyText,
  List<int>? bodyBytes,
  Map<String, String> headers = const <String, String>{},
}) async {
  final client = HttpClient()..autoUncompress = false;
  try {
    final request = await client.openUrl(method, uri);
    headers.forEach(request.headers.set);
    if (json != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(json)));
    } else if (bodyText != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(bodyText));
    } else if (bodyBytes != null) {
      request.add(bodyBytes);
    }
    final response = await request.close();
    final bytes = <int>[];
    await for (final chunk in response) {
      bytes.addAll(chunk);
    }
    final headerMap = <String, String>{};
    response.headers
        .forEach((name, values) => headerMap[name] = values.join(','));
    return Resp(response.statusCode, headerMap, bytes);
  } finally {
    client.close(force: true);
  }
}

class ServeRig {
  ServeRig._(this.server, this.clock, this.logs, this.tmp, this.devicesFile);

  final PerchServer server;
  final FakeClock clock;
  final List<String> logs;
  final Directory tmp;

  /// The file the server keeps its paired devices in (`devicesFile`).
  final String devicesFile;

  static Future<ServeRig> start({
    Duration pairingTtl = const Duration(minutes: 10),
    int maxPairingAttempts = 5,
    Duration longPollTimeout = const Duration(milliseconds: 400),
    String? stateFile,
    Random? random,
    String host = '127.0.0.1',
    int port = 0,
    String serverName = 'dev-laptop',
    Duration? pairReplayWindow,
    String? devicesFile,
    Duration? pairingLockCooldown,
    Duration? pairingLockCooldownMax,
    // Revisions count 1, 2, ... by default (the tests read better); with
    // [timeRevs] the server uses its real, clock-based ones.
    bool timeRevs = false,
    // The fake clock's start (default: the FakeClock's own).
    DateTime? startAt,
  }) async {
    final tmp = Directory.systemTemp.createTempSync('perch_serve_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final clock = FakeClock();
    if (startAt != null) clock.now = startAt;
    final logs = <String>[];
    // `pairReplayWindow` (default 5 minutes): how long after a code was used
    // the same attempt may ask again and get the same token. Passed only when
    // a test sets it.
    final named = <Symbol, Object?>{
      #host: host,
      #port: port,
      if (!timeRevs) #revBase: 0,
      #serverName: serverName,
      #stateFile: stateFile,
      #pairingTtl: pairingTtl,
      #maxPairingAttempts: maxPairingAttempts,
      #longPollTimeout: longPollTimeout,
      #clock: clock.call,
      #random: random ?? Random(1234),
      #log: logs.add,
      if (pairReplayWindow != null) #pairReplayWindow: pairReplayWindow,
      if (pairingLockCooldown != null)
        #pairingLockCooldown: pairingLockCooldown,
      if (pairingLockCooldownMax != null)
        #pairingLockCooldownMax: pairingLockCooldownMax,
    };
    // Every server of a test keeps its devices in a file of the test's own
    // (never the real ~/.perch/serve-devices.json). A server that predates the
    // option is built without it.
    final devices = devicesFile ?? '${tmp.path}/serve-devices.json';
    PerchServeConfig build(Map<Symbol, Object?> arguments) =>
        Function.apply(PerchServeConfig.new, <Object?>[], arguments)
            as PerchServeConfig;
    // `devicesFile` is ALWAYS passed: a config without it would keep the
    // phones in the user's real ~/.perch/serve-devices.json. Only an option
    // that a server predates (`revBase`) may be dropped.
    final arguments = <Symbol, Object?>{...named, #devicesFile: devices};
    PerchServeConfig config;
    try {
      config = build(arguments);
    } on NoSuchMethodError {
      config = build(<Symbol, Object?>{...arguments}..remove(#revBase));
    }
    final kept = config.devicesFile;
    // Under a temp directory (a restarted server shares the first one's file).
    final temps = <String>{
      Directory.systemTemp.path,
      Directory.systemTemp.resolveSymbolicLinksSync(),
    };
    if (kept == null || !temps.any(kept.startsWith)) {
      throw StateError('the serve rig must keep its devices file in a temp '
          'directory, never the real home: $kept');
    }
    final server = PerchServer(config);
    await server.start();
    addTearDown(server.close);
    return ServeRig._(server, clock, logs, tmp, devices);
  }

  Uri main(String path, [Map<String, String>? query]) => Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.port,
        path: path,
        queryParameters: query,
      );

  Uri control(String path, [Map<String, String>? query]) => Uri(
        scheme: 'http',
        host: '127.0.0.1',
        port: server.controlPort,
        path: path,
        queryParameters: query,
      );

  Map<String, String> bearer(String token) =>
      <String, String>{'authorization': 'Bearer $token'};

  Map<String, String> get secret =>
      <String, String>{'x-perch-secret': server.controlSecret};

  Future<Resp> send(
    String method,
    Uri uri, {
    Object? json,
    String? bodyText,
    List<int>? bodyBytes,
    Map<String, String> headers = const <String, String>{},
  }) =>
      sendHttp(
        method,
        uri,
        json: json,
        bodyText: bodyText,
        bodyBytes: bodyBytes,
        headers: headers,
      );

  static int _attempts = 0;

  /// A fresh, valid attempt id (a new one for every call).
  static String nextAttemptId() =>
      'attempt-${(_attempts++).toString().padLeft(12, '0')}';

  PairRequest pairRequest({
    String? code,
    String? attemptId,
    String model = 'SM-S936U',
    String shellVersionName = '3.50.0-perch-371f77202a73-t65d7b7ea',
    String? installId,
  }) =>
      PairRequest(
        code: code ?? server.currentPairingCode,
        attemptId: attemptId ?? nextAttemptId(),
        device: DeviceInfo(
          model: model,
          androidSdk: 36,
          shellVersionName: shellVersionName,
          installId: installId,
        ),
      );

  Future<Resp> postPair({
    String? code,
    String? attemptId,
    String model = 'SM-S936U',
    String? shellVersionName,
    String? installId,
  }) =>
      send(
        'POST',
        main('/v1/pair'),
        json: pairRequest(
          code: code,
          attemptId: attemptId,
          installId: installId,
          model: model,
          shellVersionName:
              shellVersionName ?? '3.50.0-perch-371f77202a73-t65d7b7ea',
        ).toJson(),
      );

  /// Pairs a device with the current code; returns its token.
  Future<String> pair({
    String model = 'SM-S936U',
    String? shellVersionName,
    String? attemptId,
    String? installId,
  }) async {
    final response = await postPair(
      model: model,
      shellVersionName: shellVersionName,
      attemptId: attemptId,
      installId: installId,
    );
    expect(response.status, 200, reason: response.text);
    return PairResponse.fromJson(response.json).token;
  }

  /// Writes [kernel] and [assets] (path -> text) under a fresh directory and
  /// returns the body of a `POST /control/publish`.
  Map<String, Object?> publishBody({
    String projectId = '3f9a1c2b',
    String projectName = 'hello_app',
    String engineRev = '371f77202a73',
    String shellKey = 'a1b2c3d4',
    String kernel = 'abc',
    Map<String, String> assets = const <String, String>{
      'AssetManifest.bin': 'hello',
      'fonts/a.ttf': 'foo',
      'images/logo.png': 'bar',
    },
  }) {
    final dir = Directory('${tmp.path}/bundle_${_bundles++}')..createSync();
    final kernelFile = File('${dir.path}/kernel_blob.bin')
      ..writeAsStringSync(kernel);
    final assetsDir = Directory('${dir.path}/flutter_assets')..createSync();
    assets.forEach((path, text) {
      File('${assetsDir.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(text);
    });
    return <String, Object?>{
      'projectId': projectId,
      'projectName': projectName,
      'engineRev': engineRev,
      'shellKey': shellKey,
      'kernelPath': kernelFile.path,
      'assetsDir': assetsDir.path,
    };
  }

  int _bundles = 0;

  Future<Resp> publish([Map<String, Object?>? body]) => send(
        'POST',
        control('/control/publish'),
        json: body ?? publishBody(),
        headers: secret,
      );

  Future<SessionManifest> manifest(String token) async {
    final response =
        await send('GET', main('/v1/session'), headers: bearer(token));
    expect(response.status, 200, reason: response.text);
    return SessionManifest.fromJson(response.json);
  }

  Future<Resp> postStatus(String token, DeviceStatus status) => send(
        'POST',
        main('/v1/status'),
        json: status.toJson(),
        headers: bearer(token),
      );
}
