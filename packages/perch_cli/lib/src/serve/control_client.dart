import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../protocol/protocol.dart';
import 'serve.dart';

/// Why the control API of `perch serve` could not be used.
enum ControlProblem {
  /// No `serve.json`, or one that can't be read.
  noState,

  /// Nothing answers on the control port (a `perch serve` that is gone).
  notAnswering,

  /// It answered but refused the secret (another `perch serve` took the
  /// port, or the file is stale).
  refused,

  /// It answered something unexpected.
  unexpected,
}

/// A failed control request; [message] is for the user and never holds the
/// secret.
class ControlException implements Exception {
  /// Creates an exception.
  const ControlException(this.problem, this.message);

  /// What kind of failure.
  final ControlProblem problem;

  /// What went wrong and what to do.
  final String message;

  @override
  String toString() => 'ControlException: $message';
}

/// What `GET /control/session` says: the published revision (0: none) and
/// the build a phone needs for it.
class ControlSession {
  /// Creates a description.
  const ControlSession({
    required this.rev,
    this.engineRev,
    this.shellKey,
    this.shellKind,
    this.appId,
  });

  /// The published revision; 0 before anything is published.
  final int rev;

  /// The engine, shell key and kind (`generic`/`project`) of the session.
  final String? engineRev;
  final String? shellKey;
  final String? shellKind;

  /// The project app a project session is for, when known.
  final String? appId;
}

/// A device as `GET /control/devices` describes it.
class ControlDevice {
  /// Creates a description.
  const ControlDevice({
    required this.model,
    required this.shellVersionName,
    required this.status,
    required this.lastSeen,
    this.appId,
    this.id = '',
  });

  /// The id of its entry in serve's devices file (tells two phones of one
  /// model apart; never the token).
  final String id;

  /// `Build.MODEL`.
  final String model;

  /// The versionName of its shell.
  final String shellVersionName;

  /// Its latest status, if any.
  final DeviceStatus? status;

  /// Its last request (UTC), if the server said.
  final DateTime? lastSeen;

  /// The app it talks from, once perch serve knows it.
  final String? appId;
}

/// The control API of a running `perch serve`, found through its
/// `serve.json`.
class ControlClient {
  ControlClient._(this.port, this._secret, this.timeout);

  /// The client for the server whose `serve.json` is at [statePath].
  ///
  /// Throws [ControlException] ([ControlProblem.noState]) when there is none.
  static Future<ControlClient> open(
    String statePath, {
    Duration timeout = const Duration(seconds: 10),
  }) async {
    final state = await readServeState(statePath);
    if (state == null) {
      throw ControlException(
        ControlProblem.noState,
        'No `perch serve` is running (there is no usable $statePath). '
        'Start one: run `perch serve` in another terminal.',
      );
    }
    return ControlClient._(state.port, state.secret, timeout);
  }

  /// The control port on loopback.
  final int port;
  final String _secret;

  /// How long a request may take (long polls excepted).
  final Duration timeout;

  /// `GET /control/devices`.
  Future<List<ControlDevice>> devices() async {
    final body = await _request('GET', '/control/devices');
    final list = body is Map ? body['devices'] : null;
    if (list is! List) throw _unexpected();
    return <ControlDevice>[
      for (final item in list)
        if (item is Map) _device(item),
    ];
  }

  /// `GET /control/session`: the published revision (0: none).
  Future<int> sessionRev() async {
    final body = await _request('GET', '/control/session');
    final rev = body is Map ? body['rev'] : null;
    if (rev is! int) throw _unexpected();
    return rev;
  }

  /// `GET /control/session`: the published revision and the build a phone
  /// needs to run it (null fields before anything is published).
  Future<ControlSession> session() async {
    final body = await _request('GET', '/control/session');
    if (body is! Map || body['rev'] is! int) throw _unexpected();
    String? text(String name) {
      final value = body[name];
      return value is String ? value : null;
    }

    return ControlSession(
      rev: body['rev'] as int,
      engineRev: text('engineRev'),
      shellKey: text('shellKey'),
      shellKind: text('shellKind'),
      appId: text('appId'),
    );
  }

