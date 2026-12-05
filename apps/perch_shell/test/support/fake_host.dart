import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The native (Kotlin) side of the launcher channel `dev.perch/launcher`, for
/// the tests: records every call from Dart and answers it.
///
/// The contract (pinned by launcher_client_test.dart and launcher_test.dart),
/// all with the standard codec:
///
/// Dart -> Kotlin (method calls on `dev.perch/launcher`):
/// - `getState` (no arguments) -> a map:
///   `{paired: bool, server: {host: String, port: int, name: String}?,
///   recents: [{id: String, name: String, server: String, lastUsed: int (epoch
///   milliseconds), compatible: bool, reason: String?}], shellVersion: String, engineRev: String, lastError:
///   String?, link: String?}`. `compatible` is false when the project needs
///   another generic shell than the installed one (its native plugins differ,
///   or it is unknown) and `reason` then says what to do (null when
///   compatible); `server` is the LAST server used (paired or
///   not); `link` is the deep link the shell was opened with, if any;
/// - `pair` `{host: String, port: int, code: String}` (the code upper case,
///   without a hyphen) -> `{ok: bool, error: String?}`; the error is one of
///   `wrong_code`, `expired`, `locked`, `unreachable` or a message to show;
/// - `openProject` `{id: String}`, `forget` `{id: String}`: -> null;
/// - `clearCache`, `disconnect` (no arguments) -> null;
/// Kotlin -> Dart (method calls Dart receives through `setMethodCallHandler`):
/// - `onState`: the same map as `getState` returns;
/// - `onLink`: `{url: String}`, a deep link that arrived while the shell runs.
class FakeHost {
  FakeHost() : state = defaultState();

  static const String channelName = 'dev.perch/launcher';
  static const MethodChannel channel = MethodChannel(channelName);

  static Map<String, Object?> defaultState() => <String, Object?>{
        'paired': false,
        'server': null,
        'recents': <Object?>[],
        'shellVersion': '3.50.0-perch-371f77202a73-t65d7b7ea',
        'engineRev': '371f77202a73',
        'lastError': null,
        'link': null,
      };

  final List<MethodCall> calls = <MethodCall>[];

  /// What `getState` answers (copy it before editing in a test).
  Map<String, Object?> state;

  /// What `pair` answers, unless [onPair] says otherwise.
  Map<String, Object?> pairResult = <String, Object?>{'ok': true};

  /// Overrides for single methods: return the result (or throw).
  final Map<String, FutureOr<Object?> Function(MethodCall call)> overrides =
      <String, FutureOr<Object?> Function(MethodCall call)>{};

  void install() {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, _handle);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
  }

  Future<Object?> _handle(MethodCall call) async {
    calls.add(call);
    final override = overrides[call.method];
    if (override != null) return override(call);
    switch (call.method) {
      case 'getState':
        return Map<String, Object?>.of(state);
      case 'pair':
        return Map<String, Object?>.of(pairResult);
      default:
        return null;
    }
  }

  List<MethodCall> callsOf(String method) =>
      calls.where((c) => c.method == method).toList();

  List<String> get names => calls.map((c) => c.method).toList();

  /// A Kotlin -> Dart call.
  Future<void> push(String method, Object? arguments) {
    const codec = StandardMethodCodec();
    return TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
      channelName,
      codec.encodeMethodCall(MethodCall(method, arguments)),
      (ByteData? reply) {},
    );
  }

  Future<void> pushState(Map<String, Object?> next) {
    state = Map<String, Object?>.of(next);
    return push('onState', next);
  }

  Future<void> pushLink(String url) =>
      push('onLink', <String, Object?>{'url': url});
}

/// Recents as the native side sends them.
Map<String, Object?> recent(
  String id, {
  String name = 'hello_app',
  String server = 'dev-laptop',
  int lastUsed = 0,
  bool compatible = true,
  String? reason,
}) =>
    <String, Object?>{
      'id': id,
      'name': name,
      'server': server,
      'lastUsed': lastUsed,
      'compatible': compatible,
      'reason': reason,
    };

/// A state, from the default one with [changes] applied.
Map<String, Object?> stateWith(Map<String, Object?> changes) =>
    <String, Object?>{...FakeHost.defaultState(), ...changes};

const Map<String, Object?> laptop = <String, Object?>{
  'host': '192.168.1.50',
  'port': 8787,
  'name': 'dev-laptop',
};
