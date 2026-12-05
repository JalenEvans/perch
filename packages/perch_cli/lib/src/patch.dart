/// Text patches that turn a `flutter create` Android project into the Perch
/// shell. Each patch rewrites only the value on the matching line, keeps the
/// file's syntax (Groovy or Kotlin DSL, quote style, indentation), skips
/// commented-out lines, and is idempotent.
library;

/// The Perch shell's Android application id and namespace.
const String _shellId = 'dev.perch.shell';

/// The Perch shell's minimum Android API level.
const int _shellMinSdk = 30;

/// Thrown when a patch can't find the text it must change.
class PatchException implements Exception {
  /// Creates an exception for the [patch] that failed, with a [message].
  const PatchException(this.patch, this.message);

  /// Which patch failed: `applicationId`, `namespace`, `minSdk`, `label`,
  /// `launcher`, `permission` or `javaHome`.
  final String patch;

  /// A human-readable description of the problem.
  final String message;

  @override
  String toString() => 'PatchException($patch): $message';
}

// `<indent>key "v"`, `key 'v'`, `key = "v"`, `key="v"` at the start of a line.
// Requiring only whitespace before the key skips `//` comments, and requiring
// a separator after it skips longer names such as `applicationIdSuffix`.
RegExp _quotedSetting(String key) => RegExp(
      '^([ \\t]*$key(?:[ \\t]*=[ \\t]*|[ \\t]+))([\'"])[^\'"\\r\\n]*\\2',
      multiLine: true,
    );

String _patchQuoted(String text, String key) {
  final pattern = _quotedSetting(key);
  if (!pattern.hasMatch(text)) {
    throw PatchException(key, 'no active $key line found');
  }
  return text.replaceAllMapped(
    pattern,
    (m) => '${m[1]}${m[2]}$_shellId${m[2]}',
  );
}

/// Sets every active `applicationId` in a Gradle build file to the shell's.
///
/// Throws [PatchException] if there is no active `applicationId` line.
String patchApplicationId(String gradle) =>
    _patchQuoted(gradle, 'applicationId');

/// Sets every active `namespace` in a Gradle build file to the shell's.
///
/// Throws [PatchException] if there is no active `namespace` line.
String patchNamespace(String gradle) => _patchQuoted(gradle, 'namespace');

// `minSdkVersion <value>`, `minSdk = <value>`, ...: the value runs to the end
// of the line or to a trailing `//` comment.
final RegExp _minSdkSetting = RegExp(
  r'^([ \t]*minSdk(?:Version)?(?:[ \t]*=[ \t]*|[ \t]+))'
  r'([^\s/](?:[^\r\n]*?[^\s/])?)'
  r'(?=[ \t]*(?://[^\r\n]*)?\r?$)',
  multiLine: true,
);

/// Sets every active `minSdk`/`minSdkVersion` in a Gradle build file to 30.
///
/// Throws [PatchException] if there is no active minSdk line.
String patchMinSdk(String gradle) {
  if (!_minSdkSetting.hasMatch(gradle)) {
    throw const PatchException('minSdk', 'no active minSdk line found');
  }
  return gradle.replaceAllMapped(
    _minSdkSetting,
    (m) => '${m[1]}$_shellMinSdk',
  );
}

final RegExp _applicationTag = RegExp(r'<application(?=[\s>/])');
final RegExp _comment = RegExp(r'<!--[\s\S]*?-->');
final RegExp _labelAttribute = RegExp(
  r'''android:label[ \t]*=[ \t]*("[^"]*"|'[^']*')''',
);

/// Sets the `<application>` element's `android:label` to `Perch`.
///
/// Activity labels and commented-out markup are left alone. Throws
/// [PatchException] if there is no `<application>` tag with a label.
String patchManifestLabel(String manifest) {
  final comments = _comment.allMatches(manifest).toList();
  bool inComment(int index) =>
      comments.any((c) => index >= c.start && index < c.end);

  Match? tag;
  for (final match in _applicationTag.allMatches(manifest)) {
    if (!inComment(match.start)) {
      tag = match;
      break;
    }
  }
  if (tag == null) {
    throw const PatchException('label', 'no <application> element found');
  }

  // The start tag ends at the first `>` (manifest attribute values don't
  // contain one).
  final tagEnd = manifest.indexOf('>', tag.end);
  final end = tagEnd == -1 ? manifest.length : tagEnd;
  final attributes = manifest.substring(tag.end, end);
  if (!_labelAttribute.hasMatch(attributes)) {
    throw const PatchException(
      'label',
      '<application> has no android:label attribute',
    );
  }
  final patched = attributes.replaceFirst(
    _labelAttribute,
    'android:label="Perch"',
  );
  return manifest.replaceRange(tag.end, end, patched);
}

