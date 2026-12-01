/// The wire protocol version spoken by this package.
///
/// Peers are compatible only when their protocol versions are equal.
const int kProtocolVersion = 1;

/// The device platform a Perch Dev Client runs on.
///
/// The wire name of each value is its [Enum.name].
enum DevicePlatform { android, ios }

/// How the Perch Dev Client shell executes Dart code.
///
/// The wire name of each value is its [Enum.name].
enum ShellMode { jit, interpreter }

/// Thrown when a protocol message is malformed.
class ProtocolException implements Exception {
  /// Creates an exception for the offending [field] with a [message].
  const ProtocolException(this.field, this.message);

  /// The name of the field that failed to decode.
  final String field;

  /// A human-readable description of the problem.
  final String message;

  @override
  String toString() => 'ProtocolException($field): $message';
}

/// The handshake message each peer sends when a connection opens.
class Hello {
  /// Creates a handshake message.
  const Hello({
    required this.protocolVersion,
    required this.platform,
    required this.shellMode,
    required this.flutterVersion,
    required this.shellVersion,
  });

  /// Decodes a [Hello] from its JSON map, ignoring unknown keys.
  ///
  /// Throws a [ProtocolException] naming the field when a key is missing,
  /// has the wrong type, or holds an unknown enum value.
  factory Hello.fromJson(Map<String, Object?> json) {
    return Hello(
      protocolVersion: _read<int>(json, 'protocolVersion', 'an int'),
      platform: _readEnum(json, 'platform', DevicePlatform.values),
      shellMode: _readEnum(json, 'shellMode', ShellMode.values),
      flutterVersion: _read<String>(json, 'flutterVersion', 'a string'),
      shellVersion: _read<String>(json, 'shellVersion', 'a string'),
    );
  }

  /// The protocol version the sender speaks.
  final int protocolVersion;

  /// The sender's device platform.
  final DevicePlatform platform;

  /// The sender's shell execution mode.
  final ShellMode shellMode;

  /// The Flutter SDK version the sender was built with.
  final String flutterVersion;

  /// The version of the sender's shell.
  final String shellVersion;

  /// Encodes this message as a JSON-compatible map.
  Map<String, Object?> toJson() => <String, Object?>{
        'protocolVersion': protocolVersion,
        'platform': platform.name,
        'shellMode': shellMode.name,
        'flutterVersion': flutterVersion,
        'shellVersion': shellVersion,
      };

  @override
  bool operator ==(Object other) =>
      other is Hello &&
      other.protocolVersion == protocolVersion &&
      other.platform == platform &&
      other.shellMode == shellMode &&
      other.flutterVersion == flutterVersion &&
      other.shellVersion == shellVersion;

  @override
  int get hashCode => Object.hash(
        protocolVersion,
        platform,
        shellMode,
        flutterVersion,
        shellVersion,
      );

  @override
  String toString() => 'Hello(protocolVersion: $protocolVersion, '
      'platform: ${platform.name}, shellMode: ${shellMode.name}, '
      'flutterVersion: $flutterVersion, shellVersion: $shellVersion)';
}

/// Whether peers sending [a] and [b] can talk to each other.
bool isCompatible(Hello a, Hello b) => a.protocolVersion == b.protocolVersion;

T _read<T>(Map<String, Object?> json, String field, String expected) {
  if (!json.containsKey(field)) {
    throw ProtocolException(field, 'missing required field "$field"');
  }
  final value = json[field];
  if (value is! T) {
    throw ProtocolException(
      field,
      'expected $expected for "$field" but got ${value.runtimeType}',
    );
  }
  return value;
}

E _readEnum<E extends Enum>(
  Map<String, Object?> json,
  String field,
  List<E> values,
) {
  final name = _read<String>(json, field, 'a string');
  for (final value in values) {
    if (value.name == name) return value;
  }
  final allowed = values.map((v) => v.name).join(', ');
  throw ProtocolException(
    field,
    'unknown $field "$name"; expected one of: $allowed',
  );
}
