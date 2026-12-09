import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

import 'android_ids.dart' show gradleFlavorNames;
import 'host_env.dart';
import 'paths.dart';
import 'source_mask.dart';

/// `<home>/.perch/projects.json`, perch's per-project settings (`HOME`, or
/// `USERPROFILE` on Windows); null when the home directory is unknown.
String? projectsFilePath({
  required Map<String, String> environment,
  required String operatingSystem,
}) {
  final name = operatingSystem == 'windows' ? 'USERPROFILE' : 'HOME';
  final home = envValue(environment, name, operatingSystem: operatingSystem);
  return home == null ? null : '$home/.perch/projects.json';
}

/// The key of [projectDir] in projects.json: its absolute, normalized path
/// with `/` separators. Backslashes count as separators whatever the host
/// (a key written by hand on Windows matches), and an absolute path with
/// them is not taken as relative to the working directory.
String projectKey(String projectDir) => isAbsolutePath(projectDir)
    ? normalizePath(projectDir)
    : absolutePath(projectDir, base: Directory.current.path);

/// The settings in [file], by normalized key ([projectKey]), or empty when it
/// is missing or broken. Two keys that name the same project (`C:\a\b` and
/// `C:/a/b`) collapse into one: the LAST in file order wins, so the entry
/// written or edited most recently below the others is the one used.
Map<String, Object?> _read(String file) {
  try {
    final f = File(file);
    if (!f.existsSync()) return <String, Object?>{};
    final json = jsonDecode(f.readAsStringSync());
    if (json is! Map<String, Object?>) return <String, Object?>{};
    return <String, Object?>{
      for (final entry in json.entries) projectKey(entry.key): entry.value,
    };
  } on FormatException {
    return <String, Object?>{};
  } on FileSystemException {
    return <String, Object?>{};
  }
}

/// The flavor saved for [projectDir] in [file], or null.
String? savedFlavor(String file, String projectDir) {
  final entry = _read(file)[projectKey(projectDir)];
  final flavor = entry is Map ? entry['flavor'] : null;
  return flavor is String && flavor.isNotEmpty ? flavor : null;
}

/// Saves [flavor] for [projectDir] in [file], keeping the other projects (a
/// broken file is replaced). The file is rewritten with normalized keys
/// (see [_read] for keys that collapse). Throws [FileSystemException].
void saveFlavor(String file, String projectDir, String flavor) {
  final settings = _read(file);
  final key = projectKey(projectDir);
  final entry = settings[key];
  settings[key] = <String, Object?>{
    if (entry is Map) ...entry.cast<String, Object?>(),
    'flavor': flavor,
  };
  final f = File(file)..parent.createSync(recursive: true);
  final temp = File('$file.tmp-$pid');
  temp.writeAsStringSync(
      '${const JsonEncoder.withIndent('  ').convert(settings)}\n');
  temp.renameSync(f.path);
}

/// The project's flavor for `perch wifi install`, or why there is none.
class ResolvedFlavor {
  /// Creates a result.
  const ResolvedFlavor(this.flavor, [this.problem]);

  /// The flavor; null when the app has none.
  final String? flavor;

  /// What to tell the user when it can't be chosen.
  final String? problem;
}

