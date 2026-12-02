import 'paths.dart';
import 'plugins.dart';
import 'source_mask.dart';
import 'template_hash.dart';

/// The Perch loader's subclass of `FlutterActivity`.
const String kPerchFlutterActivity = 'dev.perch.loader.PerchFlutterActivity';

/// The Perch loader's subclass of `FlutterFragmentActivity`.
const String kPerchFlutterFragmentActivity =
    'dev.perch.loader.PerchFlutterFragmentActivity';

/// The result of [rewriteActivitySuperclass].
class ActivityRewrite {
  /// Creates a result.
  const ActivityRewrite(this.source, this.hits);

  /// The (possibly) rewritten source.
  final String source;

  /// How many superclasses were rewritten.
  final int hits;
}

const String _qualifier = r'(?:io\.flutter\.embedding\.android\.)?';

// `: FlutterActivity()` in a Kotlin class header (any spacing).
final RegExp _kotlinSuper = RegExp(
  ':(\\s*)$_qualifier(FlutterFragmentActivity|FlutterActivity)\\s*\\(\\s*\\)',
);

// `extends FlutterActivity` in a Java class header.
final RegExp _javaSuper = RegExp(
  '\\bextends(\\s+)$_qualifier(FlutterFragmentActivity|FlutterActivity)'
  r'(?![\w$.])',
);

String _perchFor(String flutterClass) => flutterClass == 'FlutterActivity'
    ? kPerchFlutterActivity
    : kPerchFlutterFragmentActivity;

/// Points the Flutter activities in a project source file at the Perch
/// loader's subclasses (fully qualified), so the loader runs inside the
/// project's own activity.
///
/// The language comes from [path]: `.kt` rewrites `: FlutterActivity()`,
/// `.java` rewrites `extends FlutterActivity` (each also for
/// `FlutterFragmentActivity` and the fully qualified names). Other files,
/// and `GeneratedPluginRegistrant.java`, come back untouched with 0 hits.
/// Matches inside comments and string literals never count. Idempotent.
ActivityRewrite rewriteActivitySuperclass(String path, String source) {
  final name = path.split(RegExp(r'[/\\]')).last;
  final RegExp pattern;
  if (name.endsWith('.kt')) {
    pattern = _kotlinSuper;
  } else if (name.endsWith('.java') &&
      name != 'GeneratedPluginRegistrant.java') {
    pattern = _javaSuper;
  } else {
    return ActivityRewrite(source, 0);
  }

  // Match on a copy with comments and strings blanked out (same offsets).
  final masked = maskSource(source);
  final matches = pattern.allMatches(masked).toList();
  if (matches.isEmpty) return ActivityRewrite(source, 0);

  final out = StringBuffer();
  var last = 0;
  for (final m in matches) {
    final perch = _perchFor(m[2]!);
    out
      ..write(source.substring(last, m.start))
      ..write(
        pattern == _kotlinSuper ? ':${m[1]}$perch()' : 'extends${m[1]}$perch',
      );
    last = m.end;
  }
  out.write(source.substring(last));
  return ActivityRewrite(out.toString(), matches.length);
}

// Anchored at the project root: build outputs, history, other platforms.
const List<List<String>> _anchoredExclusions = <List<String>>[
  <String>['build'],
  <String>['.dart_tool'],
  <String>['.git'],
  <String>['ios'],
  <String>['macos'],
  <String>['linux'],
  <String>['windows'],
  <String>['web'],
  <String>['android', 'build'],
  <String>['android', 'app', 'build'],
  <String>['android', 'local.properties'],
];

// Excluded at any depth: Gradle's and the IDE's caches.
const Set<String> _anywhereExclusions = <String>{'.gradle', '.idea'};

/// Whether the project entry at [relativePath] (relative to the project
/// root, `/`-separated, an optional trailing `/` ignored) is left out of the
/// copy of the project a project shell is built from: it or an ancestor is
/// a build output, cache, VCS dir or another platform's folder.
bool isExcludedFromProjectCopy(String relativePath) {
  final trimmed = relativePath.endsWith('/')
      ? relativePath.substring(0, relativePath.length - 1)
      : relativePath;
  if (trimmed.isEmpty) return false;
  final segments = trimmed.split('/');
  if (segments.any(_anywhereExclusions.contains)) return true;
  for (final prefix in _anchoredExclusions) {
    if (segments.length < prefix.length) continue;
    var match = true;
    for (var i = 0; i < prefix.length; i++) {
      if (segments[i] != prefix[i]) {
        match = false;
        break;
      }
    }
    if (match) return true;
  }
  return false;
}

/// Per-source hashes deciding whether a project shell must be rebuilt.
class NativeFingerprint {
  /// Creates a fingerprint from its per-source hashes.
  const NativeFingerprint(this.sources);

  /// Source name -> hash (or value): `android`, `plugins`, `engine`,
  /// `recipe` and `flavor`.
  final Map<String, String> sources;

  /// `shellTemplateHash` of [sources]: the whole fingerprint.
  String get fp8 => shellTemplateHash(sources);
}

/// Files under `<project>/android` that never affect the native build's
/// inputs: build outputs, Gradle caches, the generated local.properties and
/// the plugin registrant Flutter regenerates.
bool _isNativeNoise(String relative) {
  final segments = relative.split('/');
  if (segments.first == 'build') return true;
  if (segments.length >= 2 && segments[0] == 'app' && segments[1] == 'build') {
    return true;
  }
  if (segments.contains('.gradle')) return true;
  if (relative == 'local.properties') return true;
  return segments.last == 'GeneratedPluginRegistrant.java';
}

/// The [NativeFingerprint] of the project at [projectDir]:
/// - `android`: `shellTemplateHash` of the files under `android/` (relative
///   to it), without `build/`, `app/build/`, `.gradle/`, `local.properties`
///   and `GeneratedPluginRegistrant.java`; binary files by their bytes;
/// - `plugins`: `pluginFingerprint(nativePlugins)`;
/// - `engine`, `recipe` and `flavor` (`''` for none) as given.
NativeFingerprint computeNativeFingerprint({
  required String projectDir,
  required List<PinnedPlugin> nativePlugins,
  required String engineRev12,
  required int recipeVersion,
  String? flavor,
}) {
  final android = readFileTree('$projectDir/android', exclude: _isNativeNoise);
  return NativeFingerprint(<String, String>{
    'android': shellTemplateHash(android),
    'plugins': pluginFingerprint(nativePlugins),
    'engine': engineRev12,
    'recipe': '$recipeVersion',
    'flavor': flavor ?? '',
  });
}

/// The source names whose hashes differ between [before] and [after]
/// (including ones present on one side only), sorted.
List<String> changedSources(NativeFingerprint before, NativeFingerprint after) {
  final names = <String>{...before.sources.keys, ...after.sources.keys};
  return names.where((n) => before.sources[n] != after.sources[n]).toList()
    ..sort();
}
