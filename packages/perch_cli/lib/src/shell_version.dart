final RegExp _versionName =
    RegExp(r'^[ \t]*versionName=(.*)$', multiLine: true);

/// Returns the `versionName` from `adb shell dumpsys package <pkg>` [output],
/// or null if the package isn't installed or has no version name.
///
/// The first `versionName=` line wins (later ones belong to other packages
/// or hidden system copies).
String? parseShellVersionName(String output) {
  final match = _versionName.firstMatch(output);
  if (match == null) return null;
  final name = match.group(1)!.trim();
  return name.isEmpty ? null : name;
}

/// What a Perch shell APK was built from, as encoded in its version name:
/// `<flutterVersion>-perch-<engineRev12>-t<templateHash>`.
class ShellBuildId {
  /// Creates a build id.
  const ShellBuildId({
    required this.flutterVersion,
    required this.engineRev12,
    required this.templateHash,
  });

  /// The Flutter framework version, e.g. `3.50.0` or `3.32.0-0.1.pre`.
  final String flutterVersion;

  /// The first 12 hex characters of the engine revision.
  final String engineRev12;

  /// The 8-hex-digit `shellTemplateHash` of the shell template it embeds.
  final String templateHash;

  /// The version name that encodes this id.
  String get versionName => '$flutterVersion-perch-$engineRev12-t$templateHash';

  @override
  bool operator ==(Object other) =>
      other is ShellBuildId &&
      other.flutterVersion == flutterVersion &&
      other.engineRev12 == engineRev12 &&
      other.templateHash == templateHash;

  @override
  int get hashCode => Object.hash(flutterVersion, engineRev12, templateHash);

  @override
  String toString() => 'ShellBuildId($versionName)';
}

// A dotted version with an optional `-prerelease` (no further dashes), then
// `-perch-`, exactly 12 lowercase hex characters, `-t` and exactly 8.
final RegExp _buildId = RegExp(
  r'^(\d+\.\d+\.\d+(?:-[0-9A-Za-z.]+)?)-perch-([0-9a-f]{12})-t([0-9a-f]{8})$',
);

/// Parses a shell [versionName] such as `3.50.0-perch-371f77202a73-tf3757bee`.
///
/// Returns null for anything else, including a plain `0.1.0` or the older
/// format without a template hash.
ShellBuildId? parseShellBuildId(String versionName) {
  final match = _buildId.firstMatch(versionName);
  if (match == null) return null;
  return ShellBuildId(
    flutterVersion: match.group(1)!,
    engineRev12: match.group(2)!,
    templateHash: match.group(3)!,
  );
}
