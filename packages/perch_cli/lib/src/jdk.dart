import 'dart:io';

import 'common.dart';
import 'sdk.dart' show FileReader;

// `const String templateDefaultGradleVersion = '7.5';` (the type is optional
// in newer SDKs). The `\s*=` right after the name keeps
// `templateDefaultGradleVersionForModule` from matching.
final RegExp _templateGradleVersion = RegExp(
  r'''^\s*const\s+(?:String\s+)?templateDefaultGradleVersion\s*=\s*'([^']*)'\s*;''',
  multiLine: true,
);

final RegExp _gradleVersion = RegExp(r'^(\d+)(?:\.(\d+))?(?:\.(\d+))?$');

// `distributionUrl=…/gradle-<version>-(all|bin).zip` (`\:` escapes allowed).
final RegExp _distributionLine =
    RegExp(r'^\s*distributionUrl\s*[=:]\s*(.*?)\s*$', multiLine: true);
final RegExp _distributionVersion =
    RegExp(r'(?:^|/)gradle-(\d[^/]*?)-(?:all|bin)\.zip$');

/// The Gradle version of the first active `distributionUrl` in a
/// `gradle-wrapper.properties` [properties] text, or null.
String? parseGradleVersion(String properties) {
  for (final line in _distributionLine.allMatches(properties)) {
    // Properties escapes: `\:` -> `:` and so on.
    final url = line[1]!.replaceAllMapped(RegExp(r'\\(.)'), (m) => m[1]!);
    if (url.isEmpty) continue;
    final version = _distributionVersion.firstMatch(url);
    return version?[1];
  }
  return null;
}

/// Whether a project's Gradle wrapper (its [properties] text) needs JDK 17:
/// true below Gradle 8.4, false from 8.4 on, null when the file is null or
/// the version unknown. Same rule as [templateNeedsJdk17].
bool? gradleWrapperNeedsJdk17(String? properties) {
  if (properties == null) return null;
  final version = parseGradleVersion(properties);
  if (version == null) return null;
  final numbers = RegExp(r'^(\d+)(?:\.(\d+))?').firstMatch(version);
  if (numbers == null) return null;
  final major = int.parse(numbers[1]!);
  final minor = int.parse(numbers[2] ?? '0');
  return major < 8 || (major == 8 && minor < 4);
}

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

// `JAVA_VERSION="17"`, `"17.0.9"`, `"17.0.1+12"`... on its own line of a
// JDK's `release` file. `17` must be followed by the quote, a dot or a plus,
// so 170, 17abc and 1.17 don't count.
final RegExp _jdk17Release = RegExp(
  r'^JAVA_VERSION="17(?:[.+][^"\r\n]*)?"[ \t]*\r?$',
  multiLine: true,
);

String? _readFromDisk(String path) {
  try {
    final file = File(path);
    return file.existsSync() ? file.readAsStringSync() : null;
  } on FileSystemException {
    return null;
  }
}

/// Whether the JDK at [home] is a JDK 17, per `JAVA_VERSION` in its
/// `release` file, read through [read].
bool _isJdk17(String home, FileReader read) {
  final release = read('$home/release');
  return release != null && _jdk17Release.hasMatch(release);
}

/// Finds a JDK 17 home, or returns null. Never throws.
///
/// macOS asks `/usr/libexec/java_home -F -v 17` (`-F`: fail rather than fall
/// back to another version). Elsewhere, the candidate is the first non-empty
/// of `JAVA_HOME_17_X64`, `JAVA_HOME_17_ARM64` and `JAVA_HOME_17` in [env]
/// (the convention of CI images and JDK installers); the generic `JAVA_HOME`
/// is ignored, as it says nothing about the version.
///
/// Either way the candidate is only returned if its `<home>/release` file
/// (read through [read], the real file system by default) declares
/// `JAVA_VERSION="17…"`. An invalid candidate gives null; later variables
/// are not tried, since a misconfigured one should be fixed, not hidden.
Future<String?> findJdk17({
  required Map<String, String> env,
  required ProcessRunner runner,
  required String operatingSystem,
  FileReader? read,
}) async {
  final reader = read ?? _readFromDisk;
  String? candidate;
  if (operatingSystem == 'macos') {
    final ProcessResult result;
    try {
      result = await runner(
        '/usr/libexec/java_home',
        <String>['-F', '-v', '17'],
      );
    } on ProcessException {
      return null;
    }
    if (result.exitCode != 0) return null;
    final home = '${result.stdout}'.trim();
    candidate = home.isEmpty ? null : home;
  } else {
    for (final key in <String>[
      'JAVA_HOME_17_X64',
      'JAVA_HOME_17_ARM64',
      'JAVA_HOME_17',
    ]) {
      final home = env[key];
      if (home != null && home.isNotEmpty) {
        candidate = home;
        break;
      }
    }
  }
  if (candidate == null) return null;
  return _isJdk17(candidate, reader) ? candidate : null;
}
