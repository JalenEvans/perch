import 'shell_version.dart';

/// [text] a phone (or a hand-edited file) controls, made safe to print: every
/// control character (C0, DEL, C1), line and paragraph separator, bidi
/// override and isolate (U+202A-202E, U+2066-2069), zero-width mark
/// (U+200B-200F) and U+FEFF becomes `?`, so no escape sequence or reordering
/// reaches the terminal; everything else (accents, CJK, emoji) stays.
String sanitizeForTerminal(String text) {
  final out = StringBuffer();
  for (final rune in text.runes) {
    out.write(_unsafe(rune) ? '?' : String.fromCharCode(rune));
  }
  return out.toString();
}

bool _unsafe(int c) =>
    c < 0x20 ||
    (c >= 0x7f && c <= 0x9f) ||
    c == 0x2028 ||
    c == 0x2029 ||
    (c >= 0x202a && c <= 0x202e) ||
    (c >= 0x2066 && c <= 0x2069) ||
    (c >= 0x200b && c <= 0x200f) ||
    c == 0xfeff;

/// A phone as perch names it to people: `<model> (<appId>, project|generic
/// shell, seen <age>)`, leaving out what is unknown (the kind comes from the
/// `-p`/`-t` end of [shellVersionName]); the bare [model] when there is
/// nothing to add. The age (by [now]): `just now` under a minute, then
/// `N min ago`, `N h ago` under a day, else `N d ago`.
String deviceLabel({
  required String model,
  required String shellVersionName,
  String? appId,
  DateTime? lastSeen,
  required DateTime now,
}) {
  // The model is the phone's own text.
  model = sanitizeForTerminal(model);
  final kind = parseProjectBuildId(shellVersionName) != null
      ? 'project shell'
      : parseShellBuildId(shellVersionName) != null
          ? 'generic shell'
          : null;
  final parts = <String>[
    if (appId != null) appId,
    if (kind != null) kind,
    if (lastSeen != null) 'seen ${_age(now.difference(lastSeen))}',
  ];
  if (appId == null && kind == null) return model;
  return '$model (${parts.join(', ')})';
}

String _age(Duration age) {
  if (age < const Duration(minutes: 1)) return 'just now';
  if (age < const Duration(hours: 1)) return '${age.inMinutes} min ago';
  if (age < const Duration(days: 1)) return '${age.inHours} h ago';
  return '${age.inDays} d ago';
}
