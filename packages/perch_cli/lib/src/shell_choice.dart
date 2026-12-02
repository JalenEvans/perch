import 'dart:io';

import 'package:xml/xml.dart';

import 'manifest.dart';
import 'paths.dart';
import 'source_mask.dart';

/// Which shell runs a project.
enum ShellKind {
  /// The prebuilt Perch shell (Flutter only, plus mergeable plugins).
  generic,

  /// A shell built from the project's own Android app.
  project,
}

/// What `--shell` asked for.
enum ShellPreference {
  /// Let [chooseShell] decide.
  auto,

  /// Always the generic shell.
  generic,

  /// Always the project shell.
  project,
}

/// Why [chooseShell] picked a shell.
enum ShellReason {
  /// Kotlin/Java sources beyond the stock MainActivity.
  nativeSources,

  /// MainActivity extends `FlutterFragmentActivity`.
  customActivity,

  /// `<application android:name>` is a custom Application class.
  customApplication,

  /// Services, receivers, providers, aliases or extra activities.
  manifestComponents,

  /// Mirrored manifest entries (meta-data, permissions, features, queries)
  /// that refer to a project resource or a manifest placeholder.
  manifestResources,

  /// A plugin that needs the project's own identity or activity.
  identityPlugin,

  /// A `hook/` directory (native assets build hooks).
  hookDir,

  /// Core library desugaring is enabled.
  gradleDesugaring,

  /// Product flavors are defined.
  gradleFlavors,

  /// Manifest placeholders are set.
  gradlePlaceholders,

  /// `--shell generic` was given.
  forcedGeneric,

  /// `--shell project` was given.
  forcedProject,
}

/// The shell chosen for a project, and why.
class ShellChoice {
  /// Creates a choice.
  const ShellChoice(this.kind, this.reasons);

  /// The chosen shell.
  final ShellKind kind;

  /// Why; empty for an automatic generic choice.
  final List<ShellReason> reasons;

  @override
  String toString() =>
      'ShellChoice(${kind.name}, ${reasons.map((r) => r.name).join(', ')})';
}

/// Plugins that only work in a shell carrying the project's own app identity
/// (package name and signing, e.g. for OAuth clients or Firebase) or its own
/// FragmentActivity.
const List<String> kProjectShellPluginNames = <String>[
  'firebase_auth',
  'firebase_core',
  'firebase_messaging',
  'google_sign_in',
  'google_sign_in_android',
  'local_auth',
  'local_auth_android',
];

/// The [ShellPreference] named [value] (`auto`, `generic` or `project`), or
/// null for anything else.
ShellPreference? parseShellPreference(String value) {
  for (final p in ShellPreference.values) {
    if (p.name == value) return p;
  }
  return null;
}

/// Picks the shell for the project at [projectDir].
///
/// With [preference] `generic` or `project` that shell is forced. Otherwise
/// the project shell is chosen when the project has anything the generic
/// shell can't carry: native sources beyond the stock MainActivity, a
/// `FlutterFragmentActivity`, a custom Application class or extra manifest
/// components, mirrored manifest entries that refer to project resources or
/// placeholders, one of [kProjectShellPluginNames] among [pluginNames], a
/// `hook/` directory, or core library desugaring, product flavors or
/// manifest placeholders in the app's Gradle file. Never throws; a project
/// without an `android/` dir gets the generic shell.
ShellChoice chooseShell(
  String projectDir, {
  ShellPreference preference = ShellPreference.auto,
  List<String> pluginNames = const <String>[],
}) {
  if (preference == ShellPreference.generic) {
    return const ShellChoice(
      ShellKind.generic,
      <ShellReason>[ShellReason.forcedGeneric],
    );
  }
  if (preference == ShellPreference.project) {
    return const ShellChoice(
      ShellKind.project,
      <ShellReason>[ShellReason.forcedProject],
    );
  }

  final reasons = <ShellReason>{};
  try {
    _checkSources(projectDir, reasons);
    _checkManifests(projectDir, reasons);
    _checkGradle(projectDir, reasons);
    if (Directory('$projectDir/hook').existsSync()) {
      reasons.add(ShellReason.hookDir);
    }
  } on FileSystemException {
    // Unreadable project: decide on what was readable.
  }
  if (pluginNames.any(kProjectShellPluginNames.contains)) {
    reasons.add(ShellReason.identityPlugin);
  }
  return reasons.isEmpty
      ? const ShellChoice(ShellKind.generic, <ShellReason>[])
      : ShellChoice(ShellKind.project, reasons.toList());
}