final RegExp _activityTag = RegExp(r'<activity(?=[\s>/])');
final RegExp _activityEnd = RegExp(r'</activity\s*>');
final RegExp _intentFilterEnd = RegExp(r'</intent-filter\s*>');

RegExp _attribute(String name) => RegExp(
      '(?<=\\s)android:$name[ \\t]*=[ \\t]*("[^"]*"|\'[^\']*\')',
    );

final RegExp _perchScheme = RegExp(
  r'''android:scheme[ \t]*=[ \t]*("perch"|'perch')''',
);

/// Makes the shell's `MainActivity` the target of `perch://connect` links,
/// also when it already runs: `android:launchMode="singleTask"` (replacing
/// another mode), `android:exported="true"`, and one more `<intent-filter>`
/// (VIEW, DEFAULT + BROWSABLE, `perch://connect`) unless the activity already
/// has a filter for the `perch` scheme. Everything else is left as it was,
/// commented-out markup included; patching twice is patching once.
///
/// Throws [PatchException] (`launcher`) if there is no `MainActivity`.
String patchLauncherIntent(String manifest) {
  final comments = _comment.allMatches(manifest).toList();
  bool inComment(int index) =>
      comments.any((c) => index >= c.start && index < c.end);
  final nl = manifest.contains('\r\n') ? '\r\n' : '\n';

  // The start tag of the MainActivity element (outside comments).
  int? tagStart;
  var tagEnd = -1;
  for (final match in _activityTag.allMatches(manifest)) {
    if (inComment(match.start)) continue;
    final end = manifest.indexOf('>', match.end);
    if (end == -1) break;
    final name =
        _attribute('name').firstMatch(manifest.substring(match.end, end));
    final value =
        name == null ? '' : name[1]!.substring(1, name[1]!.length - 1);
    if (value == 'MainActivity' || value.endsWith('.MainActivity')) {
      tagStart = match.start;
      tagEnd = end;
      break;
    }
  }
  if (tagStart == null) {
    throw const PatchException('launcher', 'no MainActivity <activity> found');
  }

  final selfClosing = manifest[tagEnd - 1] == '/';
  final attributesEnd = selfClosing ? tagEnd - 1 : tagEnd;
  var attributes = manifest.substring(tagStart, attributesEnd);
  attributes = _setAttribute(attributes, 'launchMode', 'singleTask', nl);
  attributes = _setAttribute(attributes, 'exported', 'true', nl);

  final indent = _indentOf(manifest, tagStart);
  if (selfClosing) {
    final filter = _deepLinkFilter('$indent    ', nl);
    return '${manifest.substring(0, tagStart)}$attributes>$nl'
        '$filter$nl$indent</activity>${manifest.substring(tagEnd + 1)}';
  }

  // The body, up to the activity's end tag (outside comments).
  var bodyEnd = manifest.length;
  for (final close in _activityEnd.allMatches(manifest, tagEnd)) {
    if (!inComment(close.start)) {
      bodyEnd = close.start;
      break;
    }
  }
  final body = manifest.substring(tagEnd + 1, bodyEnd);
  // The body with its comments blanked out (same offsets), to search in.
  final active = body.replaceAllMapped(_comment, (m) => ' ' * m[0]!.length);

  var newBody = body;
  if (!_hasPerchFilter(active)) {
    final filters = _intentFilterEnd.allMatches(active).toList();
    if (filters.isNotEmpty) {
      // After the last filter, at its indentation.
      final last = filters.last;
      final at = last.end;
      final open = active.lastIndexOf('<intent-filter', last.start);
      final filterIndent = _indentOf(body, open == -1 ? last.start : open);
      newBody = '${body.substring(0, at)}$nl'
          '${_deepLinkFilter(filterIndent, nl)}${body.substring(at)}';
    } else {
      // Before the end tag, on a line of its own.
      final closeIndent = _indentOf(manifest, bodyEnd);
      final lineStart = body.length - closeIndent.length;
      final endTagStartsALine = closeIndent.isNotEmpty ||
          (bodyEnd > 0 && manifest[bodyEnd - 1] == '\n');
      newBody = endTagStartsALine
          ? '${body.substring(0, lineStart)}'
              '${_deepLinkFilter('$closeIndent    ', nl)}$nl'
              '${body.substring(lineStart)}'
          : '$body$nl${_deepLinkFilter('$indent    ', nl)}$nl$indent';
    }
  }
  return '${manifest.substring(0, tagStart)}$attributes'
      '${manifest.substring(attributesEnd, tagEnd + 1)}$newBody'
      '${manifest.substring(bodyEnd)}';
}

