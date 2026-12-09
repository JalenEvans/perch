/// The Perch protocol, version 1: the messages a paired device and
/// `perch serve` exchange, the pairing code, the session token, the links
/// that start a pairing, and the names that become paths on the device.
///
/// The golden files under `test/fixtures/protocol/` are the contract; the
/// Kotlin client of the shell follows them too.
library;

import 'dart:convert';
import 'dart:math';

/// The protocol version this perch speaks. Every message carries it.
const int protocolVersion = 1;

/// A message that is not valid Perch protocol: thrown by every `fromJson`.
class ProtocolException implements Exception {
  /// Creates an exception with a [message] that names what is wrong.
  const ProtocolException(this.message);

  /// What is wrong, naming the field at fault.
  final String message;

  @override
  String toString() => 'ProtocolException: $message';
}

// ---------------------------------------------------------------------------
// Reading JSON
// ---------------------------------------------------------------------------

/// The fields of a message object, with readers that name the field at
/// fault ([where] is the message or object being read).
class _Fields {
  _Fields(this.map, this.where);

  final Map<Object?, Object?> map;
  final String where;

  Never fail(String what) => throw ProtocolException('$where: $what');

  Object? _required(String field) {
    if (!map.containsKey(field)) fail('missing field "$field"');
    return map[field];
  }

  String string(String field) {
    final value = _required(field);
    if (value is! String) fail('"$field" must be a string');
    if (value.isEmpty) fail('"$field" must not be empty');
    return value;
  }

  String? optionalString(String field) {
    final value = map[field];
    if (value == null) return null;
    if (value is! String) fail('"$field" must be a string');
    return value;
  }

  int integer(String field, {required int min}) {
    final value = _required(field);
    if (value is! int) fail('"$field" must be an integer');
    if (value < min) fail('"$field" must be at least $min, got $value');
    return value;
  }

  _Fields object(String field) {
    final value = _required(field);
    if (value is! Map) fail('"$field" must be an object');
    return _Fields(value, '$where.$field');
  }

  List<Object?> list(String field) {
    final value = _required(field);
    if (value is! List) fail('"$field" must be a list');
    return value;
  }
}

/// The fields of a top-level message, after checking `protocolVersion`.
_Fields _message(Object? json, String name) {
  if (json is! Map) {
    throw ProtocolException('$name: expected a JSON object');
  }
  if (!json.containsKey('protocolVersion')) {
    throw ProtocolException('$name: missing field "protocolVersion"');
  }
  final version = json['protocolVersion'];
  if (version is! int || version != protocolVersion) {
    throw ProtocolException(
      '$name: unsupported protocolVersion $version '
      '(this perch speaks $protocolVersion)',
    );
  }
  return _Fields(json, name);
}