// A stock activity: `class X : FlutterActivity()` with an empty or no body,
// once comments, package and imports are gone.
final RegExp _trivialKotlin = RegExp(
  r'^\s*(?:(?:public|open|internal)\s+)*class\s+\w+\s*:\s*'
  r'(?:io\.flutter\.embedding\.android\.)?'
  r'(FlutterActivity|FlutterFragmentActivity)\s*\(\s*\)\s*(?:\{\s*\})?\s*$',
);
final RegExp _trivialJava = RegExp(
  r'^\s*(?:(?:public|final)\s+)*class\s+\w+\s+extends\s+'
  r'(?:io\.flutter\.embedding\.android\.)?'
  r'(FlutterActivity|FlutterFragmentActivity)\s*\{\s*\}\s*$',
);
final RegExp _packageOrImport = RegExp(
  r'^[ \t]*(?:package|import)\s+[\w.*]+(?:\s+as\s+\w+)?\s*;?[ \t]*$',
  multiLine: true,
);

void _checkSources(String projectDir, Set<ShellReason> reasons) {
  final src = Directory('$projectDir/android/app/src');
  if (!src.existsSync()) return;
  for (final entity in src.listSync(recursive: true, followLinks: false)) {
    if (entity is! File) continue;
    final path = entity.path;
    final kotlin = path.endsWith('.kt');
    final java = path.endsWith('.java');
    if (!kotlin && !java) continue;
    if (path.endsWith('/GeneratedPluginRegistrant.java') ||
        path.endsWith(r'\GeneratedPluginRegistrant.java')) {
      continue;
    }
    final text = decodeFileText(entity.readAsBytesSync());
    final code = maskSource(text).replaceAll(_packageOrImport, '');
    final trivial =
        (kotlin ? _trivialKotlin : _trivialJava).firstMatch(code.trim());
    if (trivial == null) {
      reasons.add(ShellReason.nativeSources);
    } else if (trivial[1] == 'FlutterFragmentActivity') {
      reasons.add(ShellReason.customActivity);
    }
  }
}

const String _androidNs = 'http://schemas.android.com/apk/res/android';

const Set<String> _allowedApplications = <String>{
  r'${applicationName}',
  'io.flutter.app.FlutterApplication',
  'android.app.Application',
};

void _checkManifests(String projectDir, Set<ShellReason> reasons) {
  final src = Directory('$projectDir/android/app/src');
  if (!src.existsSync()) return;
  var activities = 0;
  for (final set in src.listSync(followLinks: false).whereType<Directory>()) {
    final file = File('${set.path}/AndroidManifest.xml');
    if (!file.existsSync()) continue;
    final text = file.readAsStringSync();
    final XmlDocument doc;
    try {
      doc = XmlDocument.parse(text);
    } on XmlException {
      // Can't tell what it declares: the project shell is the safe choice.
      reasons.add(ShellReason.manifestComponents);
      continue;
    }
    try {
      if (projectOnlyManifestEntries(text).isNotEmpty) {
        reasons.add(ShellReason.manifestResources);
      }
    } on ManifestException {
      // Not a <manifest>: nothing the generic shell would mirror anyway.
    }
    for (final app in doc.rootElement.childElements) {
      if (app.name.local != 'application') continue;
      final name = app.getAttribute('name', namespace: _androidNs) ??
          app.getAttribute('android:name');
      if (name != null &&
          name.isNotEmpty &&
          !_allowedApplications.contains(name)) {
        reasons.add(ShellReason.customApplication);
      }
      for (final component in app.childElements) {
        switch (component.name.local) {
          case 'activity':
            activities++;
            break;
          case 'service':
          case 'receiver':
          case 'provider':
          case 'activity-alias':
            reasons.add(ShellReason.manifestComponents);
            break;
        }
      }
    }
  }
  if (activities > 1) reasons.add(ShellReason.manifestComponents);
}

final RegExp _desugaring =
    RegExp(r'\b(?:isC|c)oreLibraryDesugaringEnabled\s*=?\s*true\b');
final RegExp _flavors = RegExp(r'\bproductFlavors\b');
final RegExp _placeholders = RegExp(r'\bmanifestPlaceholders\b');

void _checkGradle(String projectDir, Set<ShellReason> reasons) {
  for (final name in <String>['build.gradle.kts', 'build.gradle']) {
    final file = File('$projectDir/android/app/$name');
    if (!file.existsSync()) continue;
    final code = maskSource(file.readAsStringSync());
    if (_desugaring.hasMatch(code)) reasons.add(ShellReason.gradleDesugaring);
    if (_flavors.hasMatch(code)) reasons.add(ShellReason.gradleFlavors);
    if (_placeholders.hasMatch(code)) {
      reasons.add(ShellReason.gradlePlaceholders);
    }
  }
}