bool _hasPerchFilter(String body) {
  var from = 0;
  while (true) {
    final open = body.indexOf('<intent-filter', from);
    if (open == -1) return false;
    final close = _intentFilterEnd.firstMatch(body.substring(open));
    final end = close == null ? body.length : open + close.end;
    if (_perchScheme.hasMatch(body.substring(open, end))) return true;
    from = end;
  }
}

/// [tag] (an element's start tag, without its closing `>`) with
/// `android:<name>="<value>"`: the existing value replaced, or the attribute
/// added on a line of its own after the last attribute (inline for a
/// one-line tag).
String _setAttribute(String tag, String name, String value, String nl) {
  final pattern = _attribute(name);
  if (pattern.hasMatch(tag)) {
    return tag.replaceFirst(pattern, 'android:$name="$value"');
  }
  final trimmed = tag.trimRight();
  final trailing = tag.substring(trimmed.length);
  if (!trimmed.contains('\n')) {
    return '$trimmed android:$name="$value"$trailing';
  }
  // A multi-line tag: one more line, indented like the last attribute line.
  final lastLine = trimmed.substring(trimmed.lastIndexOf('\n') + 1);
  final indent = RegExp(r'^[ \t]*').firstMatch(lastLine)![0]!;
  return '$trimmed$nl${indent}android:$name="$value"$trailing';
}

/// The whitespace before [index] on its line ('' if anything else is there).
String _indentOf(String text, int index) {
  var start = index;
  while (start > 0 && (text[start - 1] == ' ' || text[start - 1] == '\t')) {
    start--;
  }
  return start == 0 || text[start - 1] == '\n'
      ? text.substring(start, index)
      : '';
}

String _deepLinkFilter(String indent, String nl) => <String>[
      '$indent<intent-filter>',
      '$indent    <action android:name="android.intent.action.VIEW"/>',
      '$indent    <category android:name="android.intent.category.DEFAULT"/>',
      '$indent    <category android:name="android.intent.category.BROWSABLE"/>',
      '$indent    <data android:scheme="perch" android:host="connect"/>',
      '$indent</intent-filter>',
    ].join(nl);

const String _networkState = 'android.permission.ACCESS_NETWORK_STATE';

final RegExp _manifestTag = RegExp(r'<manifest(?=[\s>/])');

final RegExp _networkStatePermission = RegExp(
  '<uses-permission\\b[^>]*android:name[ \\t]*=[ \\t]*'
  '("${RegExp.escape(_networkState)}"|\'${RegExp.escape(_networkState)}\')',
);

/// Adds `<uses-permission android:name="android.permission.ACCESS_NETWORK_
/// STATE"/>` to the manifest (before `<application>`, on a line of its own),
/// unless the manifest already has it outside comments. The shell follows
/// the network with `ConnectivityManager`, which needs it. Everything else
/// is left as it was; patching twice is patching once.
///
/// Throws [PatchException] (`permission`) if there is no `<manifest>`.
String patchNetworkStatePermission(String manifest) {
  final comments = _comment.allMatches(manifest).toList();
  bool inComment(int index) =>
      comments.any((c) => index >= c.start && index < c.end);
  Match? first(RegExp pattern, [int start = 0]) {
    for (final m in pattern.allMatches(manifest, start)) {
      if (!inComment(m.start)) return m;
    }
    return null;
  }

  final root = first(_manifestTag);
  if (root == null) {
    throw const PatchException('permission', 'no <manifest> element found');
  }
  if (first(_networkStatePermission) != null) return manifest;

  final nl = manifest.contains('\r\n') ? '\r\n' : '\n';
  const element = '<uses-permission android:name="$_networkState"/>';
  final application = first(_applicationTag, root.end);
  if (application != null) {
    final indent = _indentOf(manifest, application.start);
    final lineStart = application.start - indent.length;
    final ownLine = lineStart == 0 || manifest[lineStart - 1] == '\n';
    if (ownLine) {
      // A line of its own, just above <application>, at its indentation.
      return '${manifest.substring(0, lineStart)}$indent$element$nl'
          '${manifest.substring(lineStart)}';
    }
    return '${manifest.substring(0, application.start)}$element'
        '${manifest.substring(application.start)}';
  }
  // No <application>: right after the <manifest> start tag.
  final tagEnd = manifest.indexOf('>', root.end);
  if (tagEnd == -1 || manifest[tagEnd - 1] == '/') {
    throw const PatchException('permission', 'the <manifest> element is empty');
  }
  return '${manifest.substring(0, tagEnd + 1)}$nl    $element'
      '${manifest.substring(tagEnd + 1)}';
}

