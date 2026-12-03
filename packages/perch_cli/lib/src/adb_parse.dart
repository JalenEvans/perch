import 'dart:convert';

/// What `adb version` reports.
class AdbVersionInfo {
  /// Creates the info.
  const AdbVersionInfo({
    required this.bridgeVersion,
    this.toolsVersion,
    this.installedAs,
  });

  /// `Android Debug Bridge version <it>`, e.g. `1.0.41`.
  final String bridgeVersion;

  /// `Version <it>`, the platform-tools version, e.g. `37.0.1-15733141`.
  final String? toolsVersion;

  /// `Installed as <it>`, the adb binary.
  final String? installedAs;
}

final RegExp _bridge = RegExp(r'^Android Debug Bridge version (\S+)\s*$');
final RegExp _tools = RegExp(r'^Version (\S+)\s*$');
final RegExp _installed = RegExp(r'^Installed as (.+?)\s*$');

/// Parses `adb version` [output] (any line endings, daemon noise before
/// it), or returns null when it isn't adb's version output.
AdbVersionInfo? parseAdbVersion(String output) {
  String? bridge;
  String? tools;
  String? installed;
  for (final line in const LineSplitter().convert(output)) {
    final b = _bridge.firstMatch(line);
    if (b != null && bridge == null) {
      bridge = b[1];
      continue;
    }
    if (bridge == null) continue;
    tools ??= _tools.firstMatch(line)?[1];
    installed ??= _installed.firstMatch(line)?[1];
  }
  if (bridge == null) return null;
  return AdbVersionInfo(
    bridgeVersion: bridge,
    toolsVersion: tools,
    installedAs: installed,
  );
}

/// One device line of `adb devices [-l]`.
class AdbDevice {
  /// Creates a device entry.
  const AdbDevice({
    required this.serial,
    required this.state,
    this.model,
    this.product,
  });

  /// The serial (a wireless one includes its mDNS service name).
  final String serial;

  /// `device`, `offline`, `unauthorized`, `no permissions`, ...
  final String state;

  /// `model:` from `adb devices -l`.
  final String? model;

  /// `product:` from `adb devices -l`.
  final String? product;

  /// Whether adb can talk to it.
  bool get isReady => state == 'device';
}

/// Parses `adb devices` or `adb devices -l` [output]: the lines after the
/// `List of devices attached` header, in order. Daemon noise (`* ...`),
/// blank lines and anything without the header give no devices.
List<AdbDevice> parseAdbDevices(String output) {
  final devices = <AdbDevice>[];
  var inList = false;
  for (final raw in const LineSplitter().convert(output)) {
    final line = raw.trim();
    if (line.startsWith('List of devices attached')) {
      inList = true;
      continue;
    }
    if (!inList || line.isEmpty || line.startsWith('*')) continue;
    final parts = line.split(RegExp(r'\s+'));
    if (parts.length < 2) continue;
    final serial = parts.first;
    final rest = line.substring(serial.length).trim();
    final String state;
    if (rest.startsWith('no permissions')) {
      state = 'no permissions';
    } else {
      state = parts[1];
    }
    String? field(String key) {
      for (final p in parts.skip(2)) {
        if (p.startsWith('$key:')) return p.substring(key.length + 1);
      }
      return null;
    }

    devices.add(
      AdbDevice(
        serial: serial,
        state: state,
        model: field('model'),
        product: field('product'),
      ),
    );
  }
  return devices;
}
