/// Reading the host's environment the way the host does.

/// The value of the environment variable [name] in [environment], or null
/// when it is absent or empty.
///
/// On Windows, where variable names are case-insensitive (`Path`,
/// `UserProfile`, ...), any case matches; an exact-case match wins. On
/// every other system names are exact.
String? envValue(
  Map<String, String> environment,
  String name, {
  required String operatingSystem,
}) {
  String? nonEmpty(String? value) =>
      value == null || value.isEmpty ? null : value;

  final exact = environment[name];
  if (exact != null || operatingSystem != 'windows') return nonEmpty(exact);
  final wanted = name.toUpperCase();
  for (final entry in environment.entries) {
    if (entry.key.toUpperCase() == wanted) return nonEmpty(entry.value);
  }
  return null;
}
