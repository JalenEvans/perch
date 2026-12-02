import 'dart:io';

import 'common.dart';

// `const String templateDefaultGradleVersion = '7.5';` (the type is optional
// in newer SDKs). The `\s*=` right after the name keeps
// `templateDefaultGradleVersionForModule` from matching.
final RegExp _templateGradleVersion = RegExp(
  r'''^\s*const\s+(?:String\s+)?templateDefaultGradleVersion\s*=\s*'([^']*)'\s*;''',
  multiLine: true,
);

final RegExp _gradleVersion = RegExp(r'^(\d+)(?:\.(\d+))?(?:\.(\d+))?$');

/// Whether the Android template of a Flutter SDK needs JDK 17, from the SDK's
/// `flutter_tools/lib/src/android/gradle_utils.dart` [source].
///
/// The template's Gradle (`templateDefaultGradleVersion`) can't run on the
/// JDK 21 that newer Android Studios ship before Gradle 8.4, so those
/// templates need JDK 17. Returns null when [source] is null or the version
/// line is missing or malformed.
bool? templateNeedsJdk17(String? source) {
  if (source == null) return null;
  final line = _templateGradleVersion.firstMatch(source);
  if (line == null) return null;
  final version = _gradleVersion.firstMatch(line.group(1)!);
  if (version == null) return null;
  final major = int.parse(version.group(1)!);
  final minor = int.parse(version.group(2) ?? '0');
  return major < 8 || (major == 8 && minor < 4);
}

/// Finds a JDK 17 home, or returns null. Never throws.
///
/// macOS asks `/usr/libexec/java_home -v 17`. Elsewhere, the first non-empty
/// of `JAVA_HOME_17_X64`, `JAVA_HOME_17_ARM64` and `JAVA_HOME_17` in [env]
/// (the convention of CI images and JDK installers) wins. The generic
/// `JAVA_HOME` is ignored: it says nothing about the version.
Future<String?> findJdk17({
  required Map<String, String> env,
  required ProcessRunner runner,
  required String operatingSystem,
}) async {
  if (operatingSystem == 'macos') {
    final ProcessResult result;
    try {
      result = await runner('/usr/libexec/java_home', <String>['-v', '17']);
    } on ProcessException {
      return null;
    }
    if (result.exitCode != 0) return null;
    final home = '${result.stdout}'.trim();
    return home.isEmpty ? null : home;
  }
  for (final key in <String>[
    'JAVA_HOME_17_X64',
    'JAVA_HOME_17_ARM64',
    'JAVA_HOME_17',
  ]) {
    final home = env[key];
    if (home != null && home.isNotEmpty) return home;
  }
  return null;
}