  /// `POST /control/app`: the landing page offers the project app [appId]
  /// (named [projectName]) for pairing. Publishes nothing.
  Future<void> registerApp(String appId, String projectName) async {
    await _request('POST', '/control/app', body: <String, Object?>{
      'appId': appId,
      'projectName': projectName,
    });
  }

  /// `POST /control/publish`; returns the new revision. Throws
  /// [ControlException] ([ControlProblem.unexpected]) with the server's
  /// message when it refuses the bundle.
  Future<int> publish(Map<String, Object?> body) async {
    final answer = await _request('POST', '/control/publish', body: body);
    final rev = answer is Map ? answer['rev'] : null;
    if (rev is! int) throw _unexpected();
    return rev;
  }

  ControlDevice _device(Map<Object?, Object?> item) {
    final statusJson = item['status'];
    DeviceStatus? status;
    if (statusJson != null) {
      try {
        status = DeviceStatus.fromJson(statusJson);
      } on ProtocolException {
        status = null;
      }
    }
    final model = item['model'];
    final shell = item['shellVersionName'];
    final seen = item['lastSeen'];
    return ControlDevice(
      model: model is String ? model : '?',
      shellVersionName: shell is String ? shell : '',
      status: status,
      lastSeen: seen is String ? DateTime.tryParse(seen) : null,
      appId: item['appId'] is String ? item['appId'] as String : null,
      id: item['id'] is String ? item['id'] as String : '',
    );
  }

  ControlException _unexpected([String? detail]) => ControlException(
        ControlProblem.unexpected,
        'perch serve gave an unexpected answer'
        '${detail == null ? '' : ': $detail'}. Restart `perch serve`.',
      );

  Future<Object?> _request(
    String method,
    String path, {
    Map<String, Object?>? body,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      return await _send(client, method, path, body).timeout(timeout);
    } on TimeoutException {
      throw ControlException(
        ControlProblem.notAnswering,
        'perch serve did not answer on port $port in time. Restart it: run '
        '`perch serve`.',
      );
    } on SocketException {
      throw ControlException(
        ControlProblem.notAnswering,
        'No `perch serve` answers on port $port (it has stopped). Start one: '
        'run `perch serve` in another terminal.',
      );
    } on HttpException {
      throw ControlException(
        ControlProblem.notAnswering,
        'The connection to `perch serve` on port $port broke. Run '
        '`perch serve` again.',
      );
    } finally {
      client.close(force: true);
    }
  }

  Future<Object?> _send(
    HttpClient client,
    String method,
    String path,
    Map<String, Object?>? body,
  ) async {
    final request =
        await client.openUrl(method, Uri.parse('http://127.0.0.1:$port$path'));
    request.headers.set('x-perch-secret', _secret);
    if (body != null) {
      request.headers.contentType = ContentType.json;
      request.add(utf8.encode(jsonEncode(body)));
    }
    final response = await request.close();
    final text = await utf8.decodeStream(response);
    Object? json;
    try {
      json = text.isEmpty ? null : jsonDecode(text);
    } on FormatException {
      json = null;
    }
    final status = response.statusCode;
    if (status == HttpStatus.unauthorized || status == HttpStatus.forbidden) {
      throw ControlException(
        ControlProblem.refused,
        'The server on port $port refused the secret in serve.json (a stale '
        'file, or another program on that port). Restart: run '
        '`perch serve`.',
      );
    }
    if (status == HttpStatus.badRequest && json is Map) {
      throw ControlException(
        ControlProblem.unexpected,
        '${json['message'] ?? 'perch serve refused the request.'}',
      );
    }
    if (status != HttpStatus.ok) throw _unexpected('HTTP $status');
    return json;
  }
}