final RegExp _builtInKotlinLine = RegExp(
  r'^[ \t]*android\.builtInKotlin[ \t]*[=:][ \t]*(.*?)[ \t]*$',
);

/// Whether `gradle.properties` text turns AGP's built-in Kotlin off: the last
/// active `android.builtInKotlin` line has the value `false` (any case).
bool builtInKotlinDisabled(String gradleProperties) {
  bool? disabled;
  for (final raw in gradleProperties.split('\n')) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    final trimmed = line.trimLeft();
    if (trimmed.startsWith('#') || trimmed.startsWith('!')) continue;
    final match = _builtInKotlinLine.firstMatch(line);
    if (match == null) continue;
    disabled = match[1]!.toLowerCase() == 'false';
  }
  return disabled ?? false;
}

const String _kotlinAndroid = 'org.jetbrains.kotlin.android';

final RegExp _libraryCallback = RegExp(
  r'''pluginManager\.withPlugin\(\s*(?:"com\.android\.library"|'com\.android\.library')\s*\)\s*\{''',
);

final RegExp _appliesKotlinAndroid = RegExp(
  r'''pluginManager\.apply\s*\(?\s*(?:"org\.jetbrains\.kotlin\.android"|'org\.jetbrains\.kotlin\.android')''',
);

final RegExp _evaluationDependsOn = RegExp(r'\bevaluationDependsOn\b');
final RegExp _subprojects = RegExp(r'\bsubprojects\s*\{');

/// [text] with its `//` and `/* */` comments blanked out (same offsets).
String _blankGradleComments(String text) => text.replaceAllMapped(
      RegExp(r'/\*[\s\S]*?\*/|//[^\n]*'),
      (m) => m[0]!.replaceAll(RegExp(r'[^\n]'), ' '),
    );

/// Makes the Kotlin plugin apply to every Android library of the shell, by
/// adding to the root `android/build.gradle(.kts)`:
/// ```
/// subprojects {
///     pluginManager.withPlugin("com.android.library") {
///         pluginManager.apply("org.jetbrains.kotlin.android")
///     }
/// }
/// ```
/// (the same text works in both DSLs). With AGP 9 and
/// `android.builtInKotlin=false` (Flutter 3.44+ templates), plugins that
/// apply `kotlin-android` only for AGP < 9 and then call `kotlin { }` (jni,
/// patrol) would otherwise have no Kotlin plugin.
///
/// The block goes before the `subprojects` block that calls
/// `evaluationDependsOn` (Flutter evaluates the plugin projects while it
/// evaluates `:app`, so the callback must be registered first), else at the
/// end. Every original line is kept; a file that already has such a callback
/// (outside comments) is returned as it is.
String patchApplyKotlinToLibraries(
  String rootBuildGradle, {
  required bool kotlinDsl,
}) {
  final text = rootBuildGradle;
  final active = _blankGradleComments(text);
  if (_hasKotlinLibraryCallback(active)) return text;

  final nl = text.contains('\r\n') ? '\r\n' : '\n';
  final block = <String>[
    'subprojects {',
    '    pluginManager.withPlugin("com.android.library") {',
    '        pluginManager.apply("$_kotlinAndroid")',
    '    }',
    '}',
  ].join(nl);

  final depends = _evaluationDependsOn.firstMatch(active);
  if (depends != null) {
    // The `subprojects {` that opens the block holding it.
    Match? opener;
    for (final m in _subprojects.allMatches(active)) {
      if (m.start > depends.start) break;
      opener = m;
    }
    if (opener != null) {
      final lineStart = text.lastIndexOf('\n', opener.start) + 1;
      return '${text.substring(0, lineStart)}$block$nl'
          '${text.substring(lineStart)}';
    }
  }
  if (text.isEmpty) return '$block$nl';
  final body = text.endsWith('\n') ? text : '$text$nl';
  return '$body$nl$block$nl';
}

