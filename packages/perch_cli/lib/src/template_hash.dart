import 'dart:convert';

// FNV-1a, 64-bit. Dart VM ints are 64-bit two's complement and multiplication
// wraps modulo 2^64, which is exactly FNV's arithmetic. The offset basis is
// above 2^63, so the literal denotes its two's-complement (negative) value.
const int _fnvOffsetBasis = 0xcbf29ce484222325;
const int _fnvPrime = 0x100000001b3;

/// An incremental FNV-1a 64 hash whose result is the first 8 of the 16
/// zero-padded lowercase hex digits of the final state.
class Fnv1a64 {
  int _hash = _fnvOffsetBasis;

  /// Feeds one byte.
  void add(int byte) {
    _hash ^= byte;
    _hash *= _fnvPrime;
  }

  /// Feeds [bytes] in order.
  void addAll(Iterable<int> bytes) => bytes.forEach(add);

  /// The first 8 hex digits of the state.
  String get hex8 =>
      // The high 32 bits are the first 8 of the 16 hex digits. `>>>` keeps
      // the sign bit from smearing into them.
      (_hash >>> 32).toRadixString(16).padLeft(8, '0');
}

/// [Fnv1a64] over the UTF-8 bytes of [text].
String fnv1a64Hex8(String text) => (Fnv1a64()..addAll(utf8.encode(text))).hex8;

/// Returns an 8-hex-digit fingerprint of shell template [files].
///
/// FNV-1a (64-bit) over, for each entry sorted by path: the UTF-8 bytes of
/// the path, a 0x00 byte, the UTF-8 bytes of the content and a 0x00 byte.
/// The result is the first 8 digits of the final state as 16 zero-padded,
/// lowercase hex digits. The separators keep `{'ab': 'c'}` and
/// `{'a': 'bc'}` apart.
String shellTemplateHash(Map<String, String> files) {
  final hash = Fnv1a64();
  for (final path in files.keys.toList()..sort()) {
    hash
      ..addAll(utf8.encode(path))
      ..add(0)
      ..addAll(utf8.encode(files[path]!))
      ..add(0);
  }
  return hash.hex8;
}

/// The version of how perch turns the template into a shell (the `flutter
/// create` flags, patches, overlays). Bump it whenever that recipe changes
/// so existing cached and installed shells are rebuilt.
///
/// 2: the generic shell's MainActivity is `singleTask` and opens
/// `perch://connect` links (`patchLauncherIntent`).
/// 3: the generic shell asks for ACCESS_NETWORK_STATE
/// (`patchNetworkStatePermission`).
/// 4: with built-in Kotlin off (AGP 9 templates), every Android library of
/// the shell gets the Kotlin plugin (`patchApplyKotlinToLibraries`).
const int kShellRecipeVersion = 4;

/// The 8-hex-digit key of a shell build: [shellTemplateHash] of the template
/// [files] plus a synthetic `__recipe__` -> [kShellRecipeVersion] entry, and,
/// only when non-empty, `__plugins__` -> [pluginFingerprint] and
/// `__manifest__` -> [manifestAdditions].
///
/// It names the cache dir and ends the shell's versionName, so a change to
/// the template, the build recipe, the native plugins or the mirrored
/// manifest entries yields a new shell. Without extras it is unchanged from
/// the plain key.
String shellBuildKey(
  Map<String, String> files, {
  String pluginFingerprint = '',
  String manifestAdditions = '',
}) =>
    shellTemplateHash(<String, String>{
      ...files,
      '__recipe__': '$kShellRecipeVersion',
      if (pluginFingerprint.isNotEmpty) '__plugins__': pluginFingerprint,
      if (manifestAdditions.isNotEmpty) '__manifest__': manifestAdditions,
    });
