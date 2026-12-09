import 'dart:io';

import 'package:xml/xml.dart';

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

/// Whether [offset] in the (masked) Java [source] is inside an unclosed
/// `<...>` of the current declaration: walking back to the previous `{`, `}`
/// or `;`, there are more `<` than `>`.
bool _insideTypeArguments(String source, int offset) {
  var depth = 0;
  for (var i = offset - 1; i >= 0; i--) {
    final c = source[i];
    if (c == '{' || c == '}' || c == ';') break;
    if (c == '>') depth++;
    if (c == '<') {
      if (depth == 0) return true;
      depth--;
    }
  }
  return false;
}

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
  final matches = pattern
      .allMatches(masked)
      // `<T extends FlutterActivity>` is a type bound, not a superclass.
      .where((m) =>
          pattern != _javaSuper || !_insideTypeArguments(masked, m.start))
      .toList();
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

// THE table of native build outputs and tool caches (relative to the
// project root). Both the project copy and the native fingerprint use it,
// so they can't drift apart.
//
// Excluded at any depth: Kotlin's, CMake's, Gradle's and the IDE's dirs.
const Set<String> _nativeOutputDirsAnywhere = <String>{
  '.kotlin',
  '.cxx',
  '.gradle',
  '.idea',
};

// Anchored at the project root: Android build outputs and the generated
// local.properties. `app/debug|profile|release` are AGP output dirs, not the
// `app/src/<variant>` source sets.
const List<List<String>> _nativeOutputsAnchored = <List<String>>[
  <String>['android', 'build'],
  <String>['android', 'captures'],
  <String>['android', 'local.properties'],
  <String>['android', 'app', 'build'],
  <String>['android', 'app', 'debug'],
  <String>['android', 'app', 'profile'],
  <String>['android', 'app', 'release'],
];

// Anchored at the project root, copy only: non-Android outputs, history,
// FVM's per-project SDK (it can hold a whole Flutter SDK) and other
// platforms.
const List<List<String>> _copyOnlyAnchored = <List<String>>[
  <String>['build'],
  <String>['.dart_tool'],
  <String>['.git'],
  <String>['.fvm'],
  <String>['ios'],
  <String>['macos'],
  <String>['linux'],
  <String>['windows'],
  <String>['web'],
];

List<String>? _segments(String relativePath) {
  final trimmed = relativePath.endsWith('/')
      ? relativePath.substring(0, relativePath.length - 1)
      : relativePath;
  return trimmed.isEmpty ? null : trimmed.split('/');
}

