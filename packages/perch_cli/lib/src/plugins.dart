import 'dart:convert';

import 'package:yaml/yaml.dart';

import 'paths.dart';
import 'template_hash.dart';

/// A Flutter plugin with Android code, from `.flutter-plugins-dependencies`.
class AndroidPlugin {
  /// Creates a plugin entry.
  const AndroidPlugin({
    required this.name,
    required this.path,
    required this.dependencies,
    required this.nativeBuild,
  });

  /// The plugin's package name.
  final String name;

  /// Where the plugin's sources are (the pub cache or a local path).
  final String path;

  /// Names of the plugins it depends on.
  final List<String> dependencies;

  /// Whether it has native Android code to build.
  final bool nativeBuild;
}

/// The Android plugins with native code from a project's
/// `.flutter-plugins-dependencies` [json], in file order.
///
/// Entries with `native_build: false` are dropped; a missing key counts as
/// native. Throws [FormatException] if [json] isn't such a file.
List<AndroidPlugin> parseAndroidPlugins(String json) {
  final Object? root;
  try {
    root = jsonDecode(json);
  } on FormatException catch (e) {
    throw FormatException('not JSON: ${e.message}');
  }
  if (root is! Map || root['plugins'] is! Map) {
    throw const FormatException('expected {"plugins": {...}}');
  }
  final android = (root['plugins'] as Map)['android'];
  if (android == null) return const <AndroidPlugin>[];
  if (android is! List) {
    throw const FormatException('"plugins.android" must be a list');
  }
  final plugins = <AndroidPlugin>[];
  for (final entry in android) {
    if (entry is! Map) {
      throw const FormatException('each android plugin must be an object');
    }
    final name = entry['name'];
    final path = entry['path'];
    if (name is! String || path is! String) {
      throw const FormatException('a plugin needs string "name" and "path"');
    }
    final deps = entry['dependencies'];
    final nativeBuild = entry['native_build'];
    if (nativeBuild == false) continue;
    plugins.add(
      AndroidPlugin(
        name: name,
        path: path,
        dependencies:
            deps is List ? deps.whereType<String>().toList() : const <String>[],
        nativeBuild: true,
      ),
    );
  }
  return plugins;
}

/// One package of a `pubspec.lock`.
class LockedPackage {
  /// Creates a locked package.
  const LockedPackage({
    required this.name,
    required this.source,
    required this.version,
    this.hostedUrl,
    this.sha256,
    this.path,
    this.relative,
    this.gitUrl,
    this.gitRef,
    this.gitResolvedRef,
    this.gitPath,
    this.sdk,
  });

  /// The package name.
  final String name;

  /// `hosted`, `path`, `sdk` or the VCS source name.
  final String source;

  /// SDK: the SDK it ships with (its string `description`, e.g. `flutter`);
  /// null for other sources or an SDK entry without a usable name.
  final String? sdk;

  /// The locked version.
  final String version;

  /// Hosted: the server.
  final String? hostedUrl;

  /// Hosted: the archive's content hash (newer locks only).
  final String? sha256;

  /// Path: the package path as written in the lock.
  final String? path;

  /// Path: whether [path] is relative to the project.
  final bool? relative;

  /// VCS: the repository url.
  final String? gitUrl;

  /// VCS: the requested ref (branch, tag or commit).
  final String? gitRef;

  /// VCS: the commit the ref resolved to.
  final String? gitResolvedRef;

  /// VCS: the package's directory inside the repository.
  final String? gitPath;
}

