import 'dart:convert';

/// Returns Dart source declaring the shell template [files] as one constant.
///
/// The files (relative path -> content) are stored as base64 of their
/// UTF-8 JSON encoding, with keys sorted so the output is deterministic.
/// Decode the literal with [decodeShellTemplate].
String generateShellTemplateSource(Map<String, String> files) {
  final sorted = <String, String>{
    for (final key in files.keys.toList()..sort()) key: files[key]!,
  };
  final encoded = base64Encode(utf8.encode(jsonEncode(sorted)));
  return '// GENERATED FILE. Do not edit by hand.\n'
      '//\n'
      '// The Perch shell template: base64 of a UTF-8 JSON object mapping\n'
      '// relative paths to file contents.\n'
      '\n'
      "const String kShellTemplate = '$encoded';\n";
}

/// Decodes a template literal produced by [generateShellTemplateSource].
///
/// Throws [FormatException] if [encoded] isn't such a literal.
Map<String, String> decodeShellTemplate(String encoded) {
  final decoded = jsonDecode(utf8.decode(base64Decode(encoded)));
  if (decoded is! Map) {
    throw const FormatException('shell template is not a JSON object');
  }
  final files = <String, String>{};
  decoded.forEach((Object? path, Object? content) {
    if (path is! String || content is! String) {
      throw const FormatException('shell template entries must be strings');
    }
    files[path] = content;
  });
  return files;
}
