import 'package:xml/xml.dart';

import 'source_mask.dart';

/// A `{ … }` block of a Gradle build file: its name path from the root
/// (e.g. `[android, buildTypes, debug]`) and its own text (nested blocks
/// excluded).
class _Block {
  _Block(this.path);
  final List<String> path;
  final StringBuffer own = StringBuffer();

  bool endsWith(List<String> suffix) {
    if (path.length < suffix.length) return false;
    for (var i = 0; i < suffix.length; i++) {
      if (path[path.length - suffix.length + i] != suffix[i]) return false;
    }
    return true;
  }
}

final RegExp _namedCall = RegExp(
  r'''^(?:\w+\.)*(?:create|getByName|named|register|maybeCreate)\s*\(\s*["']([^"']+)["']\s*\)$''',
);
final RegExp _delegated =
    RegExp(r'^(?:val\s+)?(\w+)\s+by\s+(?:creating|getting|registering)$');
final RegExp _identifier = RegExp(r'^(\w+)$');

/// The block name a `{` header introduces: `debug`, `getByName("debug")`,
/// `create("dev")` and `val dev by creating` all name their block.
String _blockName(String header) {
  final h = header.trim();
  final named = _namedCall.firstMatch(h) ?? _delegated.firstMatch(h);
  if (named != null) return named[1]!;
  final id = _identifier.firstMatch(h);
  return id != null ? id[1]! : h;
}

/// Splits comment-free Gradle [source] into named blocks.
List<_Block> _blocks(String source) {
  final blocks = <_Block>[];
  final stack = <_Block>[_Block(const <String>[])];
  blocks.add(stack.first);
  var headerStart = 0;
  var i = 0;
  while (i < source.length) {
    final c = source[i];
    // Strings: copy verbatim, never split on braces inside them.
    if (c == '"' || c == "'") {
      final triple = source.startsWith(c * 3, i);
      final close = triple ? c * 3 : c;
      var j = i + close.length;
      while (j < source.length && !source.startsWith(close, j)) {
        if (!triple && source[j] == '\n') break;
        j += source[j] == r'\' ? 2 : 1;
      }
      final end = j < source.length && source.startsWith(close, j)
          ? j + close.length
          : j;
      stack.last.own.write(
          source.substring(i, end > source.length ? source.length : end));
      i = end;
      continue;
    }
    if (c == '{') {
      final header = source.substring(headerStart, i);
      final block = _Block(<String>[...stack.last.path, _blockName(header)]);
      // The header text belongs to the call, not to the parent's settings.
      final own = stack.last.own.toString();
      stack.last.own
        ..clear()
        ..write(own.substring(0, own.length - header.length));
      blocks.add(block);
      stack.add(block);
      headerStart = i + 1;
    } else if (c == '}') {
      if (stack.length > 1) stack.removeLast();
      stack.last.own.write('\n');
      headerStart = i + 1;
    } else {
      stack.last.own.write(c);
      if (c == '\n' || c == ';') headerStart = i + 1;
    }
    i++;
  }
  return blocks;
}

/// A setting's value: a literal, or dynamic (any non-literal expression).
class _Setting {
  const _Setting.literal(String this.value) : isDynamic = false;
  const _Setting.unknown()
      : value = null,
        isDynamic = true;
  final String? value;
  final bool isDynamic;
}

final RegExp _statement = RegExp(
  r'^(applicationIdSuffix|applicationId|namespace)\b\s*(?:=\s*)?(.*?)\s*$',
);
final RegExp _literal = RegExp(r'''^(?:"([^"\\$]*)"|'([^'\\]*)')$''');

/// The last [key] setting in [block]'s own text, or null if unset.
_Setting? _setting(_Block block, String key) {
  _Setting? result;
  for (final raw in block.own.toString().split(RegExp('[\n;]'))) {
    final m = _statement.firstMatch(raw.trim());
    if (m == null || m[1] != key) continue;
    final literal = _literal.firstMatch(m[2]!);
    result = literal == null
        ? const _Setting.unknown()
        : _Setting.literal(literal[1] ?? literal[2]!);
  }
  return result;
}

/// The last [key] setting across [blocks] matching [path] (later blocks win,
/// as later Gradle configuration does).
_Setting? _find(List<_Block> blocks, List<String> path, String key) {
  _Setting? result;
  for (final b in blocks) {
    if (!b.endsWith(path)) continue;
    result = _setting(b, key) ?? result;
  }
  return result;
}

