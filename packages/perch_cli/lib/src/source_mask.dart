/// Masks comments (and optionally string literals) in Kotlin, Java or Groovy
/// source with spaces, keeping newlines and the text's length, so regexes
/// run on the masked text find only real code, and their offsets map
/// straight back onto the original.
///
/// Understands `//` and `/* */` comments (nested, as in Kotlin), and string
/// literals in `"…"`, `'…'`, `"""…"""` and `'''…'''` with backslash escapes.
/// When [maskStrings] is false, literals are kept verbatim (so their
/// contents can be read) but still never mistaken for comments.
String maskSource(String source, {bool maskStrings = true}) {
  final out = StringBuffer();
  final n = source.length;
  var i = 0;

  void blank(int from, int to) {
    for (var k = from; k < to; k++) {
      out.write(source[k] == '\n' ? '\n' : ' ');
    }
  }

  bool startsAt(int at, String token) => source.startsWith(token, at);

  while (i < n) {
    if (startsAt(i, '//')) {
      final end = source.indexOf('\n', i);
      final stop = end == -1 ? n : end;
      blank(i, stop);
      i = stop;
    } else if (startsAt(i, '/*')) {
      var depth = 1;
      var j = i + 2;
      while (j < n && depth > 0) {
        if (startsAt(j, '/*')) {
          depth++;
          j += 2;
        } else if (startsAt(j, '*/')) {
          depth--;
          j += 2;
        } else {
          j++;
        }
      }
      blank(i, j);
      i = j;
    } else if (startsAt(i, '"""') || startsAt(i, "'''")) {
      final quote = source.substring(i, i + 3);
      final end = source.indexOf(quote, i + 3);
      final stop = end == -1 ? n : end + 3;
      _emitString(out, source, i, stop, maskStrings);
      i = stop;
    } else if (source[i] == '"' || source[i] == "'") {
      final quote = source[i];
      var j = i + 1;
      while (j < n && source[j] != quote && source[j] != '\n') {
        j += source[j] == r'\' ? 2 : 1;
      }
      final stop = j < n && source[j] == quote ? j + 1 : j;
      _emitString(out, source, i, stop, maskStrings);
      i = stop;
    } else {
      out.write(source[i]);
      i++;
    }
  }
  return out.toString();
}

void _emitString(
  StringBuffer out,
  String source,
  int from,
  int to,
  bool mask,
) {
  final end = to > source.length ? source.length : to;
  if (!mask) {
    out.write(source.substring(from, end));
    return;
  }
  for (var k = from; k < end; k++) {
    out.write(source[k] == '\n' ? '\n' : ' ');
  }
}
