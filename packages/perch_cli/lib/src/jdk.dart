import 'dart:io';

import 'common.dart';
import 'host_env.dart';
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

final RegExp _javaVersion = RegExp(
  r'^JAVA_VERSION="([^"\r\n]*)"',
  multiLine: true,
);

List<String> _listFromDisk(String directory) {
  try {
    final dir = Directory(directory);
    if (!dir.existsSync()) return const <String>[];
    return dir
        .listSync(followLinks: false)
        .map((e) => e.path.split(RegExp(r'[/\\]')).last)
        .toList();
  } on FileSystemException {
    return const <String>[];
  }
}

bool _existsOnDisk(String path) =>
    FileSystemEntity.typeSync(path) != FileSystemEntityType.notFound;

/// Finds a JDK 17 home, or returns null. Never throws a
/// [ProcessException] (a [runner] that times out may throw what it throws).
///
/// First valid one wins:
/// - macOS: `/usr/libexec/java_home -F -v 17` (`-F`: fail rather than fall
///   back to another version), then the `JAVA_HOME_17*` variables (as
///   below), then Android Studio's JBR
///   (`/Applications/Android Studio.app/Contents/jbr/Contents/Home`);
/// - Linux and Windows: the first non-empty of `JAVA_HOME_17_X64`,
///   `JAVA_HOME_17_x64`, `JAVA_HOME_17_ARM64`, `JAVA_HOME_17_arm64` and
///   `JAVA_HOME_17` in [env] (Windows, whose names match in any case:
///   `_X64`, `_ARM64`, `JAVA_HOME_17`; the convention of CI images and JDK
///   installers; a variable that is set but not a JDK 17
///   gives null, so it gets fixed rather than hidden); then a scan (Linux:
///   `/usr/lib/jvm/*17*`; Windows:
///   `%ProgramFiles%\{Eclipse Adoptium,Microsoft,Zulu,Java}\jdk-17*`), the
///   highest 17.x winning; then Android Studio's JBR (Linux:
///   `/opt/android-studio/jbr`, `$HOME/android-studio/jbr`; Windows:
///   `%ProgramFiles%\Android\Android Studio\jbr`).
///
/// A home from java_home or a variable must have a `release` file declaring
/// `JAVA_VERSION="17…"`; a scanned home or a JBR must also have
/// `bin/javac` (`bin\javac.exe` on Windows), so a JRE never counts. The
/// generic `JAVA_HOME` is ignored, as it says nothing about the version.
/// Files are read through [read], directories listed through [listDir]
/// (entry names) and checked through [fileExists]; all default to the real
/// file system.
Future<String?> findJdk17({
  required Map<String, String> env,
  required ProcessRunner runner,
  required String operatingSystem,
  FileReader? read,
  List<String> Function(String directory)? listDir,
  bool Function(String path)? fileExists,
}) async {
  final reader = read ?? _readFromDisk;
  final list = listDir ?? _listFromDisk;
  final exists = fileExists ?? _existsOnDisk;
  final windows = operatingSystem == 'windows';
  String? variable(String name) =>
      envValue(env, name, operatingSystem: operatingSystem);

  // Inside a home, its own separator: `\` for a Windows-style home.
  String inside(String home, String relative) => windows && home.contains(r'\')
      ? '$home\\${relative.replaceAll('/', r'\')}'
      : '$home/$relative';

  String? releaseOf(String home) => reader(inside(home, 'release'));

  bool says17(String home) {
    final release = releaseOf(home);
    return release != null && _jdk17Release.hasMatch(release);
  }

  bool isJdk(String home) =>
      says17(home) &&
      exists(inside(home, windows ? 'bin/javac.exe' : 'bin/javac'));

  String? firstJdk(List<String> homes) {
    for (final home in homes) {
      if (isJdk(home)) return home;
    }
    return null;
  }

  // The JAVA_HOME_17* variables: the first one set decides (a variable that
  // is set but not a JDK 17 is an answer too: null, so it gets fixed rather
  // than hidden). Returns null when none of them is set.
  // POSIX names are case-sensitive, and runners and installers spell the
  // architecture both ways; Windows matches any case anyway.
  final names = windows
      ? const <String>['JAVA_HOME_17_X64', 'JAVA_HOME_17_ARM64', 'JAVA_HOME_17']
      : const <String>[
          'JAVA_HOME_17_X64',
          'JAVA_HOME_17_x64',
          'JAVA_HOME_17_ARM64',
          'JAVA_HOME_17_arm64',
          'JAVA_HOME_17',
        ];
  ({String? home})? fromVariables() {
    for (final key in names) {
      final home = variable(key);
      if (home != null) return (home: says17(home) ? home : null);
    }
    return null;
  }

  if (operatingSystem == 'macos') {
    try {
      final result = await runner(
        '/usr/libexec/java_home',
        <String>['-F', '-v', '17'],
      );
      final home = '${result.stdout}'.trim();
      if (result.exitCode == 0 && home.isNotEmpty && says17(home)) {
        return home;
      }
    } on ProcessException {
      // No java_home: on to the variables and Android Studio's JBR.
    }
    final set = fromVariables();
    if (set != null) return set.home;
    return firstJdk(const <String>[
      '/Applications/Android Studio.app/Contents/jbr/Contents/Home',
    ]);
  }

  final set = fromVariables();
  if (set != null) return set.home;

  final scanned = <String>[];
  if (windows) {
    final programFiles = variable('ProgramFiles');
    if (programFiles != null) {
      for (final vendor in <String>[
        'Eclipse Adoptium',
        'Microsoft',
        'Zulu',
        'Java',
      ]) {
        final dir = '$programFiles\\$vendor';
        for (final name in list(dir)) {
          if (name.startsWith('jdk-17')) scanned.add('$dir\\$name');
        }
      }
    }
  } else {
    const jvm = '/usr/lib/jvm';
    for (final name in list(jvm)) {
      if (name.contains('17')) scanned.add('$jvm/$name');
    }
  }
  String? best;
  List<int>? bestVersion;
  for (final home in scanned) {
    if (!isJdk(home)) continue;
    final version = _versionOf(releaseOf(home));
    if (best == null || _compareVersions(version, bestVersion!) > 0) {
      best = home;
      bestVersion = version;
    }
  }
  if (best != null) return best;

  if (windows) {
    final programFiles = variable('ProgramFiles');
    return programFiles == null
        ? null
        : firstJdk(<String>['$programFiles\\Android\\Android Studio\\jbr']);
  }
  final home = variable('HOME');
  return firstJdk(<String>[
    '/opt/android-studio/jbr',
    if (home != null) '$home/android-studio/jbr',
  ]);
}

/// The numbers of `JAVA_VERSION` in a `release` [text] (`17.0.12` ->
/// 17, 0, 12); empty when there is none.
List<int> _versionOf(String? text) {
  final match = text == null ? null : _javaVersion.firstMatch(text);
  if (match == null) return const <int>[];
  return RegExp(r'\d+')
      .allMatches(match[1]!)
      .map((m) => int.parse(m[0]!))
      .toList();
}

int _compareVersions(List<int> a, List<int> b) {
  for (var i = 0; i < a.length || i < b.length; i++) {
    final x = i < a.length ? a[i] : 0;
    final y = i < b.length ? b[i] : 0;
    if (x != y) return x.compareTo(y);
  }
  return 0;
}