/// The application id of the project's DEBUG build, as Gradle computes it.
///
/// From the module [buildGradle] (Groovy or Kotlin DSL): the [flavor]'s
/// `applicationId` (or `defaultConfig`'s), then `defaultConfig`'s and the
/// flavor's `applicationIdSuffix`, then the `debug` build type's. Without an
/// `applicationId` it falls back to the `namespace`, then to [manifest]'s
/// `package=`. A suffix without a leading dot gets one, as AGP does.
///
/// Returns null when it can't be known statically: nothing to go on, an
/// undefined [flavor], or any involved value that isn't a plain string
/// literal. Comments are ignored.
String? resolveApplicationId({
  String? buildGradle,
  String? manifest,
  String? flavor,
}) {
  final blocks = buildGradle == null
      ? <_Block>[]
      : _blocks(maskSource(buildGradle, maskStrings: false));

  final defaults = <String>['android', 'defaultConfig'];
  final flavorPath = <String>[
    'android',
    'productFlavors',
    if (flavor != null) flavor
  ];
  if (flavor != null && !blocks.any((b) => b.endsWith(flavorPath))) {
    return null;
  }

  final flavorId =
      flavor == null ? null : _find(blocks, flavorPath, 'applicationId');
  var base = flavorId ?? _find(blocks, defaults, 'applicationId');
  base ??= _find(blocks, const <String>['android'], 'namespace');
  if (base != null && base.isDynamic) return null;

  var id = base?.value;
  if (id == null && manifest != null) id = _manifestPackage(manifest);
  if (id == null || id.isEmpty) return null;

  for (final suffix in <_Setting?>[
    _find(blocks, defaults, 'applicationIdSuffix'),
    if (flavor != null) _find(blocks, flavorPath, 'applicationIdSuffix'),
    _find(blocks, const <String>['android', 'buildTypes', 'debug'],
        'applicationIdSuffix'),
  ]) {
    if (suffix == null) continue;
    if (suffix.isDynamic) return null;
    final s = suffix.value!;
    if (s.isEmpty) continue;
    id = '$id${s.startsWith('.') ? s : '.$s'}';
  }
  return id;
}

/// The product flavors a module [buildGradle] (Groovy or Kotlin DSL) defines
/// in `android { productFlavors { ... } }`, in order. Comments are ignored.
List<String> gradleFlavorNames(String buildGradle) {
  final names = <String>[];
  for (final block in _blocks(maskSource(buildGradle, maskStrings: false))) {
    final path = block.path;
    if (path.length == 3 &&
        path[0] == 'android' &&
        path[1] == 'productFlavors' &&
        path[2].isNotEmpty &&
        !names.contains(path[2])) {
      names.add(path[2]);
    }
  }
  return names;
}

/// The `android { namespace ... }` of a module [buildGradle] (Groovy or
/// Kotlin DSL) when it is a plain string literal, else null. Comments are
/// ignored.
String? gradleNamespace(String buildGradle) {
  final blocks = _blocks(maskSource(buildGradle, maskStrings: false));
  final setting = _find(blocks, const <String>['android'], 'namespace');
  if (setting == null || setting.isDynamic) return null;
  final value = setting.value;
  return value == null || value.isEmpty ? null : value;
}

String? _manifestPackage(String manifest) {
  try {
    final root = XmlDocument.parse(manifest).rootElement;
    final package = root.getAttribute('package');
    return package == null || package.isEmpty ? null : package;
  } on XmlException {
    return null;
  }
}

const String _androidNs = 'http://schemas.android.com/apk/res/android';

String? _android(XmlElement e, String name) =>
    e.getAttribute(name, namespace: _androidNs) ??
    e.getAttribute('android:$name');

/// The fully qualified launcher component of [manifest]: the first
/// `<activity>` or `<activity-alias>` (in document order) with an
/// intent-filter holding both `action.MAIN` and `category.LAUNCHER`.
///
/// A relative name (`.Main`, or one without dots) is resolved against
/// [namespace]. Returns null if there is none or [manifest] is malformed.
String? resolveLauncherActivity(String manifest, {required String namespace}) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(manifest);
  } on XmlException {
    return null;
  }
  for (final app in doc.rootElement.childElements) {
    if (app.name.local != 'application') continue;
    for (final component in app.childElements) {
      final tag = component.name.local;
      if (tag != 'activity' && tag != 'activity-alias') continue;
      final launcher = component.childElements.any((filter) {
        if (filter.name.local != 'intent-filter') return false;
        final children = filter.childElements.toList();
        bool has(String tag, String value) => children.any(
              (c) => c.name.local == tag && _android(c, 'name') == value,
            );
        return has('action', 'android.intent.action.MAIN') &&
            has('category', 'android.intent.category.LAUNCHER');
      });
      if (!launcher) continue;
      final name = _android(component, 'name');
      if (name == null || name.isEmpty) continue;
      if (name.startsWith('.')) return '$namespace$name';
      if (!name.contains('.')) return '$namespace.$name';
      return name;
    }
  }
  return null;
}
