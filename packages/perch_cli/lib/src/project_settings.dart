import 'dart:convert';
import 'dart:io';

import 'package:yaml/yaml.dart';

import 'android_ids.dart' show gradleFlavorNames;
import 'host_env.dart';
import 'paths.dart';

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

/// The key of [projectDir] in projects.json: its absolute, normalized path.
String projectKey(String projectDir) =>
    normalizePath(Directory(projectDir).absolute.path);

/// The settings in [file], or empty when it is missing or broken.
Map<String, Object?> _read(String file) {
  try {
    final f = File(file);
    if (!f.existsSync()) return <String, Object?>{};
    final json = jsonDecode(f.readAsStringSync());
    return json is Map<String, Object?> ? json : <String, Object?>{};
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
/// broken file is replaced). Throws [FileSystemException].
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
  if (option != null) return ResolvedFlavor(option);
  final saved =
      projectsFile == null ? null : savedFlavor(projectsFile, projectDir);
  if (saved != null) return ResolvedFlavor(saved);
  final fromPubspec = _defaultFlavor(projectDir);
  if (fromPubspec != null) return ResolvedFlavor(fromPubspec);
  final flavors = _gradleFlavors(projectDir);
  if (flavors.isEmpty) return const ResolvedFlavor(null);
  if (flavors.length == 1) return ResolvedFlavor(flavors.single);
  return ResolvedFlavor(
    null,
    'The app has several flavors (${flavors.join(', ')}) and none is chosen '
    'for this project. Choose one once, in the project: `perch setup --wifi '
    '--flavor <${flavors.join('|')}>` (or set `default-flavor` under '
    '`flutter:` in pubspec.yaml).',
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

List<String> _gradleFlavors(String projectDir) {
  for (final name in <String>['build.gradle.kts', 'build.gradle']) {
    final file = File('$projectDir/android/app/$name');
    try {
      if (file.existsSync()) return gradleFlavorNames(file.readAsStringSync());
    } on FileSystemException {
      return const <String>[];
    }
  }
  return const <String>[];
}
