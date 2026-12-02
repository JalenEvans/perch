import 'dart:convert';
import 'dart:io';

/// Lexical path helpers (no file system access), `/`-separated.

final RegExp _drive = RegExp(r'^[A-Za-z]:[\\/]');

/// Whether [path] is absolute: `/x`, `\x` or `C:\x` / `C:/x`.
bool isAbsolutePath(String path) =>
    path.startsWith('/') || path.startsWith(r'\') || _drive.hasMatch(path);

/// Normalizes [path] lexically: collapses `//`, resolves `.` and `..`, drops
/// a trailing separator. `..` above an absolute root stays at the root.
/// Backslashes count as separators; the result uses `/`.
String normalizePath(String path) {
  var prefix = '';
  var rest = path.replaceAll(r'\', '/');
  final drive = RegExp(r'^[A-Za-z]:/').firstMatch(rest);
  if (drive != null) {
    prefix = rest.substring(0, 2);
    rest = rest.substring(2);
  }
  final absolute = rest.startsWith('/');
  final out = <String>[];
  for (final segment in rest.split('/')) {
    if (segment.isEmpty || segment == '.') continue;
    if (segment == '..') {
      if (out.isNotEmpty && out.last != '..') {
        out.removeLast();
      } else if (!absolute) {
        out.add('..');
      }
      continue;
    }
    out.add(segment);
  }
  final joined = out.join('/');
  if (absolute) return '$prefix/$joined';
  return joined.isEmpty ? '.' : '$prefix$joined';
}

/// [path] made absolute against [base] and normalized; an absolute [path]
/// is only normalized.
String absolutePath(String path, {required String base}) =>
    isAbsolutePath(path) ? normalizePath(path) : normalizePath('$base/$path');

/// Reads every file under [root] into a map of `/`-separated paths relative
/// to [root] -> content, skipping those [exclude] says to skip (given the
/// relative path; a directory is checked before its contents). A missing
/// [root] gives an empty map. Never throws for unreadable entries.
///
/// Content is decoded as UTF-8, or as Latin-1 when it isn't valid UTF-8, so
/// binary files are still hashed by their exact bytes.
Map<String, String> readFileTree(
  String root, {
  bool Function(String relative)? exclude,
}) {
  final files = <String, String>{};
  final dir = Directory(root);
  if (!dir.existsSync()) return files;

  void walk(Directory current, String prefix) {
    List<FileSystemEntity> entries;
    try {
      entries = current.listSync(followLinks: false);
    } on FileSystemException {
      return;
    }
    for (final entity in entries) {
      final name = entity.path.split(RegExp(r'[/\\]')).last;
      final relative = prefix.isEmpty ? name : '$prefix/$name';
      if (exclude != null && exclude(relative)) continue;
      if (entity is Directory) {
        walk(entity, relative);
      } else if (entity is File) {
        try {
          files[relative] = decodeFileText(entity.readAsBytesSync());
        } on FileSystemException {
          // Unreadable: leave it out.
        }
      }
    }
  }

  walk(dir, '');
  return files;
}

/// [bytes] as text: UTF-8 if valid, else Latin-1 (one char per byte, so
/// distinct bytes stay distinct).
String decodeFileText(List<int> bytes) {
  try {
    return utf8.decode(bytes);
  } on FormatException {
    return latin1.decode(bytes);
  }
}