/// The flavor of the project at [projectDir]: [option] (`--flavor`), else the
/// one saved in [projectsFile] (`perch setup --wifi --flavor`), else the
/// pubspec's `flutter: default-flavor`, else the only product flavor of the
/// app's Gradle file. Several flavors and none chosen is a problem listing
/// them.
ResolvedFlavor resolveProjectFlavor(
  String projectDir, {
  required String? option,
  required String? projectsFile,
}) {
  // What the user asked for this run is taken as it is.
  if (option != null) return ResolvedFlavor(option);
  final texts = _gradleTexts(projectDir);
  final flavors = _flavorsIn(texts);
  // With several dimensions a build is named by a combination (devFree):
  // the names found are its parts, so a remembered choice can't be judged.
  final combined = _dimensionsIn(texts).length > 1;
  final choose = '`perch setup --wifi --flavor <${flavors.join('|')}>`';

  // A remembered choice must still be one of the app's flavors (when any
  // are found): a renamed flavor would only fail later, less clearly.
  ResolvedFlavor checked(String flavor, String from) {
    if (combined || flavors.isEmpty || flavors.contains(flavor)) {
      return ResolvedFlavor(flavor);
    }
    return ResolvedFlavor(
      null,
      'The flavor "$flavor" ($from) is not one of the app\'s flavors '
      '(${flavors.join(', ')}). Choose one in the project: $choose.',
    );
  }

  final saved =
      projectsFile == null ? null : savedFlavor(projectsFile, projectDir);
  if (saved != null) {
    return checked(saved, 'saved by `perch setup --wifi --flavor`');
  }
  final fromPubspec = _defaultFlavor(projectDir);
  if (fromPubspec != null) {
    return checked(fromPubspec, '`default-flavor` in pubspec.yaml');
  }
  if (flavors.isEmpty) return const ResolvedFlavor(null);
  if (flavors.length == 1) return ResolvedFlavor(flavors.single);
  return ResolvedFlavor(
    null,
    'The app has several flavors (${flavors.join(', ')}) and none is chosen '
    'for this project. Choose one once, in the project: $choose (or set '
    '`default-flavor` under `flutter:` in pubspec.yaml).',
  );
}

String? _defaultFlavor(String projectDir) {
  try {
    final file = File('$projectDir/pubspec.yaml');
    if (!file.existsSync()) return null;
    final yaml = loadYaml(file.readAsStringSync());
    final flutter = yaml is YamlMap ? yaml['flutter'] : null;
    final flavor = flutter is YamlMap ? flutter['default-flavor'] : null;
    return flavor is String && flavor.isNotEmpty ? flavor : null;
  } on YamlException {
    return null;
  } on FileSystemException {
    return null;
  }
}

/// The `*.gradle` and `*.gradle.kts` files directly in `android/app/` and
/// `android/` of [projectDir], in that order (each sorted), as text; a file
/// that can't be read, or isn't text, is skipped.
List<String> _gradleTexts(String projectDir) {
  final texts = <String>[];
  for (final dir in <String>['android/app', 'android']) {
    final directory = Directory('$projectDir/$dir');
    final List<File> files;
    try {
      if (!directory.existsSync()) continue;
      files = directory
          .listSync(followLinks: false)
          .whereType<File>()
          .where((f) =>
              f.path.endsWith('.gradle') || f.path.endsWith('.gradle.kts'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
    } on FileSystemException {
      continue;
    }
    for (final file in files) {
      try {
        texts.add(file.readAsStringSync());
      } on FileSystemException {
        // Unreadable: skipped.
      } on FormatException {
        // Not text: skipped.
      }
    }
  }
  return texts;
}

/// The product flavors of the project's Android app: those of every
/// `*.gradle` and `*.gradle.kts` file directly in `android/app/` and in
/// `android/` (flavors often live in an `apply from:` file), joined in that
/// order without repeats. Comments are ignored.
List<String> gradleFlavorsOf(String projectDir) =>
    _flavorsIn(_gradleTexts(projectDir));

List<String> _flavorsIn(List<String> texts) {
  final flavors = <String>[];
  for (final text in texts) {
    for (final name in gradleFlavorNames(text)) {
      if (!flavors.contains(name)) flavors.add(name);
    }
  }
  return flavors;
}

final RegExp _dimensionsStatement = RegExp(r'\bflavorDimensions\b([^\n]*)');
final RegExp _quoted = RegExp(r'"([^"\n]*)"' "|'([^'\\n]*)'");

/// The flavor dimensions declared in [texts] (comments aside), whatever the
/// syntax: `flavorDimensions "a", "b"`, `flavorDimensions += "a"`,
/// `flavorDimensions += listOf("a", "b")`, `flavorDimensions("a", "b")`,
/// `flavorDimensions.add("a")`.
Set<String> _dimensionsIn(List<String> texts) {
  final dimensions = <String>{};
  for (final text in texts) {
    final code = maskSource(text, maskStrings: false);
    for (final statement in _dimensionsStatement.allMatches(code)) {
      for (final q in _quoted.allMatches(statement[1]!)) {
        final name = q[1] ?? q[2];
        if (name != null && name.isNotEmpty) dimensions.add(name);
      }
    }
  }
  return dimensions;
}