bool _listEquals<T>(List<T> a, List<T> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

/// The device a pairing request comes from.
class DeviceInfo {
  /// Creates the device description.
  const DeviceInfo({
    required this.model,
    required this.androidSdk,
    required this.shellVersionName,
    this.installId,
  });

  /// Reads the `device` object of a pairing request.
  factory DeviceInfo._read(_Fields f) {
    final installId = f.map['installId'];
    if (installId != null &&
        (installId is! String || !isValidInstallId(installId))) {
      f.fail('"installId" must be 16 to 64 characters of A-Z, a-z, 0-9, _ '
          'and -');
    }
    return DeviceInfo(
      model: f.string('model'),
      androidSdk: f.integer('androidSdk', min: 1),
      shellVersionName: f.string('shellVersionName'),
      installId: installId as String?,
    );
  }

  /// `Build.MODEL`, e.g. `SM-S936U`.
  final String model;

  /// `Build.VERSION.SDK_INT`.
  final int androidSdk;

  /// The versionName of the shell APK.
  final String shellVersionName;

  /// The random id the shell made once and keeps in its private files
  /// ([isValidInstallId]), so that pairing again replaces the phone instead
  /// of adding it; null for older shells. Private: never logged or returned.
  final String? installId;

  /// The JSON object (nested in a message: no `protocolVersion`).
  Map<String, Object?> toJson() => <String, Object?>{
        'model': model,
        'androidSdk': androidSdk,
        'shellVersionName': shellVersionName,
        if (installId != null) 'installId': installId,
      };

  @override
  bool operator ==(Object other) =>
      other is DeviceInfo &&
      other.model == model &&
      other.androidSdk == androidSdk &&
      other.shellVersionName == shellVersionName &&
      other.installId == installId;

  @override
  int get hashCode =>
      Object.hash(model, androidSdk, shellVersionName, installId);

  @override
  String toString() => 'DeviceInfo($model, sdk $androidSdk)';
}

/// `POST /v1/pair`: a device asks to pair with the code it was shown.
class PairRequest {
  /// Creates a pairing request.
  const PairRequest({
    required this.code,
    required this.attemptId,
    required this.device,
  });

  /// Reads a pairing request; throws [ProtocolException].
  factory PairRequest.fromJson(Object? json) {
    final f = _message(json, 'PairRequest');
    final code = f.string('code');
    final attemptId = f._required('attemptId');
    if (attemptId is! String) f.fail('"attemptId" must be a string');
    if (!isValidAttemptId(attemptId)) {
      // Not echoed: it is a capability.
      f.fail('"attemptId" must be 16 to 64 characters of A-Z, a-z, 0-9, _ '
          'and -');
    }
    return PairRequest(
      code: code,
      attemptId: attemptId,
      device: DeviceInfo._read(f.object('device')),
    );
  }

  /// The code as the user typed or scanned it; the server judges it.
  final String code;

  /// The phone's own random id of this pairing attempt ([isValidAttemptId]),
  /// the same on every try: a try whose answer was lost asks again with it
  /// and gets the same token back.
  final String attemptId;

  /// The device asking.
  final DeviceInfo device;

  /// The JSON message.
  Map<String, Object?> toJson() => <String, Object?>{
        'protocolVersion': protocolVersion,
        'code': code,
        'attemptId': attemptId,
        'device': device.toJson(),
      };

  @override
  bool operator ==(Object other) =>
      other is PairRequest &&
      other.code == code &&
      other.attemptId == attemptId &&
      other.device == device;

  @override
  int get hashCode => Object.hash(code, attemptId, device);

  @override
  String toString() => 'PairRequest(${device.model})';
}

/// The answer to a successful pairing: the device's session token.
class PairResponse {
  /// Creates a pairing response.
  const PairResponse({required this.token, required this.serverName});

  /// Reads a pairing response; throws [ProtocolException].
  factory PairResponse.fromJson(Object? json) {
    final f = _message(json, 'PairResponse');
    return PairResponse(
      token: f.string('token'),
      serverName: f.string('serverName'),
    );
  }

  /// The bearer token for every later request of the device.
  final String token;

  /// The name of the server (shown on the device).
  final String serverName;

  /// The JSON message.
  Map<String, Object?> toJson() => <String, Object?>{
        'protocolVersion': protocolVersion,
        'token': token,
        'serverName': serverName,
      };

  @override
  bool operator ==(Object other) =>
      other is PairResponse &&
      other.token == token &&
      other.serverName == serverName;

  @override
  int get hashCode => Object.hash(token, serverName);

  // Never the token.
  @override
  String toString() => 'PairResponse($serverName)';
}

/// The content of a file: its SHA-256 and its size.
class FileDigest {
  /// Creates a digest.
  const FileDigest({required this.sha256, required this.size});

  factory FileDigest._read(_Fields f) {
    final sha256 = f.string('sha256');
    if (!isSha256Hex(sha256)) {
      f.fail('"sha256" must be 64 lowercase hex digits');
    }
    return FileDigest(sha256: sha256, size: f.integer('size', min: 0));
  }

  /// 64 lowercase hex digits.
  final String sha256;

  /// In bytes.
  final int size;

  /// The JSON object.
  Map<String, Object?> toJson() =>
      <String, Object?>{'sha256': sha256, 'size': size};

  @override
  bool operator ==(Object other) =>
      other is FileDigest && other.sha256 == sha256 && other.size == size;

  @override
  int get hashCode => Object.hash(sha256, size);

  @override
  String toString() => 'FileDigest($sha256, $size)';
}

/// One file of the Flutter assets of a session.
class AssetEntry {
  /// Creates an asset entry.
  const AssetEntry({
    required this.path,
    required this.sha256,
    required this.size,
  });

  factory AssetEntry._read(_Fields f) {
    final path = f.string('path');
    if (!isSafeAssetPath(path)) {
      f.fail('unsafe "path": ${jsonEncode(path)}');
    }
    final digest = FileDigest._read(f);
    return AssetEntry(path: path, sha256: digest.sha256, size: digest.size);
  }

  /// Relative to `flutter_assets`, `/`-separated ([isSafeAssetPath]).
  final String path;

  /// 64 lowercase hex digits.
  final String sha256;

  /// In bytes.
  final int size;

  /// The JSON object.
  Map<String, Object?> toJson() =>
      <String, Object?>{'path': path, 'sha256': sha256, 'size': size};

  @override
  bool operator ==(Object other) =>
      other is AssetEntry &&
      other.path == path &&
      other.sha256 == sha256 &&
      other.size == size;

  @override
  int get hashCode => Object.hash(path, sha256, size);

  @override
  String toString() => 'AssetEntry($path)';
}

/// `GET /v1/session`: what the device should run, revision [rev].
class SessionManifest {
  /// Creates a manifest.
  const SessionManifest({
    required this.rev,
    required this.projectId,
    required this.projectName,
    required this.engineRev,
    this.shellKey,
    this.shellKind = kGenericShell,
    this.flavor,
    this.appId,
    required this.kernel,
    required this.assets,
  });

  /// Reads a manifest; throws [ProtocolException].
  factory SessionManifest.fromJson(Object? json) {
    final f = _message(json, 'SessionManifest');
    final projectId = f.string('projectId');
    if (!isSafeProjectId(projectId)) {
      f.fail('unsafe "projectId": ${jsonEncode(projectId)}');
    }
    final assets = <AssetEntry>[];
    final paths = <String>{};
    final list = f.list('assets');
    for (var i = 0; i < list.length; i++) {
      final item = list[i];
      if (item is! Map) f.fail('"assets"[$i] must be an object');
      final asset = AssetEntry._read(_Fields(item, '${f.where}.assets[$i]'));
      if (!paths.add(asset.path)) {
        f.fail('two assets with the path "${asset.path}"');
      }
      assets.add(asset);
    }
    final shellKind = f.map['shellKind'] ?? kGenericShell;
    if (shellKind != kGenericShell && shellKind != kProjectShell) {
      f.fail('"shellKind" must be "$kGenericShell" or "$kProjectShell"');
    }
    final flavor = f.map['flavor'];
    if (flavor != null && (flavor is! String || !isValidFlavor(flavor))) {
      f.fail('"flavor" must be 1 to 64 characters of A-Z, a-z, 0-9, _ and -');
    }
    final appId = f.map['appId'];
    if (appId != null) {
      if (appId is! String || !isValidAppId(appId)) {
        f.fail('"appId" must be an Android package name (com.example.app)');
      }
      if (shellKind != kProjectShell) {
        f.fail('"appId" is only for a "$kProjectShell" shellKind');
      }
    }
    final shellKey = f.map['shellKey'];
    if (shellKey != null &&
        (shellKey is! String || !isValidShellKey(shellKey))) {
      f.fail('"shellKey" must be 8 lower-case hex characters');
    }
    return SessionManifest(
      rev: f.integer('rev', min: 1),
      projectId: projectId,
      projectName: f.string('projectName'),
      engineRev: f.string('engineRev'),
      shellKey: shellKey as String?,
      shellKind: shellKind as String,
      flavor: flavor as String?,
      appId: appId as String?,
      kernel: FileDigest._read(f.object('kernel')),
      assets: List<AssetEntry>.unmodifiable(assets),
    );
  }

  /// The revision, 1 for the first publish of a server.
  final int rev;

  /// The project ([isSafeProjectId]; a directory name on the device).
  final String projectId;

  /// The name shown on the device.
  final String projectName;

  /// The first 12 hex digits of the engine revision the kernel needs.
  final String engineRev;

  /// The key of the generic shell the project needs ([isValidShellKey]: the
  /// `-t<key>` of that shell's version name, from its template, recipe,
  /// native plugins and manifest additions); null when unknown (a manifest
  /// stored before it existed). A shell with another key has other native
  /// plugins and must not run the project.
  final String? shellKey;

  /// The kind of shell [shellKey] names: [kGenericShell] (its `-t<key>`, the
  /// default, left out of the JSON) or [kProjectShell] (a project shell's
  /// `-p<fingerprint>`). The two are never interchangeable.
  final String shellKind;

  /// The project shell's product flavor ([isValidFlavor]), or null.
  final String? flavor;

  /// The project shell's applicationId ([isValidAppId]), only for a
  /// [kProjectShell] manifest; null when unknown.
  final String? appId;

  /// The `kernel_blob.bin`.
  final FileDigest kernel;

  /// The Flutter assets, sorted by path.
  final List<AssetEntry> assets;

  /// The JSON message.
  Map<String, Object?> toJson() => <String, Object?>{
        'protocolVersion': protocolVersion,
        'rev': rev,
        'projectId': projectId,
        'projectName': projectName,
        'engineRev': engineRev,
        if (shellKey != null) 'shellKey': shellKey,
        if (shellKind != kGenericShell) 'shellKind': shellKind,
        if (flavor != null) 'flavor': flavor,
        if (appId != null) 'appId': appId,
        'kernel': kernel.toJson(),
        'assets': <Object?>[for (final asset in assets) asset.toJson()],
      };

  @override
  bool operator ==(Object other) =>
      other is SessionManifest &&
      other.rev == rev &&
      other.projectId == projectId &&
      other.projectName == projectName &&
      other.engineRev == engineRev &&
      other.shellKey == shellKey &&
      other.shellKind == shellKind &&
      other.flavor == flavor &&
      other.appId == appId &&
      other.kernel == kernel &&
      _listEquals(other.assets, assets);

  @override
  int get hashCode => Object.hash(
        rev,
        projectId,
        projectName,
        engineRev,
        shellKey,
        shellKind,
        flavor,
        appId,
        kernel,
        Object.hashAll(assets),
      );

  @override
  String toString() => 'SessionManifest(rev $rev, $projectName)';
}

/// What the app on a device is doing.
enum DeviceState {
  /// The launcher: no session running.
  launcher,

  /// Downloading a session.
  syncing,

  /// Running the session (with a VM service).
  running,

  /// The session failed; see the message.
  error,
}

/// `POST /v1/status`: what a device reports.
class DeviceStatus {
  /// Creates a status.
  const DeviceStatus({
    required this.projectId,
    required this.rev,
    required this.state,
    this.vmServiceUri,
    this.message,
  });

  /// Reads a status; throws [ProtocolException].
  factory DeviceStatus.fromJson(Object? json) {
    final f = _message(json, 'DeviceStatus');
    final stateName = f._required('state');
    DeviceState? state;
    for (final s in DeviceState.values) {
      if (s.name == stateName) state = s;
    }
    if (state == null) {
      f.fail('unknown "state": ${jsonEncode(stateName)}');
    }
    final uri = f.optionalString('vmServiceUri');
    if (uri != null && !_isServiceUri(uri)) {
      f.fail('"vmServiceUri" must be an http(s) or ws(s) URL');
    }
    return DeviceStatus(
      projectId: f.string('projectId'),
      rev: f.integer('rev', min: 0),
      state: state,
      vmServiceUri: uri,
      message: f.optionalString('message'),
    );
  }

  /// The project the status is about.
  final String projectId;

  /// The session revision (0: none yet).
  final int rev;

  /// What the app is doing.
  final DeviceState state;

  /// The Dart VM service of the running session, if any.
  final String? vmServiceUri;

  /// Progress or error text, if any.
  final String? message;

  /// The JSON message (absent optional fields are left out).
  Map<String, Object?> toJson() => <String, Object?>{
        'protocolVersion': protocolVersion,
        'projectId': projectId,
        'rev': rev,
        'state': state.name,
        if (vmServiceUri != null) 'vmServiceUri': vmServiceUri,
        if (message != null) 'message': message,
      };

  @override
  bool operator ==(Object other) =>
      other is DeviceStatus &&
      other.projectId == projectId &&
      other.rev == rev &&
      other.state == state &&
      other.vmServiceUri == vmServiceUri &&
      other.message == message;

  @override
  int get hashCode => Object.hash(projectId, rev, state, vmServiceUri, message);

  @override
  String toString() => 'DeviceStatus($projectId rev $rev ${state.name})';
}

bool _isServiceUri(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null || uri.host.isEmpty) return false;
  return const <String>{'http', 'https', 'ws', 'wss'}.contains(uri.scheme);
}

