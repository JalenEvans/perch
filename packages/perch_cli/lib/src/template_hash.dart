import 'dart:convert';

// FNV-1a, 64-bit. Dart VM ints are 64-bit two's complement and multiplication
// wraps modulo 2^64, which is exactly FNV's arithmetic. The offset basis is
// above 2^63, so the literal denotes its two's-complement (negative) value.
const int _fnvOffsetBasis = 0xcbf29ce484222325;
const int _fnvPrime = 0x100000001b3;

/// Returns an 8-hex-digit fingerprint of shell template [files].
///
/// FNV-1a (64-bit) over, for each entry sorted by path: the UTF-8 bytes of
/// the path, a 0x00 byte, the UTF-8 bytes of the content and a 0x00 byte.
/// The result is the first 8 digits of the final state as 16 zero-padded,
/// lowercase hex digits. The separators keep `{'ab': 'c'}` and
/// `{'a': 'bc'}` apart.
String shellTemplateHash(Map<String, String> files) {
  var hash = _fnvOffsetBasis;
  void add(int byte) {
    hash ^= byte;
    hash *= _fnvPrime;
  }

  for (final path in files.keys.toList()..sort()) {
    utf8.encode(path).forEach(add);
    add(0);
    utf8.encode(files[path]!).forEach(add);
    add(0);
  }
  // The high 32 bits are the first 8 of the 16 hex digits. `>>>` keeps the
  // sign bit from smearing into them.
  return (hash >>> 32).toRadixString(16).padLeft(8, '0');
}

/// The version of how perch turns the template into a shell (the `flutter
/// create` flags, patches, overlays). Bump it whenever that recipe changes
/// so existing cached and installed shells are rebuilt.
const int kShellRecipeVersion = 1;

/// The 8-hex-digit key of a shell build: [shellTemplateHash] of the template
/// [files] plus a synthetic `__recipe__` -> [kShellRecipeVersion] entry.
///
/// It names the cache dir and ends the shell's versionName, so a change to
/// either the template or the build recipe yields a new shell.
String shellBuildKey(Map<String, String> files) => shellTemplateHash(
      <String, String>{...files, '__recipe__': '$kShellRecipeVersion'},
    );
