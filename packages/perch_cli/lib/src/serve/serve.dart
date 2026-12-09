/// `perch serve`: the laptop side of a Wi-Fi session. Devices pair with a
/// one-time code, then fetch the published session (a kernel and assets,
/// content-addressed) and report what they run; the laptop's own tools use a
/// separate control listener on loopback, guarded by a secret.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import '../device_label.dart' show sanitizeForTerminal;
import '../host_env.dart';
import '../paths.dart';
import '../protocol/protocol.dart';
import '../protocol/protocol.dart' as protocol show connectLink, landingUrl;
import 'sha256.dart';

/// A problem `perch serve` reports to the user (a port in use, no address).
class ServeException implements Exception {
  /// Creates an exception with a user-facing [message].
  const ServeException(this.message);

  /// What went wrong and what to do about it.
  final String message;

  @override
  String toString() => 'ServeException: $message';
}

/// [duration] for people: whole seconds rounded up, `N min` when that is a
/// whole number of minutes (one or more), else `N s`: `30 s`, `1 min`, `90 s`.
String formatCooldown(Duration duration) {
  final seconds = (duration.inMilliseconds + 999) ~/ 1000;
  if (seconds >= 60 && seconds % 60 == 0) return '${seconds ~/ 60} min';
  return '$seconds s';
}

/// How a [PerchServer] runs.
class PerchServeConfig {
  /// Creates a configuration.
  ///
  /// [host] is the address devices reach (it also goes into the links and
  /// the QR code); the device listener binds it on [port] (0: any free
  /// port). The control listener always binds loopback, on [controlPort].
  /// [stateFile], when given, receives the control port and secret while the
  /// server runs. [clock] and [random] default to the real time and
  /// `Random.secure()`; [log] gets one line per event, never a secret.
  PerchServeConfig({
    required this.host,
    this.port = 8787,
    this.controlPort = 0,
    this.serverName = 'perch',
    this.stateFile,
    String? devicesFile = _defaultDevicesFile,
    this.pairingTtl = const Duration(minutes: 10),
    this.pairReplayWindow = const Duration(minutes: 5),
    this.maxPairingAttempts = 5,
    this.revBase,
    this.pairingLockCooldown = const Duration(seconds: 30),
    this.pairingLockCooldownMax = const Duration(minutes: 10),
    this.longPollTimeout = const Duration(seconds: 25),
    DateTime Function()? clock,
    Random? random,
    void Function(String line)? log,
  })  : devicesFile = identical(devicesFile, _defaultDevicesFile)
            ? _homeDevicesFile()
            : devicesFile,
        clock = clock ?? DateTime.now,
        random = random ?? Random.secure(),
        log = log ?? _noLog;

  static void _noLog(String line) {}

  // Stands for "not given" (null means: keep no file).
  static const String _defaultDevicesFile = '\u0000default';

  /// `serveDevicesPath` of this machine; null without a home (the devices
  /// then live in memory only).
  static String? _homeDevicesFile() {
    try {
      return serveDevicesPath(
        environment: Platform.environment,
        operatingSystem: Platform.operatingSystem,
      );
    } on ServeException {
      return null;
    }
  }

  /// Where the paired devices are kept (`serve-devices.json`: their info and
  /// the SHA-256 of their tokens, never a token), so a restarted server still
  /// knows them; null: kept in memory only. Default: `serveDevicesPath` of
  /// this machine.
  final String? devicesFile;

  /// The address devices reach.
  final String host;

  /// The device port (0: any free port).
  final int port;

  /// The control port on loopback (0: any free port).
  final int controlPort;

  /// The name devices show for this server.
  final String serverName;

  /// Where the control port and secret are written (`serve.json`), if
  /// anywhere.
  final String? stateFile;

  /// How long a pairing code is valid.
  final Duration pairingTtl;

  /// How long after a code was used the same pairing attempt (`attemptId`)
  /// may ask again and get the same answer (for an answer that was lost).
  final Duration pairReplayWindow;

  /// Wrong codes allowed before pairing locks until a new code is issued.
  final int maxPairingAttempts;

  /// Where revisions count from. Null (the default): every publish gets
  /// `max(previous rev + 1, the clock in epoch milliseconds)`, so a restarted
  /// serve's revisions are above every earlier run's and a phone that kept an
  /// old `lastRev` is never told "nothing new". A number counts on from it
  /// instead (`0`: 1, 2, 3; for tests). Nothing published is rev 0 either way.
  final int? revBase;

  /// The cooldown after the first lock; it doubles with each further lock
  /// (since the last successful pairing), up to [pairingLockCooldownMax].
  final Duration pairingLockCooldown;

  /// The longest cooldown after a lock.
  final Duration pairingLockCooldownMax;

  /// How long `GET /v1/session` and `GET /control/status` wait for news.
  final Duration longPollTimeout;

  /// The time source.
  final DateTime Function() clock;

  /// The source of codes, tokens and the secret.
  final Random random;

  /// Where log lines go.
  final void Function(String line) log;

  @override
  String toString() => 'PerchServeConfig($host:$port)';
}

// ---------------------------------------------------------------------------
// serve.json
// ---------------------------------------------------------------------------

/// What `serve.json` holds: how the laptop's tools reach the control API.
class ServeState {
  /// Creates a state.
  const ServeState({required this.port, required this.secret});

  /// The control port on loopback.
  final int port;

  /// The `X-Perch-Secret` of the control API.
  final String secret;

  // Never the secret.
  @override
  String toString() => 'ServeState(port $port)';
}