// ---------------------------------------------------------------------------
// The pairing code
// ---------------------------------------------------------------------------

/// The characters of a pairing code: no `0 O 1 I L`, which are easily
/// confused.
const String pairingCodeAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';

/// The number of characters of a pairing code.
const int pairingCodeLength = 6;

/// A fresh pairing code: [pairingCodeLength] characters, each drawn with
/// `random.nextInt(31)`, in order.
String generatePairingCode(Random random) {
  final out = StringBuffer();
  for (var i = 0; i < pairingCodeLength; i++) {
    out.write(pairingCodeAlphabet[random.nextInt(pairingCodeAlphabet.length)]);
  }
  return out.toString();
}

/// [input] as a pairing code: trimmed, spaces and hyphens inside ignored,
/// upper-cased. Null unless that gives [pairingCodeLength] characters of
/// the [pairingCodeAlphabet].
String? parsePairingCode(String input) {
  final code = input.trim().replaceAll(RegExp('[ -]'), '').toUpperCase();
  if (code.length != pairingCodeLength) return null;
  for (var i = 0; i < code.length; i++) {
    if (!pairingCodeAlphabet.contains(code[i])) return null;
  }
  return code;
}

/// [code] for display: `K7M-Q3X`.
String formatPairingCode(String code) {
  final half = code.length ~/ 2;
  return '${code.substring(0, half)}-${code.substring(half)}';
}

