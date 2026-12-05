/// Build hooks and Flutter 3.38 to 3.49 (flutter/flutter#187980): with a
/// dependency that has `hook/build.dart` (jni, patrol, ...), `flutter run` on
/// a Linux custom device fails in `dart_build` (it expects
/// `build/flutter_assets/linux/<arch>/<mode>/CMakeCache.txt`). Fixed in
/// Flutter 3.50.0. Perch cannot work around it; it warns (`perch doctor`,
/// `perch setup`) and never blocks.
library;

import 'dart:convert';

import 'paths.dart';

final RegExp _version =
    RegExp(r'^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?(?:\+[0-9A-Za-z.-]+)?$');

/// Whether Flutter [flutterVersion] has the build-hooks bug: at least 3.38.0
/// and below 3.50.0, in semver order (a pre-release is below its release;
/// build metadata such as `+hotfix.2` is ignored). Text that is no version is
/// false.
bool flutterBreaksBuildHooks(String flutterVersion) {
  final m = _version.firstMatch(flutterVersion);
  if (m == null) return false;
  final v = <int>[int.parse(m[1]!), int.parse(m[2]!), int.parse(m[3]!)];
  final pre = m[4] != null;
  int compare(List<int> other) {
    for (var i = 0; i < 3; i++) {
      if (v[i] != other[i]) return v[i].compareTo(other[i]);
    }
    return pre ? -1 : 0; // a pre-release comes before its release
  }

  return compare(const <int>[3, 38, 0]) >= 0 &&
      compare(const <int>[3, 50, 0]) < 0;
}

/// The packages of a `.dart_tool/package_config.json` ([packageConfigJson])
/// whose root has `hook/build.dart` (asked through [fileExists]), sorted and
/// without repeats. A relative `rootUri` is relative to
/// `<projectDir>/.dart_tool/`. Text that is not a package config gives an
/// empty list; a bad entry is skipped.
List<String> packagesWithBuildHooks({
  required String packageConfigJson,
  required String projectDir,
  required bool Function(String path) fileExists,
}) {
  final Object? json;
  try {
    json = jsonDecode(packageConfigJson);
  } on FormatException {
    return const <String>[];
  }
  if (json is! Map) return const <String>[];
  final packages = json['packages'];
  if (packages is! List) return const <String>[];
  final found = <String>{};
  for (final entry in packages) {
    if (entry is! Map) continue;
    final name = entry['name'];
    final rootUri = entry['rootUri'];
    if (name is! String || name.isEmpty || rootUri is! String) continue;
    final root = _rootPath(rootUri, projectDir);
    if (root == null) continue;
    if (fileExists('$root/hook/build.dart')) found.add(name);
  }
  return found.toList()..sort();
}

/// The directory a package config `rootUri` names, without a trailing
/// separator; null when it can't be read.
String? _rootPath(String rootUri, String projectDir) {
  final Uri uri;
  try {
    uri = Uri.parse(rootUri);
  } on FormatException {
    return null;
  }
  if (uri.scheme == 'file') {
    // A network share (file://server/share): not a pub cache, skipped.
    if (uri.hasAuthority && uri.authority.isNotEmpty) return null;
    // Decoded by hand: toFilePath depends on the platform, and throws for
    // some roots.
    final String path;
    try {
      path = Uri.decodeComponent(uri.path);
    } on ArgumentError {
      return null;
    }
    // file:///C:/x has the path /C:/x: the drive comes first on Windows.
    final drive = RegExp('^/[A-Za-z]:/').hasMatch(path);
    return normalizePath(drive ? path.substring(1) : path);
  }
  if (uri.hasScheme) return null;
  try {
    return normalizePath('$projectDir/.dart_tool/${Uri.decodeFull(uri.path)}');
  } on ArgumentError {
    return null;
  }
}

/// `<a>, <b> need Flutter 3.50 or newer with Perch (flutter/flutter#187980)`.
String buildHooksSummary(List<String> packages) =>
    '${packages.join(', ')} need Flutter 3.50 or newer with Perch '
    '(flutter/flutter#187980)';

/// What to do about it.
const String buildHooksHint =
    'Upgrade Flutter to 3.50.0 or newer (`flutter upgrade`): Flutter 3.38 to '
    '3.49 cannot run packages with build hooks on a custom device.';
