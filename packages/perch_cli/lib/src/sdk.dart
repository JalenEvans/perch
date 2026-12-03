import 'dart:convert';
import 'dart:io';

import 'common.dart';
import 'host_env.dart';

/// Reads the text of the file at `path`, or returns null if it can't be read.
///
/// Injected into [readFlutterSdk] so tests can use an in-memory file system.
typedef FileReader = String? Function(String path);

/// Thrown when a Flutter SDK's version or engine revision can't be detected.
class SdkDetectionException implements Exception {
  /// Creates an exception about [file] with a [message].
  const SdkDetectionException(this.file, this.message);

  /// The SDK file that was missing or malformed.
  final String file;

  /// A human-readable description of the problem.
  final String message;

  @override
  String toString() => 'SdkDetectionException($file): $message';
}

/// The identity of a Flutter SDK: where it lives, its version and engine.
class FlutterSdkInfo {
  /// Creates SDK info.
  const FlutterSdkInfo({
    required this.root,
    required this.version,
    required this.engineRevision,
  });

  /// The SDK root directory, as given to [readFlutterSdk].
  final String root;

  /// The Flutter framework version, e.g. `3.50.0`.
  final String version;

  /// The full engine commit hash.
  final String engineRevision;

  /// The first 12 characters of [engineRevision], lowercased.
  ///
  /// It names cache directories, so the whole revision must be hex: anything
  /// else (`..`, slashes, spaces) could escape the cache when used in a
  /// path. Throws [SdkDetectionException] if the revision is shorter than 12
  /// characters or isn't hex.
  String get engineRev12 {
    if (engineRevision.length < 12) {
      throw SdkDetectionException(
        root,
        'engine revision "$engineRevision" is shorter than 12 characters',
      );
    }
    if (!_hexRevision.hasMatch(engineRevision)) {
      throw SdkDetectionException(
        root,
        'engine revision "$engineRevision" is not a hex commit hash',
      );
    }
    return engineRevision.substring(0, 12).toLowerCase();
  }

  static final RegExp _hexRevision = RegExp(r'^[0-9a-fA-F]+$');

  @override
  bool operator ==(Object other) =>
      other is FlutterSdkInfo &&
      other.root == root &&
      other.version == version &&
      other.engineRevision == engineRevision;

  @override
  int get hashCode => Object.hash(root, version, engineRevision);

  @override
  String toString() =>
      'FlutterSdkInfo(root: $root, version: $version, engine: $engineRevision)';
}

String? _readFromDisk(String path) {
  try {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  } on FileSystemException {
    return null;
  }
}

/// Reads the version and engine revision of the Flutter SDK at [root].
///
/// Prefers `bin/cache/flutter.version.json` (Flutter 3.2x and later). If it
/// exists it must be valid; there is no silent fallback. Without it, uses
/// the `version` and `bin/internal/engine.version` files (older SDKs).
///
/// Throws [SdkDetectionException] naming the file that is missing or bad.
FlutterSdkInfo readFlutterSdk(String root, {FileReader read = _readFromDisk}) {
  final jsonPath = '$root/bin/cache/flutter.version.json';
  final versionPath = '$root/version';
  final enginePath = '$root/bin/internal/engine.version';

  final jsonText = read(jsonPath);
  if (jsonText != null) {
    final Object? decoded;
    try {
      decoded = jsonDecode(jsonText);
    } on FormatException catch (e) {
      throw SdkDetectionException(jsonPath, 'is not valid JSON: ${e.message}');
    }
    if (decoded is! Map) {
      throw SdkDetectionException(jsonPath, 'is not a JSON object');
    }
    final json = decoded;
    String field(String key) {
      final value = json[key];
      if (value is! String || value.trim().isEmpty) {
        throw SdkDetectionException(
          jsonPath,
          'has no string "$key" field',
        );
      }
      return value.trim();
    }

    return FlutterSdkInfo(
      root: root,
      version: field('frameworkVersion'),
      engineRevision: field('engineRevision'),
    );
  }

  String readRequired(String path, String what) {
    final text = read(path)?.trim();
    if (text == null) {
      throw SdkDetectionException(path, 'is missing; cannot read the $what');
    }
    if (text.isEmpty) {
      throw SdkDetectionException(path, 'is empty; cannot read the $what');
    }
    return text;
  }

  final version = readRequired(versionPath, 'Flutter version');
  final engine = readRequired(enginePath, 'engine revision');
  return FlutterSdkInfo(root: root, version: version, engineRevision: engine);
}

/// Finds the root of the Flutter SDK on `PATH`, or null if none is found.
///
/// A non-empty `FLUTTER_ROOT` in [env] wins. Otherwise runs `which flutter`
/// (`where flutter` on Windows) and strips `bin/<executable>` from the first
/// result, following a symlinked executable first. Never throws.
Future<String?> locateFlutterRoot({
  required Map<String, String> env,
  required ProcessRunner runner,
  required String operatingSystem,
}) async {
  final fromEnv =
      envValue(env, 'FLUTTER_ROOT', operatingSystem: operatingSystem);
  if (fromEnv != null) return fromEnv;

  final finder = operatingSystem == 'windows' ? 'where' : 'which';
  final ProcessResult result;
  try {
    result = await runner(finder, <String>['flutter']);
  } on ProcessException {
    return null;
  }
  if (result.exitCode != 0) return null;

  final first = const LineSplitter()
      .convert('${result.stdout}')
      .map((line) => line.trim())
      .firstWhere((line) => line.isNotEmpty, orElse: () => '');
  if (first.isEmpty) return null;

  // e.g. /usr/local/bin/flutter -> <sdk>/bin/flutter (package managers).
  var executable = first;
  try {
    if (FileSystemEntity.isLinkSync(executable)) {
      executable = File(executable).resolveSymbolicLinksSync();
    }
  } on FileSystemException {
    // Keep the path as printed.
  }

  // <root>/bin/flutter(.bat) -> <root>
  final binDir = _parent(executable);
  return binDir == null ? null : _parent(binDir);
}

String? _parent(String path) {
  final index = path.lastIndexOf(RegExp(r'[/\\]'));
  return index <= 0 ? null : path.substring(0, index);
}