// ---------------------------------------------------------------------------
// Tokens
// ---------------------------------------------------------------------------

/// A fresh token: 32 bytes, each `random.nextInt(256)` in order, as
/// unpadded base64url (43 characters).
String generateToken(Random random) {
  final bytes = List<int>.generate(32, (_) => random.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}

// 43 base64url characters carry 258 bits; the last one holds the final 2
// bits of byte 32 in its top bits, so its low 2 bits must be zero.
final RegExp _token = RegExp(r'^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$');

/// Whether [text] is a token as [generateToken] makes them.
bool isWellFormedToken(String text) => _token.hasMatch(text);

/// Whether [a] and [b] are the same non-empty text, compared without
/// stopping at the first difference.
bool tokensEqual(String a, String b) {
  if (a.isEmpty || a.length != b.length) return false;
  var diff = 0;
  for (var i = 0; i < a.length; i++) {
    diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
  }
  return diff == 0;
}

// ---------------------------------------------------------------------------
// Links
// ---------------------------------------------------------------------------

/// What a connect link or landing URL says: where the server is and the code.
class ConnectLink {
  /// Creates a link value.
  const ConnectLink({
    required this.host,
    required this.port,
    required this.code,
  });

  /// An IPv4 address or a hostname.
  final String host;

  /// 1..65535.
  final int port;

  /// A pairing code, normalized.
  final String code;

  @override
  bool operator ==(Object other) =>
      other is ConnectLink &&
      other.host == host &&
      other.port == port &&
      other.code == code;

  @override
  int get hashCode => Object.hash(host, port, code);

  @override
  String toString() => 'ConnectLink($host:$port)';
}

final RegExp _host = RegExp(r'^[A-Za-z0-9.-]+$');

bool _isHost(String host) => _host.hasMatch(host);

bool _isPort(int port) => port >= 1 && port <= 65535;

int? _parsePort(String? text) {
  if (text == null || !RegExp(r'^[0-9]{1,5}$').hasMatch(text)) return null;
  final port = int.parse(text);
  return _isPort(port) ? port : null;
}

/// Checks the parts of a link; returns the normalized code.
String _checkLink(String host, int port, String code) {
  if (!_isHost(host)) {
    throw ArgumentError.value(host, 'host', 'not an IPv4 address or hostname');
  }
  if (!_isPort(port)) {
    throw ArgumentError.value(port, 'port', 'not 1..65535');
  }
  final normalized = parsePairingCode(code);
  if (normalized == null) {
    throw ArgumentError.value(code, 'code', 'not a pairing code');
  }
  return normalized;
}

/// The link the shell opens: `perch://connect?host=…&port=…&code=…`.
///
/// Throws [ArgumentError] for a bad host, port or code.
String connectLink({
  required String host,
  required int port,
  required String code,
}) {
  final normalized = _checkLink(host, port, code);
  return 'perch://connect?host=$host&port=$port&code=$normalized';
}

/// A [connectLink] read back, or null for anything else.
ConnectLink? parseConnectLink(String text) {
  final uri = Uri.tryParse(text);
  if (uri == null ||
      uri.scheme != 'perch' ||
      uri.host != 'connect' ||
      uri.path.isNotEmpty) {
    return null;
  }
  final query = uri.queryParameters;
  final host = query['host'];
  final port = _parsePort(query['port']);
  final code = parsePairingCode(query['code'] ?? '');
  if (host == null || !_isHost(host) || port == null || code == null) {
    return null;
  }
  return ConnectLink(host: host, port: port, code: code);
}

/// The page a phone camera opens: `http://<host>:<port>/c/<CODE>`.
///
/// Throws [ArgumentError] for a bad host, port or code.
String landingUrl({
  required String host,
  required int port,
  required String code,
}) {
  final normalized = _checkLink(host, port, code);
  return 'http://$host:$port/c/$normalized';
}

/// A [landingUrl] read back, or null for anything else.
ConnectLink? parseLandingUrl(String text) {
  final match = RegExp(r'^http://([A-Za-z0-9.-]+):([0-9]{1,5})/c/([^/?#]+)$')
      .firstMatch(text);
  if (match == null) return null;
  final port = _parsePort(match[2]);
  final code = parsePairingCode(match[3]!);
  if (port == null || code == null) return null;
  return ConnectLink(host: match[1]!, port: port, code: code);
}

// ---------------------------------------------------------------------------
// Names that become paths
// ---------------------------------------------------------------------------

final RegExp _controlCharacter = RegExp('[\u0000-\u001f\u007f]');

/// Whether [path] is a safe relative asset path: `/`-separated, no empty,
/// `.` or `..` segment, no leading `/`, no `\`, no `:` (drive letters), no
/// control characters, at most 1024 characters.
bool isSafeAssetPath(String path) {
  if (path.isEmpty || path.length > 1024) return false;
  if (path.contains(r'\') ||
      path.contains(':') ||
      _controlCharacter.hasMatch(path)) {
    return false;
  }
  for (final segment in path.split('/')) {
    if (segment.isEmpty || segment == '.' || segment == '..') return false;
  }
  return true;
}

final RegExp _sha256 = RegExp(r'^[0-9a-f]{64}$');

/// Whether [text] is a SHA-256 in 64 lowercase hex digits.
bool isSha256Hex(String text) => _sha256.hasMatch(text);

final RegExp _projectId = RegExp(r'^[A-Za-z0-9._-]{1,64}$');

/// Whether [id] is a safe project id: 1..64 letters, digits, dots,
/// underscores and hyphens, not only dots.
bool isSafeProjectId(String id) =>
    _projectId.hasMatch(id) && id.replaceAll('.', '').isNotEmpty;

final RegExp _attemptId = RegExp(r'^[A-Za-z0-9_-]{16,64}$');

/// Whether [id] is an install id: 16..64 characters of `A-Za-z0-9_-` (the
/// random id a shell keeps to be recognised when it pairs again).
bool isValidInstallId(String id) => _attemptId.hasMatch(id);

final RegExp _shellKey = RegExp(r'^[0-9a-f]{8}$');

/// [SessionManifest.shellKind] of a generic shell (`-t<key>`).
const String kGenericShell = 'generic';

/// [SessionManifest.shellKind] of a project shell (`-p<fingerprint>`).
const String kProjectShell = 'project';

final RegExp _flavor = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// Whether [flavor] is a manifest flavor: 1..64 of `A-Za-z0-9_-`.
bool isValidFlavor(String flavor) => _flavor.hasMatch(flavor);

final RegExp _shellVersionHeader = RegExp(r'^[\x21-\x7E]{1,128}$');

/// Whether [value] may be an `X-Perch-Shell` header (a build's versionName):
/// 1..128 printable ASCII characters, no spaces or controls.
bool isValidShellVersionHeader(String value) =>
    _shellVersionHeader.hasMatch(value);

final RegExp _appId =
    RegExp(r'^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$');

/// Whether [appId] is an Android package name: two or more dot-separated
/// segments, each a letter then letters, digits or `_`; at most 255
/// characters.
bool isValidAppId(String appId) =>
    appId.length <= 255 && _appId.hasMatch(appId);

/// Whether [key] is a generic shell key: exactly 8 lower-case hex characters.
bool isValidShellKey(String key) => _shellKey.hasMatch(key);

/// Whether [id] is a pairing attempt id: 16..64 letters, digits, `_` and `-`.
bool isValidAttemptId(String id) => _attemptId.hasMatch(id);