/// Whether [active] (comments blanked) has a `com.android.library` callback
/// that applies the Kotlin Android plugin.
bool _hasKotlinLibraryCallback(String active) {
  for (final m in _libraryCallback.allMatches(active)) {
    // The callback's body, up to its matching brace.
    var depth = 1;
    var i = m.end;
    while (i < active.length && depth > 0) {
      final c = active[i];
      if (c == '{') depth++;
      if (c == '}') depth--;
      i++;
    }
    if (_appliesKotlinAndroid.hasMatch(active.substring(m.end, i))) {
      return true;
    }
  }
  return false;
}

// The key and separator of an active `org.gradle.jvmargs` line.
final RegExp _jvmArgsKey = RegExp(
  r'^([ \t]*org\.gradle\.jvmargs[ \t]*[=:])(.*)$',
  multiLine: true,
);

// A whole `-Xmx<size>[unit]` token.
final RegExp _xmxToken = RegExp(r'(^|\s)-Xmx(\d+)([kKmMgG]?)(?=\s|$)');

const int _maxGradleHeapBytes = 4 * 1024 * 1024 * 1024;

int _heapBytes(int amount, String unit) {
  switch (unit.toLowerCase()) {
    case 'g':
      return amount * 1024 * 1024 * 1024;
    case 'm':
      return amount * 1024 * 1024;
    case 'k':
      return amount * 1024;
    default:
      return amount;
  }
}

/// Caps the Gradle daemon heap (`-Xmx` in `org.gradle.jvmargs`) at 4G in
/// `gradle.properties` text.
///
/// Newer `flutter create` templates ask for `-Xmx8G`, which fails or swaps
/// on smaller machines; the shell builds fine with 4G. Values at or below
/// 4G, commented-out lines and other properties are left alone, and nothing
/// is added when there is no `-Xmx`.
String capGradleJvmArgs(String properties) {
  return properties.replaceAllMapped(_jvmArgsKey, (line) {
    final value = line[2]!.replaceAllMapped(_xmxToken, (token) {
      final bytes = _heapBytes(int.parse(token[2]!), token[3]!);
      return bytes > _maxGradleHeapBytes ? '${token[1]}-Xmx4G' : token[0]!;
    });
    return '${line[1]}$value';
  });
}

final RegExp _javaHomeKey = RegExp(r'^[ \t]*org\.gradle\.java\.home[ \t]*[=:]');

/// Sets `org.gradle.java.home` in `gradle.properties` text to [javaHome].
///
/// Backslashes become forward slashes (Gradle accepts `C:/Java/jdk17`, and a
/// backslash is an escape character in properties files). An existing active
/// line is replaced in place and any duplicates are dropped; otherwise the
/// line is appended. Commented-out lines are kept.
///
/// Throws [PatchException] if [javaHome] is empty or spans lines.
String setGradleJavaHome(String properties, String javaHome) {
  final path = javaHome.trim().replaceAll(r'\', '/');
  if (path.isEmpty || path.contains('\n') || path.contains('\r')) {
    throw PatchException('javaHome', 'invalid Java home "$javaHome"');
  }
  final entry = 'org.gradle.java.home=$path';
  final newline = properties.contains('\r\n') ? '\r\n' : '\n';

  final lines = properties.split('\n');
  final out = <String>[];
  var placed = false;
  for (final line in lines) {
    if (!_javaHomeKey.hasMatch(line)) {
      out.add(line);
    } else if (!placed) {
      out.add(line.endsWith('\r') ? '$entry\r' : entry);
      placed = true;
    }
    // Later duplicates are dropped.
  }
  if (placed) return out.join('\n');

  // Append on its own line, never glued to an unterminated last line.
  final body = properties.isEmpty || properties.endsWith('\n')
      ? properties
      : '$properties$newline';
  return '$body$entry$newline';
}