bool _startsWithAny(List<String> segments, List<List<String>> prefixes) {
  for (final prefix in prefixes) {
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

/// Whether [segments] (relative to the project root) is, or is inside, a
/// native build output or tool cache.
bool _isNativeOutput(List<String> segments) =>
    segments.any(_nativeOutputDirsAnywhere.contains) ||
    segments.last.endsWith('.iml') ||
    _startsWithAny(segments, _nativeOutputsAnchored);

/// Whether the project entry at [relativePath] (relative to the project
/// root, `/`-separated, an optional trailing `/` ignored) is left out of the
/// copy of the project a project shell is built from: it or an ancestor is
/// a native build output or tool cache (the table the native fingerprint
/// also skips), a build output, VCS dir, the root `.fvm` or another
/// platform's folder.
bool isExcludedFromProjectCopy(String relativePath) {
  final segments = _segments(relativePath);
  if (segments == null) return false;
  return _isNativeOutput(segments) ||
      _startsWithAny(segments, _copyOnlyAnchored);
}

// Play Store deferred components replace Flutter's loader set-up, which the
// Perch loader relies on.
final Map<String, RegExp> _deferredComponentSymbols = <String, RegExp>{
  'FlutterInjector.setInstance':
      RegExp(r'\bFlutterInjector\s*\.\s*setInstance\b'),
  'FlutterPlayStoreSplitApplication':
      RegExp(r'\bFlutterPlayStoreSplitApplication\b'),
  'PlayStoreDeferredComponentManager':
      RegExp(r'\bPlayStoreDeferredComponentManager\b'),
};

/// Something in a project the project shell can't support, and where.
class UnsupportedUse {
  /// Creates a finding.
  const UnsupportedUse(this.symbol, this.path);

  /// The symbol found, e.g. `FlutterInjector.setInstance`.
  final String symbol;

  /// Where, relative to the project root.
  final String path;
}

/// The first use of Play Store deferred components in the project at
/// [projectDir] (`FlutterInjector.setInstance`,
/// `FlutterPlayStoreSplitApplication` or `PlayStoreDeferredComponentManager`
/// in the Kotlin/Java sources of any `android/app/src/<set>`, comments and
/// strings ignored, or as a manifest's application class), or null.
UnsupportedUse? findDeferredComponents(String projectDir) {
  final src = Directory('$projectDir/android/app/src');
  if (!src.existsSync()) return null;
  final List<FileSystemEntity> entries;
  try {
    entries = src.listSync(recursive: true, followLinks: false)
      ..sort((a, b) => a.path.compareTo(b.path));
  } on FileSystemException {
    return null;
  }
  for (final entity in entries) {
    if (entity is! File) continue;
    final path = entity.path;
    if (!path.endsWith('.kt') &&
        !path.endsWith('.java') &&
        !path.endsWith('AndroidManifest.xml')) {
      continue;
    }
    final relative = path.substring(projectDir.length + 1);
    final String text;
    try {
      text = entity.readAsStringSync();
    } on FileSystemException {
      continue;
    } on FormatException {
      continue;
    }
    if (path.endsWith('.kt') || path.endsWith('.java')) {
      final masked = maskSource(text);
      for (final symbol in _deferredComponentSymbols.entries) {
        if (symbol.value.hasMatch(masked)) {
          return UnsupportedUse(symbol.key, relative);
        }
      }
    } else if (path.endsWith('AndroidManifest.xml')) {
      try {
        for (final app
            in XmlDocument.parse(text).findAllElements('application')) {
          final name = app.getAttribute('name', namespace: _androidNs) ??
              app.getAttribute('android:name');
          if (name == null) continue;
          for (final symbol in _deferredComponentSymbols.entries) {
            if (symbol.value.hasMatch(name)) {
              return UnsupportedUse(symbol.key, relative);
            }
          }
        }
      } on XmlException {
        continue;
      }
    }
  }
  return null;
}

const String _androidNs = 'http://schemas.android.com/apk/res/android';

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

/// Files under `<project>/android` (paths relative to it) that never affect
/// the native build's inputs: the shared native-output table, and the
/// plugin registrant Flutter regenerates.
bool _isNativeNoise(String relative) {
  final segments = _segments('android/$relative');
  if (segments == null) return false;
  return _isNativeOutput(segments) ||
      segments.last == 'GeneratedPluginRegistrant.java';
}

/// The [NativeFingerprint] of the project at [projectDir]:
/// - `android`: `shellTemplateHash` of the files under `android/` (relative
///   to it), without the native build outputs and tool caches the project
///   copy also leaves out, and `GeneratedPluginRegistrant.java`; binary
///   files by their bytes;
/// - `plugins`: `pluginFingerprint(nativePlugins)`;
/// - `engine`, `recipe` and `flavor` (`''` for none) as given;
/// - `loader`: [loaderHash] (`shellTemplateHash` of the loader files the
///   build injects), only when given.
NativeFingerprint computeNativeFingerprint({
  required String projectDir,
  required List<PinnedPlugin> nativePlugins,
  required String engineRev12,
  required int recipeVersion,
  String? flavor,
  String? loaderHash,
}) {
  final android = readFileTree('$projectDir/android', exclude: _isNativeNoise);
  return NativeFingerprint(<String, String>{
    'android': shellTemplateHash(android),
    'plugins': pluginFingerprint(nativePlugins),
    'engine': engineRev12,
    'recipe': '$recipeVersion',
    'flavor': flavor ?? '',
    if (loaderHash != null) 'loader': loaderHash,
  });
}

/// The source names whose hashes differ between [before] and [after]
/// (including ones present on one side only), sorted.
List<String> changedSources(NativeFingerprint before, NativeFingerprint after) {
  final names = <String>{...before.sources.keys, ...after.sources.keys};
  return names.where((n) => before.sources[n] != after.sources[n]).toList()
    ..sort();
}