/// Reads a `serve.json` written by a running server; null when the file is
/// missing or is not `{"port": 1..65535, "secret": "<non-empty>"}`.
Future<ServeState?> readServeState(String path) async {
  try {
    final file = File(path);
    if (!await file.exists()) return null;
    final json = jsonDecode(await file.readAsString());
    if (json is! Map) return null;
    final port = json['port'];
    final secret = json['secret'];
    if (port is! int || port < 1 || port > 65535) return null;
    if (secret is! String || secret.isEmpty) return null;
    return ServeState(port: port, secret: secret);
  } on FormatException {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// `<home>/.perch/serve.json`: `HOME`, or `USERPROFILE` on Windows (any
/// case there). Throws [ServeException] naming the variable when it is not
/// set.
String serveStatePath({
  required Map<String, String> environment,
  required String operatingSystem,
}) {
  final name = operatingSystem == 'windows' ? 'USERPROFILE' : 'HOME';
  final home = envValue(environment, name, operatingSystem: operatingSystem);
  if (home == null) {
    throw ServeException(
      'Could not find your home directory: $name is not set.',
    );
  }
  return '$home/.perch/serve.json';
}

/// `<home>/.perch/serve-devices.json`, the phones `perch serve` remembers:
/// `HOME`, or `USERPROFILE` on Windows (any case there). Throws
/// [ServeException] naming the variable when it is not set.
String serveDevicesPath({
  required Map<String, String> environment,
  required String operatingSystem,
}) {
  final state = serveStatePath(
    environment: environment,
    operatingSystem: operatingSystem,
  );
  return '${state.substring(0, state.length - 'serve.json'.length)}'
      'serve-devices.json';
}

// ---------------------------------------------------------------------------
// The address
// ---------------------------------------------------------------------------

/// A network interface of the laptop: its name and addresses.
class LanInterface {
  /// Creates an interface description.
  const LanInterface({required this.name, required this.addresses});

  /// The interface name (`en0`, `wlan0`, `Wi-Fi`, ...).
  final String name;

  /// Its addresses, as text (IPv6 ones are ignored).
  final List<String> addresses;

  @override
  String toString() => 'LanInterface($name, $addresses)';
}

// Virtual, container and VPN interfaces: their addresses are not on the LAN
// the phone is on. `lo` alone (with digits) only, so a Windows "Local Area
// Connection" is kept.
final RegExp _virtualInterface = RegExp(
  r'^(lo\d*$|docker|br-|veth|virbr|vboxnet|vmnet|utun|tun|tap|wg|tailscale|zt'
  r'|vethernet|loopback|isatap)',
  caseSensitive: false,
);

bool _isPrivate(List<int> b) =>
    b[0] == 10 ||
    (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
    (b[0] == 192 && b[1] == 168);

/// The address devices should use: the first IPv4 address that is not
/// loopback, not link-local and not on a virtual or VPN interface, private
/// ranges before others, input order otherwise. Null when none is left.
String? chooseLanAddress(List<LanInterface> interfaces) {
  String? public;
  for (final nic in interfaces) {
    if (_virtualInterface.hasMatch(nic.name)) continue;
    for (final text in nic.addresses) {
      final address = InternetAddress.tryParse(text);
      if (address == null || address.type != InternetAddressType.IPv4) {
        continue;
      }
      final b = address.rawAddress;
      if (b[0] == 127 || (b[0] == 169 && b[1] == 254)) continue;
      if (_isPrivate(b)) return address.address;
      public ??= address.address;
    }
  }
  return public;
}

/// The host `perch serve` uses: [override] (trimmed) when given, without
/// looking at the interfaces; else [chooseLanAddress] of [interfaces].
///
/// Throws [ArgumentError] for an override that is empty, `0.0.0.0` or `::`
/// (it ends up in the links and the QR code, so it must be a concrete
/// address), and [ServeException] when there is no address to use.
Future<String> resolveServeHost({
  String? override,
  required Future<List<LanInterface>> Function() interfaces,
}) async {
  if (override != null) {
    final host = override.trim();
    if (host.isEmpty || host == '0.0.0.0' || host == '::' || host == '[::]') {
      throw ArgumentError.value(
        override,
        'host',
        'must be an address devices can reach, not a wildcard',
      );
    }
    return host;
  }
  final chosen = chooseLanAddress(await interfaces());
  if (chosen == null) {
    throw const ServeException(
      'Could not find a LAN address for this computer. Connect to the same '
      'Wi-Fi as the phone, or pass --host <address>.',
    );
  }
  return chosen;
}

/// The network interfaces of this computer, for [resolveServeHost].
Future<List<LanInterface>> systemLanInterfaces() async => <LanInterface>[
      for (final nic in await NetworkInterface.list(
        includeLoopback: true,
        includeLinkLocal: true,
      ))
        LanInterface(
          name: nic.name,
          addresses: <String>[for (final a in nic.addresses) a.address],
        ),
    ];

// ---------------------------------------------------------------------------
// The server
// ---------------------------------------------------------------------------

/// The largest request body accepted (pairing, status, publish).
const int _maxBody = 64 * 1024;

/// Before a 413, the rest of an over-long body is read and dropped, up to
/// this many bytes in all and for at most [_drainTimeout]: on Windows,
/// closing a socket with unread data sends a reset, and the client never sees
/// the answer. Never unbounded.
const int _maxDrain = 1024 * 1024;
const Duration _drainTimeout = Duration(seconds: 3);

/// What [PerchServer.pairedDevices] tells about a paired device (never its
/// token).
class PairedDevice {
  /// Creates a snapshot.
  const PairedDevice({
    required this.info,
    this.status,
    required this.lastSeen,
    this.appId,
    this.id = '',
    this.pairedHost,
  });

  /// The id of its entry in the devices file (from its token, but not the
  /// token): tells two phones of one model apart.
  final String id;

  /// The host it paired with (the `Host` of its pairing request), if known.
  final String? pairedHost;

  /// The device, as it described itself when it paired (its
  /// `shellVersionName` as its latest request said).
  final DeviceInfo info;

  /// The app it talks from (`X-Perch-App`), once known.
  final String? appId;

  /// The latest status it reported, if any.
  final DeviceStatus? status;

  /// When it last made a request (by the server's clock).
  final DateTime lastSeen;

  @override
  String toString() => 'PairedDevice(${info.model})';
}

/// A pairing code that was used: by which attempt, what it was answered, and
/// when (the replay window counts from then).
class _UsedCode {
  _UsedCode(this.code, this.attemptId, this.response, this.usedAt);

  final String code;
  final String attemptId;
  final PairResponse response;
  final DateTime usedAt;
}

/// A paired device.
class _Device {
  _Device({
    required this.id,
    required this.tokenSha256,
    required this.info,
    required this.pairedAt,
    required this.lastSeen,
  });

  /// A device paired now with [token]: only the token's hash is kept. [id]
  /// is the file id of the device it replaces (the same phone pairing again).
  factory _Device.paired(String token, DeviceInfo info, DateTime now,
      {String? id}) {
    final hash = sha256Hex(utf8.encode(token));
    return _Device(
      // From the token, but not its hash: unique, and gives nothing away.
      id: id ??
          sha256Hex(utf8.encode('perch-device-id:$token')).substring(0, 16),
      tokenSha256: hash,
      info: info,
      pairedAt: now,
      lastSeen: now,
    );
  }

  final String id;

  /// SHA-256 (lower-case hex) of the device's bearer token.
  final String tokenSha256;

  /// What it said when it paired; the `shellVersionName` follows its
  /// latest requests (`X-Perch-Shell`).
  DeviceInfo info;

  /// The app it talks from (`X-Perch-App`), once known.
  String? appId;

  /// The host of its pairing request (no port), if known.
  String? pairedHost;
  final DateTime pairedAt;
  DateTime lastSeen;
  DeviceStatus? status;

  /// Session long polls of this device the server is holding right now.
  int heldPolls = 0;

  /// When the device was last in touch: now while a poll of it is held.
  DateTime seenAt(DateTime now) => heldPolls > 0 ? now : lastSeen;

  /// Orders statuses by arrival (the clock may not move between two).
  int statusSeq = 0;

  /// What the device said about itself, without its private `installId`.
  Map<String, Object?> get infoJson => <String, Object?>{
        'model': info.model,
        'androidSdk': info.androidSdk,
        'shellVersionName': info.shellVersionName,
      };
}

/// A published session: the manifest and the bytes it names, by SHA-256.
final RegExp _hostName = RegExp(r'^[A-Za-z0-9.-]{1,253}$');

/// [host] when it may be kept as the host a phone paired with: a host name
/// or IPv4 address (`^[A-Za-z0-9.-]{1,253}$`) or a bracketed IPv6 literal
/// (`[fd00::1]`; a bare IPv6 address is bracketed); else null. It is printed
/// in a warning, so nothing else is kept.
String? safePairedHost(String? host) {
  if (host == null) return null;
  if (_hostName.hasMatch(host)) return host;
  final bracketed = host.startsWith('[') && host.endsWith(']');
  final inner = bracketed ? host.substring(1, host.length - 1) : host;
  if (!inner.contains(':')) return null;
  final address = InternetAddress.tryParse(inner);
  if (address == null || address.type != InternetAddressType.IPv6) return null;
  return '[$inner]';
}

/// A project app the landing page offers next to the generic shell.
class _OfferedApp {
  _OfferedApp(this.appId, this.projectName);

  final String appId;
  final String projectName;
}

class _Session {
  _Session(this.manifest, this.files);

  final SessionManifest manifest;
  final Map<String, Uint8List> files;
}

/// A signal that waiters can await, fired (and renewed) on each event.
class _Signal {
  Completer<void> _next = Completer<void>();

  Future<void> get next => _next.future;

  void fire() {
    final fired = _next;
    _next = Completer<void>();
    fired.complete();
  }
}

/// `perch serve`: pairing, the session and the files for devices on
/// [PerchServeConfig.host], and the control API on loopback.
class PerchServer {
  /// Creates a server; nothing is opened until [start].
  PerchServer(this._config);

  final PerchServeConfig _config;

  bool _started = false;
  bool _closed = false;
  HttpServer? _main;
  HttpServer? _control;
  String? _secret;

  String? _code;
  DateTime _codeIssued = DateTime.utc(0);
  int _wrongTries = 0;

  /// Locks since the last successful pairing, and the end of the cooldown.
  int _lockCount = 0;
  DateTime? _reopensAt;

  /// Whether `maxPairingAttempts` wrong codes locked pairing (until
  /// [issuePairingCode]).
  bool get pairingLocked => _wrongTries >= _config.maxPairingAttempts;

  /// How many times pairing locked since the last successful pairing.
  int get pairingLockCount => _lockCount;

  final List<String> _pairedModels = <String>[];

  /// The model of each successful pairing of this run, in order: a phone
  /// that pairs again (and replaces its entry) is in it again.
  List<String> get pairedModels => List<String>.unmodifiable(_pairedModels);

  /// When the cooldown after the last lock ends; null when there is none or
  /// it is over. Until then every new pairing try is 429, whatever the code.
  DateTime? get pairingReopensAt {
    final at = _reopensAt;
    if (at == null || !_config.clock().isBefore(at)) return null;
    return at;
  }

  /// Counts a lock and starts its cooldown: `pairingLockCooldown` x
  /// 2^(locks - 1), at most `pairingLockCooldownMax`.
  void _lock() {
    _lockCount++;
    final base = _config.pairingLockCooldown;
    final max = _config.pairingLockCooldownMax;
    var cooldown = base;
    for (var i = 1; i < _lockCount && cooldown < max; i++) {
      cooldown *= 2;
    }
    if (cooldown > max) cooldown = max;
    _reopensAt = _config.clock().add(cooldown);
  }

  final List<_Device> _devices = <_Device>[];

  /// The codes used in the last pairReplayWindow, for answers that were lost.
  final List<_UsedCode> _usedCodes = <_UsedCode>[];
  int _statusSeq = 0;

  _Session? _session;

  /// The project app the landing page offers: the latest `POST /control/app`
  /// or project publish with an app id; a generic publish withdraws it.
  _OfferedApp? _offeredApp;
  int _rev = 0;

  final _Signal _published = _Signal();
  final _Signal _statused = _Signal();
  final Completer<void> _closing = Completer<void>();

  /// The address devices reach (as configured).
  String get host => _config.host;

  /// The device port.
  int get port => _started_(_main).port;

  /// The control port on loopback.
  int get controlPort => _started_(_control).port;

  /// The address the device listener is bound to.
  InternetAddress get address => _started_(_main).address;

  /// The address the control listener is bound to (always loopback).
  InternetAddress get controlAddress => _started_(_control).address;

  /// The `X-Perch-Secret` of the control API.
  String get controlSecret => _started_(_secret);

  /// The pairing code devices can use now.
  String get currentPairingCode => _started_(_code);

  /// The landing page of the current code (for the QR code).
  String get landingUrl =>
      protocol.landingUrl(host: host, port: port, code: currentPairingCode);

  /// The `perch://connect` link of the current code.
  String get connectLink =>
      protocol.connectLink(host: host, port: port, code: currentPairingCode);

  /// The paired devices, in pairing order, with their latest status: a
  /// snapshot, without their tokens.
  List<PairedDevice> get pairedDevices {
    _started_(_main);
    return List<PairedDevice>.unmodifiable(<PairedDevice>[
      for (final device in _devices)
        PairedDevice(
          appId: device.appId,
          id: device.id,
          pairedHost: device.pairedHost,
          info: device.info,
          status: device.status,
          lastSeen: device.seenAt(_config.clock()),
        ),
    ]);
  }

  /// The revision of the published session (0: nothing published).
  int get rev {
    _started_(_main);
    return _rev;
  }

  T _started_<T>(T? value) {
    if (!_started || value == null) {
      throw StateError('The server has not been started.');
    }
    return value;
  }

  /// Replaces the pairing code with a fresh one, valid for the pairing ttl
  /// from now, with a clean count of wrong tries (this also unlocks a locked
  /// server). Returns it.
  String issuePairingCode() {
    _started_(_main);
    _code = generatePairingCode(_config.random);
    _codeIssued = _config.clock();
    _wrongTries = 0;
    return _code!;
  }

  /// Opens both listeners, makes the first code and the control secret, and
  /// writes the state file. Throws [ServeException] when a port can't be
  /// bound (a port in use says so) and [StateError] when called twice.
  Future<void> start() async {
    if (_started) throw StateError('The server was already started.');
    _started = true;

    final address = await _bindAddress(_config.host);
    try {
      _main = await HttpServer.bind(address, _config.port);
    } on SocketException catch (e) {
      throw _bindError(e, _config.host, _config.port, '--port');
    }
    try {
      _control = await HttpServer.bind(
          InternetAddress.loopbackIPv4, _config.controlPort);
    } on SocketException catch (e) {
      await _main?.close(force: true);
      throw _bindError(e, '127.0.0.1', _config.controlPort, '--control-port');
    }

    _secret = generateToken(_config.random);
    issuePairingCode();
    // The phones of earlier runs (only once the ports are ours).
    await _loadDevices();

    final stateFile = _config.stateFile;
    if (stateFile != null) {
      try {
        await _writeStateFile(stateFile, controlPort, controlSecret);
      } on FileSystemException catch (e) {
        await _main?.close(force: true);
        await _control?.close(force: true);
        throw ServeException(
          'Could not write $stateFile: ${e.osError?.message ?? e.message}.',
        );
      }
    }

    _main!.listen(_guard(_handleDevice));
    _control!.listen(_guard(_handleControl));
    _config.log(
      'Serving devices on http://$host:$port '
      '(control on 127.0.0.1:$controlPort)',
    );
  }

  /// Closes both listeners (ending any waiting request) and removes the state
  /// file. Idempotent; fine after a failed [start].
  Future<void> close() async {
    if (!_started || _closed) return;
    _closed = true;
    // A phone held in a poll is in touch until now: say so before closing the
    // listeners ends its poll.
    final now = _config.clock();
    for (final device in _devices) {
      if (device.heldPolls > 0) device.lastSeen = now;
    }
    if (!_closing.isCompleted) _closing.complete();
    await _main?.close(force: true);
    await _control?.close(force: true);
    // Then, with the ports free, when the phones were last seen, if that
    // moved on since the file was written: a restarted serve knows it.
    if (_devicesFileStale()) await _saveDevices();
    await _devicesWrites;
    final stateFile = _config.stateFile;
    if (stateFile != null && _secret != null) {
      try {
        final file = File(stateFile);
        if (await file.exists()) await file.delete();
      } on FileSystemException {
        // Best effort.
      }
    }
  }

  @override
  String toString() => 'PerchServer(${_config.host}:${_config.port})';

  // -------------------------------------------------------------------------
  // Device listener
  // -------------------------------------------------------------------------

  Future<void> _handleDevice(HttpRequest request) async {
    final path = request.uri.path;
    // The phone's client never sends an Origin; a browser does, for a web
    // page that POSTs to the LAN address. Refused before anything else: not
    // a try, nothing recorded, no CORS headers.
    if ((path == '/v1' || path.startsWith('/v1/')) &&
        request.headers.value('origin') != null) {
      return _error(request, HttpStatus.forbidden, 'forbidden_origin');
    }
    if (path == '/v1/pair') return _pair(request);
    if (path == '/c' || path.startsWith('/c/')) return _landing(request);
    if (path == '/v1' || path.startsWith('/v1/')) {
      final device = _authorize(request);
      if (device == null) return;
      device.lastSeen = _config.clock();
      // What the phone runs now (it may have been reinstalled since it
      // paired).
      await _noteIdentity(request, device);
      if (path == '/v1/session') {
        if (!_method(request, 'GET')) return;
        return _sessionRequest(request, device);
      }
      if (path == '/v1/status') {
        if (!_method(request, 'POST')) return;
        return _statusRequest(request, device);
      }
      final file = RegExp(r'^/v1/files/([^/]*)$').firstMatch(path);
      if (file != null) {
        if (!_method(request, 'GET')) return;
        return _fileRequest(request, file[1]!);
      }
    }
    return _error(request, HttpStatus.notFound, 'not_found');
  }

  /// The device a request's bearer token belongs to; null after answering
  /// 401 (no or a malformed header) or 403 (not a token of this server).
  _Device? _authorize(HttpRequest request) {
    String? header;
    try {
      header = request.headers.value(HttpHeaders.authorizationHeader);
    } on HttpException {
      header = null;
    }
    final match =
        header == null ? null : RegExp(r'^(\S+) +(\S+)$').firstMatch(header);
    final token = match?[2];
    if (match == null ||
        match[1]!.toLowerCase() != 'bearer' ||
        token == null ||
        !isWellFormedToken(token)) {
      request.response.headers.set(HttpHeaders.wwwAuthenticateHeader, 'Bearer');
      _error(request, HttpStatus.unauthorized, 'unauthorized');
      return null;
    }
    // Devices keep only the hash of their token (also those read from the
    // devices file): compare hashes, without stopping at a difference.
    final presented = sha256Hex(utf8.encode(token));
    _Device? found;
    for (final device in _devices) {
      if (tokensEqual(device.tokenSha256, presented)) found = device;
    }
    if (found == null) {
      _config.log('Refused a request with a token this server did not issue');
      _error(request, HttpStatus.forbidden, 'forbidden');
    }
    return found;
  }

  Future<void> _pair(HttpRequest request) async {
    if (!_method(request, 'POST')) return;
    // Browsers can send a "simple" cross-origin POST (text/plain, forms)
    // without a preflight; only JSON pairs. Not a try, nothing read.
    final contentType = request.headers.value(HttpHeaders.contentTypeHeader);
    final mime = contentType?.split(';').first.trim().toLowerCase();
    if (mime != 'application/json') {
      return _error(
          request,
          HttpStatus.unsupportedMediaType,
          'unsupported_media_type',
          'Pairing needs Content-Type: application/json.');
    }
    final json = await _readJson(request);
    if (json == null) return;
    final PairRequest pair;
    try {
      pair = PairRequest.fromJson(json.value);
    } on ProtocolException catch (e) {
      return _error(request, HttpStatus.badRequest, 'bad_request', e.message);
    }

    // A try whose answer was lost: the same attempt asks again with the code
    // it used, and gets the same answer. Before the lockout and expiry checks
    // (it is not a new try); nothing is counted, logged or rotated.
    final code = parsePairingCode(pair.code);
    final replay = code == null ? null : _replayOf(code, pair.attemptId);
    if (replay != null) {
      return _json(request, HttpStatus.ok, replay.toJson());
    }

    // The cooldown after a lock: refused whatever the code (a fresh one too),
    // not a try. Checked before the code's expiry.
    final reopensAt = pairingReopensAt;
    if (reopensAt != null) {
      final left = reopensAt.difference(_config.clock());
      request.response.headers.set(
        HttpHeaders.retryAfterHeader,
        '${(left.inMilliseconds + 999) ~/ 1000}',
      );
      return _error(request, HttpStatus.tooManyRequests, 'locked',
          'Too many wrong codes; try again in ${formatCooldown(left)}.');
    }
    final max = _config.maxPairingAttempts;
    if (_wrongTries >= max) {
      return _error(request, HttpStatus.tooManyRequests, 'locked',
          'Too many wrong codes; show a new code with perch.');
    }
    if (_expired) {
      return _error(request, HttpStatus.gone, 'expired',
          'The code expired; show a new code with perch.');
    }
    if (code == null || !tokensEqual(code, _code!)) {
      _wrongTries++;
      if (_wrongTries >= max) _lock();
      _config.log(
        _wrongTries >= max
            ? 'Wrong pairing code ($_wrongTries of $max); pairing is locked '
                'until a new code is issued'
            : 'Wrong pairing code ($_wrongTries of $max)',
      );
      return _error(request, HttpStatus.forbidden, 'wrong_code');
    }
    // The address the phone reached this computer on (the Host of its
    // request, no port): a serve started on another one says so.
    final pairedHost =
        safePairedHost(request.headers.host ?? request.requestedUri.host);
    // A pairing ends the escalation.
    _lockCount = 0;
    _reopensAt = null;

    final token = generateToken(_config.random);
    final now = _config.clock();
    // The same phone pairing again (its installId): it replaces its entry,
    // keeping its place and id; the old token dies with it.
    final installId = pair.device.installId;
    final same = installId == null
        ? -1
        : _devices.indexWhere((d) => d.info.installId == installId);
    if (same < 0) {
      _devices.add(
          _Device.paired(token, pair.device, now)..pairedHost = pairedHost);
    } else {
      _devices[same] =
          _Device.paired(token, pair.device, now, id: _devices[same].id)
            ..pairedHost = pairedHost;
    }
    _pairedModels.add(pair.device.model);
    final response = PairResponse(token: token, serverName: _config.serverName);
    _usedCodes.add(_UsedCode(code, pair.attemptId, response, now));
    issuePairingCode();
    _config.log(
      'Paired ${sanitizeForTerminal(pair.device.model)} '
      '(Android SDK ${pair.device.androidSdk})',
    );
    // Remembered before the phone gets its token, so a restart right after
    // still knows it.
    await _saveDevices();
    return _json(request, HttpStatus.ok, response.toJson());
  }

  // -------------------------------------------------------------------------
  // The devices file
  // -------------------------------------------------------------------------

  // Writes run one at a time, each with the whole current list.
  Future<void> _devicesWrites = Future<void>.value();

  /// The `lastSeen` of each device (by id) as last written; null before the
  /// first write.
  final Map<String, String> _writtenSeen = <String, String>{};

  Map<String, String> _seenNow(DateTime now) => <String, String>{
        for (final d in _devices) d.id: d.seenAt(now).toUtc().toIso8601String(),
      };

  /// Whether a device's `lastSeen` (or the list) differs from the file's.
  bool _devicesFileStale() {
    if (_config.devicesFile == null || _devices.isEmpty) return false;
    final now = _seenNow(_config.clock());
    if (now.length != _writtenSeen.length) return true;
    for (final entry in now.entries) {
      if (_writtenSeen[entry.key] != entry.value) return true;
    }
    return false;
  }

  int _tempFiles = 0;

  /// Writes the devices file (when there is one); a failure is logged, the
  /// pairing still stands for this run.
  Future<void> _saveDevices() {
    final path = _config.devicesFile;
    if (path == null) return Future<void>.value();
    return _devicesWrites = _devicesWrites.then((_) async {
      final now = _config.clock();
      _writtenSeen
        ..clear()
        ..addAll(_seenNow(now));
      final json = <String, Object?>{
        'devices': <Object?>[
          for (final d in _devices)
            <String, Object?>{
              'id': d.id,
              ...d.infoJson,
              if (d.info.installId != null) 'installId': d.info.installId,
              if (d.appId != null) 'appId': d.appId,
              if (safePairedHost(d.pairedHost) != null)
                'pairedHost': d.pairedHost,
              'tokenSha256': d.tokenSha256,
              'pairedAt': d.pairedAt.toUtc().toIso8601String(),
              'lastSeen': d.seenAt(now).toUtc().toIso8601String(),
            },
        ],
      };
      try {
        await _writePrivate(
          path,
          '${const JsonEncoder.withIndent('  ').convert(json)}\n',
          tempSuffix: '${_tempFiles++}',
        );
      } on FileSystemException catch (e) {
        _config.log('Could not save the paired phones to $path: '
            '${e.osError?.message ?? e.message}');
      }
    });
  }

  /// Reads the devices file into [_devices]. Missing: none, silently.
  /// Unreadable: none, with a warning naming it. Bad entries are skipped
  /// (with a warning), the good ones kept. Never throws.
  Future<void> _loadDevices() async {
    final path = _config.devicesFile;
    if (path == null) return;
    void warn(String what) => _config.log(
        'Ignoring $what in $path; phones not remembered there pair again.');

    final type = await FileSystemEntity.type(path);
    if (type == FileSystemEntityType.notFound) return;
    if (type != FileSystemEntityType.file) {
      return warn('something that is not a file');
    }
    final Object? json;
    try {
      final text = await File(path).readAsString();
      if (text.trim().isEmpty) return warn('an empty file');
      json = jsonDecode(text);
    } on FileSystemException {
      return warn('a file that cannot be read');
    } on FormatException {
      return warn('a file that is not JSON');
    }
    if (json is! Map) return warn('a file that is not a JSON object');
    if (!json.containsKey('devices')) return;
    final list = json['devices'];
    if (list is! List) return warn('a file whose "devices" is not a list');

    final ids = <String>{};
    final hashes = <String>{};
    final installIds = <String>{};
    var skipped = 0;
    for (final entry in list) {
      final device = _deviceOf(entry);
      final installId = device?.info.installId;
      if (device == null ||
          !ids.add(device.id) ||
          !hashes.add(device.tokenSha256) ||
          (installId != null && !installIds.add(installId))) {
        skipped++;
        continue;
      }
      _devices.add(device);
    }
    if (skipped > 0) {
      warn('$skipped unusable ${skipped == 1 ? 'entry' : 'entries'}');
    }
    // What the file says now: stopping rewrites it only when that moved on.
    _writtenSeen
      ..clear()
      ..addAll(_seenNow(_config.clock()));
  }

  /// One entry of the devices file, or null when it is not valid.
  static _Device? _deviceOf(Object? entry) {
    if (entry is! Map) return null;
    final id = entry['id'];
    final model = entry['model'];
    final sdk = entry['androidSdk'];
    final shell = entry['shellVersionName'];
    final hash = entry['tokenSha256'];
    final pairedAt = entry['pairedAt'];
    final lastSeen = entry['lastSeen'];
    final installId = entry['installId'];
    final appId = entry['appId'];
    final pairedHost = entry['pairedHost'];
    if (appId != null && (appId is! String || !isValidAppId(appId))) {
      return null;
    }
    if (installId != null &&
        (installId is! String || !isValidInstallId(installId))) {
      return null;
    }
    if (id is! String || id.isEmpty) return null;
    if (model is! String || model.isEmpty) return null;
    if (sdk is! int || sdk < 1) return null;
    if (shell is! String || shell.isEmpty) return null;
    if (hash is! String || !isSha256Hex(hash)) return null;
    if (pairedAt is! String || lastSeen is! String) return null;
    final paired = DateTime.tryParse(pairedAt);
    final seen = DateTime.tryParse(lastSeen);
    if (paired == null || seen == null) return null;
    return _Device(
      id: id,
      tokenSha256: hash,
      info: DeviceInfo(
        model: model,
        androidSdk: sdk,
        shellVersionName: shell,
        installId: installId as String?,
      ),
      pairedAt: paired,
      lastSeen: seen,
    )
      ..appId = appId as String?
      ..pairedHost = pairedHost is String ? safePairedHost(pairedHost) : null;
  }

  /// Takes a valid `X-Perch-Shell` / `X-Perch-App` of an authorized request
  /// as what [device] runs now. A changed build clears its status (before the
  /// request is handled, so a status sent with it is kept); the devices file
  /// is written only when something changed. Invalid values are ignored.
  Future<void> _noteIdentity(HttpRequest request, _Device device) async {
    String? header(String name) {
      try {
        return request.headers.value(name);
      } on HttpException {
        return null; // repeated: ignored
      }
    }

    final shell = header('x-perch-shell');
    final app = header('x-perch-app');
    var changed = false;
    if (shell != null &&
        isValidShellVersionHeader(shell) &&
        shell != device.info.shellVersionName) {
      final info = device.info;
      device.info = DeviceInfo(
        model: info.model,
        androidSdk: info.androidSdk,
        shellVersionName: shell,
        installId: info.installId,
      );
      device.status = null;
      changed = true;
    }
    if (app != null && isValidAppId(app) && app != device.appId) {
      device.appId = app;
      changed = true;
    }
    if (changed) await _saveDevices();
  }

  /// The answer an earlier pairing with [code] by [attemptId] got, if it was
  /// within the replay window; null otherwise. Old records are dropped.
  PairResponse? _replayOf(String code, String attemptId) {
    final now = _config.clock();
    _usedCodes.removeWhere(
      (u) => now.difference(u.usedAt) > _config.pairReplayWindow,
    );
    for (final used in _usedCodes) {
      if (tokensEqual(used.code, code) &&
          tokensEqual(used.attemptId, attemptId)) {
        return used.response;
      }
    }
    return null;
  }

  bool get _expired =>
      _config.clock().difference(_codeIssued) > _config.pairingTtl;

  Future<void> _landing(HttpRequest request) async {
    final match = RegExp(r'^/c/([^/]+)$').firstMatch(request.uri.path);
    if (match == null) {
      return _error(request, HttpStatus.notFound, 'not_found');
    }
    if (!_method(request, 'GET')) return;
    final code = parsePairingCode(match[1]!);
    if (code == null || !tokensEqual(code, _code!)) {
      return _error(request, HttpStatus.notFound, 'not_found');
    }
    if (_expired) {
      return _error(request, HttpStatus.gone, 'expired');
    }
    String intentFor(String package) =>
        'intent://connect?host=$host&port=$port&code=$code'
        '#Intent;scheme=perch;package=$package;end';
    final intent = intentFor('dev.perch.shell');
    // The project app perch serve offers (its own pairing), if any.
    final app = _offeredApp;
    final appButton = app == null
        ? ''
        : '<p><a class="button" href="${intentFor(app.appId)}">'
            'Open ${_htmlEscape(app.projectName)}</a></p>\n';
    final shown = formatPairingCode(code);
    final page = '''
<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Connect to Perch</title>
<style>
body{font-family:system-ui,sans-serif;margin:2rem;text-align:center}
a.button{display:inline-block;padding:1rem 2rem;background:#1a3a8f;color:#fff;
border-radius:.5rem;text-decoration:none;font-size:1.2rem}
.code{font-size:2rem;letter-spacing:.2rem;font-weight:bold}
</style>
</head>
<body>
<h1>Connect to ${_htmlEscape(_config.serverName)}</h1>
$appButton<p><a class="button" href="$intent">Open in Perch</a></p>
<p>Or enter this code in Perch:</p>
<p class="code">$shown</p>
</body>
</html>
''';
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.html;
    await _send(request, utf8.encode(page));
  }

  Future<void> _sessionRequest(HttpRequest request, _Device device) async {
    final since = _sinceParameter(request, required: false);
    if (since == null) return;
    // `wait=<s>`: hold this poll at most s seconds (never longer than the
    // long poll timeout); a phone with a status still to send asks for a
    // short one. Older phones send none.
    final waitText = request.uri.queryParameters['wait'];
    Duration? hold;
    if (waitText != null) {
      if (!RegExp(r'^[0-9]{1,6}$').hasMatch(waitText)) {
        return _error(request, HttpStatus.badRequest, 'bad_request',
            '"wait" must be a non-negative integer (seconds).');
      }
      hold = Duration(seconds: int.parse(waitText));
    }
    bool ready() => _session != null && _rev != since;
    if (!ready() && hold != Duration.zero) {
      // A phone parked in this poll is in touch the whole time: it counts as
      // seen now while held, and as seen when the poll ends.
      device.heldPolls++;
      try {
        await _waitFor(ready, () => _published.next, limit: hold);
      } finally {
        device.heldPolls--;
        device.lastSeen = _config.clock();
      }
    }
    final session = _session;
    if (session == null || _rev == since || _closed) {
      return _empty(request, HttpStatus.noContent);
    }
    return _json(request, HttpStatus.ok, session.manifest.toJson());
  }

  Future<void> _fileRequest(HttpRequest request, String name) async {
    if (!isSha256Hex(name)) {
      return _error(request, HttpStatus.badRequest, 'bad_request',
          'A file is named by its SHA-256 in 64 lowercase hex digits.');
    }
    final bytes = _session?.files[name];
    if (bytes == null) {
      return _error(request, HttpStatus.notFound, 'not_found');
    }
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.binary
      ..contentLength = bytes.length;
    await _send(request, bytes);
  }

  Future<void> _statusRequest(HttpRequest request, _Device device) async {
    final json = await _readJson(request);
    if (json == null) return;
    final DeviceStatus status;
    try {
      status = DeviceStatus.fromJson(json.value);
    } on ProtocolException catch (e) {
      return _error(request, HttpStatus.badRequest, 'bad_request', e.message);
    }
    final previous = device.status;
    device
      ..status = status
      ..statusSeq = ++_statusSeq;
    if (previous?.state != status.state || previous?.rev != status.rev) {
      _config.log(
        '${sanitizeForTerminal(device.info.model)}: ${status.state.name} '
        '(rev ${status.rev})',
      );
    }
    _statused.fire();
    return _empty(request, HttpStatus.noContent);
  }

  // -------------------------------------------------------------------------
  // Control listener
  // -------------------------------------------------------------------------

  Future<void> _handleControl(HttpRequest request) async {
    final path = request.uri.path;
    const routes = <String, String>{
      '/control/publish': 'POST',
      '/control/devices': 'GET',
      '/control/status': 'GET',
      '/control/session': 'GET',
      '/control/app': 'POST',
    };
    final method = routes[path];
    if (method == null) {
      return _error(request, HttpStatus.notFound, 'not_found');
    }
    String? presented;
    try {
      presented = request.headers.value('x-perch-secret');
    } on HttpException {
      presented = null;
    }
    if (presented == null || presented.isEmpty) {
      return _error(request, HttpStatus.unauthorized, 'unauthorized');
    }
    if (!tokensEqual(presented, _secret!)) {
      _config.log('Refused a control request with a wrong secret');
      return _error(request, HttpStatus.forbidden, 'forbidden');
    }
    if (!_method(request, method)) return;
    switch (path) {
      case '/control/publish':
        return _publish(request);
      case '/control/devices':
        return _devicesRequest(request);
      case '/control/session':
        // The current revision, at once (0: nothing published yet), and
        // which build a phone needs to run it.
        final manifest = _session?.manifest;
        return _json(request, HttpStatus.ok, <String, Object?>{
          'rev': _rev,
          if (manifest != null) ...<String, Object?>{
            'engineRev': manifest.engineRev,
            'shellKey': manifest.shellKey,
            'shellKind': manifest.shellKind,
            if (manifest.appId != null) 'appId': manifest.appId,
          },
        });
      case '/control/app':
        return _registerApp(request);
      default:
        return _controlStatus(request);
    }
  }

  Future<void> _publish(HttpRequest request) async {
    final json = await _readJson(request);
    if (json == null) return;
    final body = json.value;
    if (body is! Map) {
      return _error(request, HttpStatus.badRequest, 'bad_request',
          'The body must be a JSON object.');
    }
    String? field(String name) {
      final value = body[name];
      return value is String && value.isNotEmpty ? value : null;
    }

    Future<void> refuse(String message) =>
        _error(request, HttpStatus.badRequest, 'bad_request', message);

    final values = <String, String>{};
    for (final name in const <String>[
      'projectId',
      'projectName',
      'engineRev',
      'shellKey',
      'kernelPath',
      'assetsDir',
    ]) {
      final value = field(name);
      if (value == null) return refuse('"$name" must be a non-empty string.');
      values[name] = value;
    }
    final projectId = values['projectId']!;
    if (!isSafeProjectId(projectId)) {
      return refuse('"projectId" is not a safe id: ${jsonEncode(projectId)}.');
    }
    // The generic shell the project needs: a phone checks it before it runs
    // the project (another shell has other native plugins).
    final shellKey = values['shellKey']!;
    if (!isValidShellKey(shellKey)) {
      return refuse('"shellKey" must be 8 lower-case hex characters.');
    }
    // A project shell (`project`) or the generic shell (`generic`, the
    // default); the flavor and the app id only come with a project shell.
    final shellKind = body['shellKind'] ?? kGenericShell;
    if (shellKind != kGenericShell && shellKind != kProjectShell) {
      return refuse('"shellKind" must be "$kGenericShell" or '
          '"$kProjectShell".');
    }
    final flavor = body['flavor'];
    if (flavor != null &&
        (flavor is! String ||
            !isValidFlavor(flavor) ||
            shellKind != kProjectShell)) {
      return refuse('"flavor" must be 1 to 64 characters of A-Z, a-z, 0-9, _ '
          'and -, with a "$kProjectShell" shellKind.');
    }
    final appId = body['appId'];
    if (appId != null &&
        (appId is! String ||
            !isValidAppId(appId) ||
            shellKind != kProjectShell)) {
      return refuse('"appId" must be an Android package name, with a '
          '"$kProjectShell" shellKind.');
    }
    final kernelPath = values['kernelPath']!;
    final assetsDir = values['assetsDir']!;
    if (!isAbsolutePath(kernelPath) ||
        FileSystemEntity.typeSync(kernelPath) != FileSystemEntityType.file) {
      return refuse('"kernelPath" must be an absolute path to a file: '
          '$kernelPath');
    }
    if (!isAbsolutePath(assetsDir) ||
        FileSystemEntity.typeSync(assetsDir) !=
            FileSystemEntityType.directory) {
      return refuse('"assetsDir" must be an absolute path to a directory: '
          '$assetsDir');
    }

    // The snapshot: the bytes as they are now are what gets served.
    final files = <String, Uint8List>{};
    FileDigest digest(Uint8List bytes) {
      final sha = sha256Hex(bytes);
      files[sha] = bytes;
      return FileDigest(sha256: sha, size: bytes.length);
    }

    final FileDigest kernel;
    final assets = <AssetEntry>[];
    String? unsafe;
    try {
      kernel = digest(await File(kernelPath).readAsBytes());
      final root = Directory(assetsDir);
      final found = <String, File>{};
      await for (final entity in root.list(recursive: true)) {
        if (entity is! File) continue;
        final relative = entity.path
            .substring(root.path.length)
            .replaceAll(r'\', '/')
            .replaceFirst(RegExp('^/+'), '');
        if (!isSafeAssetPath(relative)) {
          unsafe = relative;
          break;
        }
        found[relative] = entity;
      }
      if (unsafe == null) {
        for (final path in found.keys.toList()..sort()) {
          final d = digest(await found[path]!.readAsBytes());
          assets.add(AssetEntry(path: path, sha256: d.sha256, size: d.size));
        }
      }
    } on FileSystemException catch (e) {
      return refuse('Could not read ${e.path ?? kernelPath}: '
          '${e.osError?.message ?? e.message} (kernelPath/assetsDir).');
    }
    if (unsafe != null) {
      return refuse('"assetsDir" holds a file whose path can not be '
          'served: ${jsonEncode(unsafe)}.');
    }

    // One step: the new manifest and its revision become current together.
    final base = _config.revBase;
    final rev = base != null
        ? max(_rev, base) + 1
        : max(_rev + 1, _config.clock().millisecondsSinceEpoch);
    _session = _Session(
      SessionManifest(
        rev: rev,
        projectId: projectId,
        projectName: values['projectName']!,
        engineRev: values['engineRev']!,
        shellKey: shellKey,
        shellKind: shellKind as String,
        flavor: flavor as String?,
        appId: appId as String?,
        kernel: kernel,
        assets: List<AssetEntry>.unmodifiable(assets),
      ),
      files,
    );
    _rev = rev;
    // The landing page offers the app of the latest project session; a
    // generic session withdraws it.
    _offeredApp =
        appId == null ? null : _OfferedApp(appId, values['projectName']!);
    _config.log(
      'Published rev $rev: ${values['projectName']} '
      '(kernel ${kernel.size} bytes, ${assets.length} assets)',
    );
    _published.fire();
    return _json(request, HttpStatus.ok, <String, Object?>{'rev': rev});
  }

  /// `POST /control/app` `{appId, projectName}`: the landing page offers that
  /// project app (so it can pair before anything is published for it).
  /// Publishes nothing. In memory only: the next `perch wifi install`
  /// registers it again.
  Future<void> _registerApp(HttpRequest request) async {
    final json = await _readJson(request);
    if (json == null) return;
    final body = json.value;
    if (body is! Map) {
      return _error(request, HttpStatus.badRequest, 'bad_request',
          'The body must be a JSON object.');
    }
    final appId = body['appId'];
    if (appId is! String || !isValidAppId(appId)) {
      return _error(request, HttpStatus.badRequest, 'bad_request',
          '"appId" must be an Android package name (com.example.app).');
    }
    final name = body['projectName'];
    if (name is! String || name.trim().isEmpty) {
      return _error(request, HttpStatus.badRequest, 'bad_request',
          '"projectName" must be a non-empty string.');
    }
    _offeredApp = _OfferedApp(appId, name);
    return _json(request, HttpStatus.ok, <String, Object?>{});
  }

  Future<void> _devicesRequest(HttpRequest request) => _json(
        request,
        HttpStatus.ok,
        <String, Object?>{
          'devices': <Object?>[
            for (final device in _devices)
              <String, Object?>{
                'id': device.id,
                ...device.infoJson,
                if (device.appId != null) 'appId': device.appId,
                'status': device.status?.toJson(),
                'lastSeen':
                    device.seenAt(_config.clock()).toUtc().toIso8601String(),
              },
          ],
        },
      );

  Future<void> _controlStatus(HttpRequest request) async {
    final since = _sinceParameter(request, required: true);
    if (since == null) return;
    _Device? running() {
      _Device? best;
      for (final device in _devices) {
        final status = device.status;
        if (status == null ||
            status.rev < since ||
            status.state != DeviceState.running ||
            status.vmServiceUri == null) {
          continue;
        }
        if (best == null || device.statusSeq > best.statusSeq) best = device;
      }
      return best;
    }

    if (running() == null) {
      await _waitFor(() => running() != null, () => _statused.next);
    }
    final device = running();
    if (device == null || _closed) {
      return _empty(request, HttpStatus.noContent);
    }
    return _json(request, HttpStatus.ok, <String, Object?>{
      'device': device.infoJson,
      'status': device.status!.toJson(),
    });
  }

  // -------------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------------

  /// Waits until [ready] (checked after each [signal]), the long-poll timeout
  /// or [close], whichever comes first.
  Future<void> _waitFor(
    bool Function() ready,
    Future<void> Function() signal, {
    Duration? limit,
  }) async {
    final timeout = limit != null && limit < _config.longPollTimeout
        ? limit
        : _config.longPollTimeout;
    final watch = Stopwatch()..start();
    while (!ready() && !_closed) {
      final left = timeout - watch.elapsed;
      if (left <= Duration.zero) return;
      final done = Completer<void>();
      void finish([Object? _]) {
        if (!done.isCompleted) done.complete();
      }

      final timer = Timer(left, finish);
      unawaited(signal().then(finish));
      unawaited(_closing.future.then(finish));
      await done.future;
      timer.cancel();
    }
  }

  /// The `since` query parameter as a non-negative int; null after answering
  /// 400. When not [required], a missing one is 0.
  int? _sinceParameter(HttpRequest request, {required bool required}) {
    final text = request.uri.queryParameters['since'];
    if (text == null && !required) return 0;
    if (text == null || !RegExp(r'^[0-9]{1,15}$').hasMatch(text)) {
      _error(request, HttpStatus.badRequest, 'bad_request',
          '"since" must be a non-negative integer.');
      return null;
    }
    return int.parse(text);
  }

  /// Whether [request] uses [method]; answers 405 when not.
  bool _method(HttpRequest request, String method) {
    if (request.method == method) return true;
    request.response.headers.set(HttpHeaders.allowHeader, method);
    _error(request, HttpStatus.methodNotAllowed, 'method_not_allowed');
    return false;
  }

  /// The JSON body of [request] (in a box, as it may be null); null after
  /// answering 413 (over 64 KiB) or 400 (not JSON).
  Future<_Box?> _readJson(HttpRequest request) async {
    final builder = BytesBuilder(copy: false);
    var tooLarge = false;
    var received = 0;
    final done = Completer<void>();
    Timer? drainTimer;
    late final StreamSubscription<List<int>> subscription;
    void finish() {
      drainTimer?.cancel();
      if (!done.isCompleted) done.complete();
    }

    void stop() {
      unawaited(subscription.cancel().catchError((Object _) {}));
      finish();
    }

    // Over the limit: keep reading (and dropping) the rest, bounded.
    void startDraining() {
      tooLarge = true;
      builder.clear();
      drainTimer = Timer(_drainTimeout, stop);
    }

    subscription = request.listen(
      (chunk) {
        received += chunk.length;
        if (!tooLarge) {
          builder.add(chunk);
          if (builder.length > _maxBody) startDraining();
        }
        if (tooLarge && received >= _maxDrain) stop();
      },
      onError: (Object error, StackTrace stack) {
        drainTimer?.cancel();
        // While draining an error changes nothing: the answer is 413.
        if (tooLarge) return finish();
        if (!done.isCompleted) done.completeError(error, stack);
      },
      onDone: finish,
      cancelOnError: true,
    );
    if (request.contentLength > _maxBody) startDraining();
    await done.future;
    if (tooLarge) {
      request.response.persistentConnection = false;
      await _error(request, HttpStatus.requestEntityTooLarge, 'too_large',
          'The body is larger than 64 KiB.');
      return null;
    }
    try {
      return _Box(jsonDecode(utf8.decode(builder.takeBytes())));
    } on FormatException {
      await _error(request, HttpStatus.badRequest, 'bad_request',
          'The body is not JSON.');
      return null;
    }
  }

  Future<void> _json(HttpRequest request, int status, Object? body) {
    request.response
      ..statusCode = status
      ..headers.contentType = ContentType.json;
    return _send(request, utf8.encode(jsonEncode(body)));
  }

  Future<void> _error(
    HttpRequest request,
    int status,
    String code, [
    String? message,
  ]) =>
      _json(request, status, <String, Object?>{
        'error': code,
        if (message != null) 'message': message,
      });

  Future<void> _empty(HttpRequest request, int status) {
    request.response.statusCode = status;
    return _send(request, const <int>[]);
  }

  /// Writes [bytes] and closes; a client that went away is harmless.
  Future<void> _send(HttpRequest request, List<int> bytes) async {
    try {
      final response = request.response;
      if (bytes.isNotEmpty) response.add(bytes);
      await response.close();
    } on Object {
      // The client is gone, or the server closed: nothing to answer.
    }
  }

  /// Runs [handle] for each request; an unexpected error answers 500 and
  /// never takes the listener down.
  void Function(HttpRequest) _guard(
    Future<void> Function(HttpRequest) handle,
  ) =>
      (HttpRequest request) {
        handle(request).catchError((Object error) {
          _config.log('Internal error while answering ${request.method} '
              '${request.uri.path}: ${error.runtimeType}');
          return _error(request, HttpStatus.internalServerError, 'internal');
        });
      };
}

/// A JSON value that may be null.
class _Box {
  _Box(this.value);
  final Object? value;
}

String _htmlEscape(String text) => text
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

Future<InternetAddress> _bindAddress(String host) async {
  final literal = InternetAddress.tryParse(host);
  if (literal != null) return literal;
  try {
    final found = await InternetAddress.lookup(host);
    return found.firstWhere(
      (a) => a.type == InternetAddressType.IPv4,
      orElse: () => found.first,
    );
  } on SocketException catch (e) {
    throw ServeException('Could not resolve the host "$host": ${e.message}. '
        'Pass --host <address>.');
  }
}

ServeException _bindError(
  SocketException e,
  String host,
  int port,
  String flag,
) {
  const inUse = <int>{48, 98, 10048};
  final code = e.osError?.errorCode;
  final text = '${e.osError?.message} ${e.message}'.toLowerCase();
  // The last check: the Dart VM's own refusal when this process already
  // listens on that address and port.
  if (code != null && inUse.contains(code) ||
      text.contains('in use') ||
      text.contains('binding multiple times')) {
    return ServeException(
      'Port $port on $host is in use (another perch serve?). Stop the other '
      'process or pass $flag <port>.',
    );
  }
  return ServeException(
    'Could not listen on $host:$port: '
    '${(e.osError?.message ?? e.message).replaceFirst(RegExp(r'\.+$'), '')}. '
    'Pass --host or $flag to choose another.',
  );
}

/// Writes `serve.json` owner-only (see [_writePrivate]).
Future<void> _writeStateFile(String path, int port, String secret) =>
    _writePrivate(
      path,
      '${jsonEncode(<String, Object?>{'port': port, 'secret': secret})}\n',
    );

/// Writes [text] to [path] owner-only (0600 on POSIX), atomically: into a
/// temp file beside it, made private before anything is written, then renamed
/// over the target. No temp file stays, also after a failure.
Future<void> _writePrivate(
  String path,
  String text, {
  String tempSuffix = '',
}) async {
  final file = File(path);
  await file.parent.create(recursive: true);
  final temp = File('$path.$pid$tempSuffix.tmp');
  try {
    await temp.writeAsString('');
    if (!Platform.isWindows) {
      final chmod = await Process.run('chmod', <String>['600', temp.path]);
      if (chmod.exitCode != 0) {
        throw FileSystemException('could not make it private', temp.path);
      }
    }
    await temp.writeAsString(text, flush: true);
    await temp.rename(path);
  } finally {
    if (await temp.exists()) await temp.delete();
  }
}
