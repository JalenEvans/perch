import 'dart:async';

import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/services.dart';

/// The channel the native launcher host listens on.
const String kLauncherChannelName = 'dev.perch/launcher';

/// The `perch serve` the phone is (or was last) paired with.
class LauncherServer {
  const LauncherServer({
    required this.host,
    required this.port,
    required this.name,
  });

  final String host;
  final int port;
  final String name;

  /// `192.168.1.50:8787`.
  String get address => '$host:$port';

  @override
  bool operator ==(Object other) =>
      other is LauncherServer &&
      other.host == host &&
      other.port == port &&
      other.name == name;

  @override
  int get hashCode => Object.hash(host, port, name);

  @override
  String toString() => 'LauncherServer($name, $address)';
}

/// A project opened before.
class RecentProject {
  const RecentProject({
    required this.id,
    required this.name,
    required this.server,
    required this.lastUsed,
    this.compatible = true,
    this.reason,
  });

  final String id;
  final String name;

  /// The name of the server it came from.
  final String server;

  /// Epoch milliseconds.
  final int lastUsed;

  /// False when the project needs another generic shell than the installed
  /// one (only an explicit false from the host means so).
  final bool compatible;

  /// What to do about it, when it is not [compatible].
  final String? reason;

  @override
  bool operator ==(Object other) =>
      other is RecentProject &&
      other.id == id &&
      other.name == name &&
      other.server == server &&
      other.lastUsed == lastUsed &&
      other.compatible == compatible &&
      other.reason == reason;

  @override
  int get hashCode =>
      Object.hash(id, name, server, lastUsed, compatible, reason);

  @override
  String toString() => 'RecentProject($id, $name)';
}

/// The answer to a pairing attempt.
class PairResult {
  const PairResult({required this.ok, this.error});

  final bool ok;

  /// `wrong_code`, `expired`, `locked`, `unreachable` or a message to show.
  final String? error;

  @override
  bool operator ==(Object other) =>
      other is PairResult && other.ok == ok && other.error == error;

  @override
  int get hashCode => Object.hash(ok, error);

  @override
  String toString() => 'PairResult(ok: $ok, error: $error)';
}

int? _asInt(Object? value) => value is num ? value.toInt() : null;

LauncherServer? _serverFrom(Object? value) {
  if (value is! Map) return null;
  final Object? host = value['host'];
  final int? port = _asInt(value['port']);
  if (host is! String || host.isEmpty || port == null) return null;
  final Object? name = value['name'];
  return LauncherServer(
    host: host,
    port: port,
    name: name is String && name.isNotEmpty ? name : host,
  );
}

RecentProject? _recentFrom(Object? value) {
  if (value is! Map) return null;
  final Object? id = value['id'];
  final Object? name = value['name'];
  if (id is! String || name is! String) return null;
  final Object? server = value['server'];
  final Object? reason = value['reason'];
  return RecentProject(
    id: id,
    name: name,
    server: server is String ? server : '',
    lastUsed: _asInt(value['lastUsed']) ?? 0,
    compatible: value['compatible'] != false,
    reason: reason is String ? reason : null,
  );
}

/// Everything the launcher shows, as the native side reports it.
class LauncherState {
  const LauncherState({
    this.paired = false,
    this.server,
    this.recents = const <RecentProject>[],
    this.shellVersion = '',
    this.engineRev = '',
    this.lastError,
    this.link,
  });

  /// Tolerant: anything that is not a map is the default state, a missing key
  /// is its default, a malformed server or recent is dropped.
  factory LauncherState.fromMap(Object? map) {
    if (map is! Map) return const LauncherState();
    final Object? recents = map['recents'];
    final Object? shellVersion = map['shellVersion'];
    final Object? engineRev = map['engineRev'];
    final Object? lastError = map['lastError'];
    final Object? link = map['link'];
    return LauncherState(
      paired: map['paired'] == true,
      server: _serverFrom(map['server']),
      recents: recents is List
          ? <RecentProject>[
              for (final Object? item in recents)
                if (_recentFrom(item) case final RecentProject recent) recent,
            ]
          : const <RecentProject>[],
      shellVersion: shellVersion is String ? shellVersion : '',
      engineRev: engineRev is String ? engineRev : '',
      lastError: lastError is String ? lastError : null,
      link: link is String ? link : null,
    );
  }

  final bool paired;

  /// The last server used, paired or not.
  final LauncherServer? server;
  final List<RecentProject> recents;
  final String shellVersion;
  final String engineRev;
  final String? lastError;

  /// The deep link the shell was opened with, if any.
  final String? link;

  @override
  bool operator ==(Object other) =>
      other is LauncherState &&
      other.paired == paired &&
      other.server == server &&
      listEquals(other.recents, recents) &&
      other.shellVersion == shellVersion &&
      other.engineRev == engineRev &&
      other.lastError == lastError &&
      other.link == link;

  @override
  int get hashCode => Object.hash(
        paired,
        server,
        Object.hashAll(recents),
        shellVersion,
        engineRev,
        lastError,
        link,
      );

  @override
  String toString() =>
      'LauncherState(paired: $paired, server: $server, recents: $recents)';
}

/// Dart's end of the `dev.perch/launcher` channel.
class LauncherClient {
  LauncherClient({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel(kLauncherChannelName) {
    _channel.setMethodCallHandler(_onHostCall);
  }

  final MethodChannel _channel;
  final StreamController<LauncherState> _states =
      StreamController<LauncherState>.broadcast();
  final StreamController<String> _links = StreamController<String>.broadcast();
  bool _disposed = false;

  /// Every `onState` call from the host.
  Stream<LauncherState> get states => _states.stream;

  /// The `url` of every `onLink` call from the host.
  Stream<String> get links => _links.stream;

  Future<Object?> _onHostCall(MethodCall call) async {
    if (_disposed) return null;
    switch (call.method) {
      case 'onState':
        _states.add(LauncherState.fromMap(call.arguments));
      case 'onLink':
        final Object? arguments = call.arguments;
        final Object? url = arguments is Map ? arguments['url'] : null;
        if (url is String) _links.add(url);
      default:
        break; // a method this version does not know
    }
    return null;
  }

  /// The current state; the default state when the host cannot answer.
  Future<LauncherState> getState() async {
    try {
      return LauncherState.fromMap(
        await _channel.invokeMethod<Object?>('getState'),
      );
    } catch (_) {
      return const LauncherState();
    }
  }

  /// Pairs with `perch serve`; never throws.
  Future<PairResult> pair({
    required String host,
    required int port,
    required String code,
  }) async {
    try {
      final Object? answer = await _channel.invokeMethod<Object?>(
        'pair',
        <String, Object?>{'host': host, 'port': port, 'code': code},
      );
      if (answer is! Map) return const PairResult(ok: false);
      final Object? error = answer['error'];
      return PairResult(
        ok: answer['ok'] == true,
        error: error is String ? error : null,
      );
    } on PlatformException catch (e) {
      return PairResult(ok: false, error: e.code);
    } catch (e) {
      return PairResult(ok: false, error: '$e');
    }
  }

  Future<void> openProject(String id) =>
      _channel.invokeMethod<void>('openProject', <String, Object?>{'id': id});

  Future<void> forget(String id) =>
      _channel.invokeMethod<void>('forget', <String, Object?>{'id': id});

  Future<void> clearCache() => _channel.invokeMethod<void>('clearCache');

  Future<void> disconnect() => _channel.invokeMethod<void>('disconnect');

  /// Removes the channel handler and closes the streams.
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _channel.setMethodCallHandler(null);
    _states.close();
    _links.close();
  }
}
