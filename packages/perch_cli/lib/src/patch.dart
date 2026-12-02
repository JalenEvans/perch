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

  /// Which patch failed: `applicationId`, `namespace`, `minSdk`, `label` or
  /// `javaHome`.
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