/// Every package in a `pubspec.lock` [text].
///
/// Throws [FormatException] if it isn't a lock file.
List<LockedPackage> parsePubspecLock(String text) {
  final Object? root;
  try {
    root = loadYaml(text);
  } on YamlException catch (e) {
    throw FormatException('invalid YAML: ${e.message}');
  }
  if (root is! Map || root.keys.any((k) => k is! String)) {
    throw const FormatException('a lock file is a map of named sections');
  }
  final packages = root['packages'];
  if (packages == null) return const <LockedPackage>[];
  if (packages is! Map) {
    throw const FormatException('"packages" must be a map');
  }
  final result = <LockedPackage>[];
  packages.forEach((Object? name, Object? value) {
    if (name is! String || value is! Map) {
      throw FormatException('bad lock entry for $name');
    }
    final source = '${value['source']}';
    final description = value['description'];
    final desc = description is Map ? description : const <Object?, Object?>{};
    String? str(Object? v) => v == null ? null : '$v';
    final relative = desc['relative'];
    result.add(
      LockedPackage(
        name: name,
        source: source,
        version: '${value['version']}',
        hostedUrl: source == 'hosted' ? str(desc['url']) : null,
        sha256: source == 'hosted' ? str(desc['sha256']) : null,
        path: source == 'path' ? str(desc['path']) : null,
        relative: source == 'path' && relative is bool ? relative : null,
        gitUrl: source == _vcs ? str(desc['url']) : null,
        gitRef: source == _vcs ? str(desc['ref']) : null,
        gitResolvedRef: source == _vcs ? str(desc['resolved-ref']) : null,
        gitPath: source == _vcs ? str(desc['path']) : null,
        sdk: source == 'sdk' && description is String && description.isNotEmpty
            ? description
            : null,
      ),
    );
  });
  return result;
}

// pub's version-control source name.
const String _vcs = 'g' 'it';

/// A native plugin pinned to exactly what the project resolved, so a project
/// shell builds the same plugin code.
class PinnedPlugin {
  /// Creates a pinned plugin.
  const PinnedPlugin({
    required this.name,
    required this.source,
    required this.version,
    this.hostedUrl,
    this.sha256,
    this.gitUrl,
    this.gitRef,
    this.gitPath,
    this.path,
    this.sdk,
  });

  /// The plugin's package name.
  final String name;

  /// `hosted`, `path`, `sdk` or the VCS source name.
  final String source;

  /// SDK: the SDK it ships with (only `flutter` is pinned); null for other
  /// sources.
  final String? sdk;

  /// The resolved version.
  final String version;

  /// Hosted: the server.
  final String? hostedUrl;

  /// Hosted: the archive's content hash.
  final String? sha256;

  /// VCS: the repository url.
  final String? gitUrl;

  /// VCS: the resolved commit (never a moving branch name).
  final String? gitRef;

  /// VCS: the package's directory inside the repository, if not the root.
  final String? gitPath;

  /// Path: the absolute plugin directory.
  final String? path;
}

/// Thrown when a plugin can't be pinned from the lock file.
class PluginPinException implements Exception {
  /// Creates an exception about plugin [name].
  const PluginPinException(this.name, this.message);

  /// The plugin that couldn't be pinned.
  final String name;

  /// What went wrong.
  final String message;

  @override
  String toString() => 'PluginPinException($name): $message';
}

/// Pins [plugins] to their [lock] entries, sorted by name. Relative path
/// plugins are made absolute against [projectDir]; VCS plugins pin their
/// resolved commit.
///
/// Throws [PluginPinException] for a plugin missing from [lock] or from a
/// source perch can't pin.
List<PinnedPlugin> pinPlugins(
  List<AndroidPlugin> plugins,
  List<LockedPackage> lock, {
  required String projectDir,
}) {
  final byName = <String, LockedPackage>{for (final p in lock) p.name: p};
  final pinned = <PinnedPlugin>[];
  for (final plugin in plugins) {
    final locked = byName[plugin.name];
    if (locked == null) {
      throw PluginPinException(
        plugin.name,
        'not in pubspec.lock; run `flutter pub get` in the project',
      );
    }
    switch (locked.source) {
      case 'hosted':
        pinned.add(
          PinnedPlugin(
            name: locked.name,
            source: 'hosted',
            version: locked.version,
            hostedUrl: locked.hostedUrl,
            sha256: locked.sha256,
          ),
        );
        break;
      case 'path':
        final lockPath = locked.path;
        if (lockPath == null) {
          throw PluginPinException(plugin.name, 'path package without a path');
        }
        pinned.add(
          PinnedPlugin(
            name: locked.name,
            source: 'path',
            version: locked.version,
            path: absolutePath(lockPath, base: projectDir),
          ),
        );
        break;
      case _vcs:
        final ref = locked.gitResolvedRef ?? locked.gitRef;
        if (locked.gitUrl == null || ref == null) {
          throw PluginPinException(plugin.name, 'VCS package without url/ref');
        }
        final subdir = locked.gitPath;
        pinned.add(
          PinnedPlugin(
            name: locked.name,
            source: _vcs,
            version: locked.version,
            gitUrl: locked.gitUrl,
            gitRef: ref,
            gitPath: subdir == null || subdir == '.' ? null : subdir,
          ),
        );
        break;
      case 'sdk':
        // Ships with Flutter (e.g. integration_test): the shell is built by
        // the same Flutter, so `sdk: flutter` is the same code.
        final sdk = locked.sdk;
        if (sdk != 'flutter') {
          throw PluginPinException(
            plugin.name,
            sdk == null
                ? 'SDK package without an SDK name in pubspec.lock'
                : 'SDK package of the "$sdk" SDK; only Flutter SDK packages '
                    'can be pinned',
          );
        }
        pinned.add(
          PinnedPlugin(
            name: locked.name,
            source: 'sdk',
            version: locked.version,
            sdk: sdk,
          ),
        );
        break;
      default:
        throw PluginPinException(
          plugin.name,
          'unsupported package source "${locked.source}"',
        );
    }
  }
  pinned.sort((a, b) => a.name.compareTo(b.name));
  return pinned;
}

/// An 8-hex-digit fingerprint of the native [plugins], or `''` for none.
///
/// FNV-1a 64 over the UTF-8 of one line per plugin, sorted by name, joined
/// with `\n`:
/// - hosted: `name@version|hosted|<sha256>`
/// - VCS: `name@version|<source>|<resolved ref>`
/// - SDK: `name@version|sdk|<sdk name>` (the Flutter revision is already part
///   of the shell key)
/// - path: `name@version|path|<absolute path>|<hash of <path>/android>`,
///   where the android hash is `shellTemplateHash` of the files under
///   `<path>/android` (a missing dir hashes like an empty one; Gradle's
///   `build/`, `.gradle/` and `.cxx/` outputs are skipped).
String pluginFingerprint(List<PinnedPlugin> plugins) {
  if (plugins.isEmpty) return '';
  final sorted = [...plugins]..sort((a, b) => a.name.compareTo(b.name));
  final lines = <String>[
    for (final p in sorted) _fingerprintLine(p),
  ];
  return fnv1a64Hex8(lines.join('\n'));
}

String _fingerprintLine(PinnedPlugin p) {
  final head = '${p.name}@${p.version}';
  switch (p.source) {
    case 'hosted':
      return '$head|hosted|${p.sha256 ?? ''}';
    case 'path':
      final path = p.path ?? '';
      final android = shellTemplateHash(
        readFileTree('$path/android', exclude: _isPluginBuildOutput),
      );
      return '$head|path|$path|$android';
    case 'sdk':
      return '$head|sdk|${p.sdk ?? ''}';
    default:
      return '$head|${p.source}|${p.gitRef ?? ''}';
  }
}

/// Build outputs inside a local plugin's `android/` that change on every
/// build and must not change the fingerprint.
bool _isPluginBuildOutput(String relative) {
  final segments = relative.split('/');
  if (segments.first == 'build') return true;
  return segments.any((s) => s == '.gradle' || s == '.cxx');
}

/// An 8-hex-digit id for the project at [projectPath]: FNV-1a 64 of its
/// lexically normalized path.
String projectId(String projectPath) => fnv1a64Hex8(normalizePath(projectPath));
