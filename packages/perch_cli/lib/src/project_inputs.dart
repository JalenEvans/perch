import 'dart:io';

import 'package:yaml/yaml.dart';

import 'manifest.dart';
import 'patch.dart';
import 'plugins.dart';
import 'sdk.dart';

/// The project's plugin list, relative to the project dir.
const String kPluginsFile = '.flutter-plugins-dependencies';

/// The project's main manifest, relative to the project dir.
const String kMainManifest = 'android/app/src/main/AndroidManifest.xml';

/// [path] without trailing separators (a bare root is kept).
String trimTrailingSeparators(String path) {
  final trimmed = path.replaceFirst(RegExp(r'[/\\]+$'), '');
  return trimmed.isEmpty ? path : trimmed;
}

/// Whether the project at [projectDir] is a pub workspace member
/// (`resolution: workspace` in its pubspec.yaml), which perch can't build
/// shells for yet. An unreadable or malformed pubspec is not one.
bool isPubWorkspaceMember(String projectDir) {
  try {
    final file = File('$projectDir/pubspec.yaml');
    if (!file.existsSync()) return false;
    final root = loadYaml(file.readAsStringSync());
    return root is Map && root['resolution'] == 'workspace';
  } on YamlException {
    return false;
  } on FileSystemException {
    return false;
  }
}

/// Writes why a pub workspace member is refused, for [projectDir].
void reportPubWorkspace(String projectDir, StringSink err) {
  err.writeln(
    "pub workspaces aren't supported yet: $projectDir/pubspec.yaml has "
    '`resolution: workspace`.',
  );
}

/// The names of the native Android plugins of the project at [projectDir],
/// for picking a shell. Best effort: an unreadable or malformed plugin file
/// gives none (the build reports it).
List<String> nativePluginNames(String projectDir) {
  final file = File('$projectDir/$kPluginsFile');
  try {
    if (!file.existsSync()) return const <String>[];
    return parseAndroidPlugins(file.readAsStringSync())
        .map((p) => p.name)
        .toList();
  } on FormatException {
    return const <String>[];
  } on FileSystemException {
    return const <String>[];
  }
}

/// The project's native plugins and its lock file text.
class ProjectPlugins {
  /// Creates the result.
  const ProjectPlugins(this.pinned, this.lock);

  /// The native plugins, pinned to the lock; empty without any.
  final List<PinnedPlugin> pinned;

  /// The project's `pubspec.lock` text; null when there are no plugins.
  final String? lock;
}

/// Reads and pins the native Android plugins of the project at
/// [projectDir], from its `.flutter-plugins-dependencies` and
/// `pubspec.lock`. No plugin file means no plugins.
///
/// Returns null after writing a message naming the bad file (or the plugin
/// that can't be pinned) to [err].
ProjectPlugins? readProjectPlugins(String projectDir, StringSink err) {
  final pluginsFile = File('$projectDir/$kPluginsFile');
  final List<AndroidPlugin> plugins;
  try {
    if (!pluginsFile.existsSync()) {
      return const ProjectPlugins(<PinnedPlugin>[], null);
    }
    plugins = parseAndroidPlugins(pluginsFile.readAsStringSync());
  } on FormatException catch (e) {
    err.writeln(
      'Could not read the plugins of the project in ${pluginsFile.path}: '
      '${e.message}. Run `flutter pub get` in the project.',
    );
    return null;
  } on FileSystemException catch (e) {
    err.writeln('Could not read ${pluginsFile.path}: ${e.message}.');
    return null;
  }
  if (plugins.isEmpty) return const ProjectPlugins(<PinnedPlugin>[], null);

  final lockFile = File('$projectDir/pubspec.lock');
  final String lock;
  final List<LockedPackage> locked;
  try {
    if (!lockFile.existsSync()) {
      err.writeln(
        'The project uses native plugins, but ${lockFile.path} is missing. '
        'Run `flutter pub get` in the project.',
      );
      return null;
    }
    lock = lockFile.readAsStringSync();
    locked = parsePubspecLock(lock);
  } on FormatException catch (e) {
    err.writeln('Could not read ${lockFile.path}: ${e.message}.');
    return null;
  } on FileSystemException catch (e) {
    err.writeln('Could not read ${lockFile.path}: ${e.message}.');
    return null;
  }

  try {
    return ProjectPlugins(
      pinPlugins(plugins, locked, projectDir: projectDir),
      lock,
    );
  } on PluginPinException catch (e) {
    err.writeln('Could not pin the plugin ${e.name}: ${e.message}.');
    return null;
  }
}

/// The outcome of reading a project file that may be absent.
class OptionalText {
  const OptionalText._(this.ok, this.text);

  /// Whether reading worked (the file may still be absent).
  final bool ok;

  /// The text; null when the file is absent (or reading failed).
  final String? text;
}

/// Reads [path]: its text, null text when it doesn't exist, or not [ok]
/// after a message to [err] when it exists but can't be read.
OptionalText readOptionalText(String path, StringSink err) {
  final file = File(path);
  try {
    return OptionalText._(
      true,
      file.existsSync() ? file.readAsStringSync() : null,
    );
  } on FileSystemException catch (e) {
    err.writeln('Could not read $path: ${e.message}.');
    return const OptionalText._(false, null);
  }
}

/// The main manifest `flutter create` gives the generic shell for [sdk],
/// with the shell's label patch applied: from the SDK's own app template
/// when it is there, else the current stock template.
///
/// Known before `flutter create` runs, so the shell's build key can say
/// whether the project's manifest adds anything to it.
String stockShellManifest(FlutterSdkInfo sdk) {
  const templates = 'packages/flutter_tools/templates';
  const manifest = 'android.tmpl/app/src/main/AndroidManifest.xml.tmpl';
  var text = _stockManifestTemplate;
  for (final dir in <String>['app', 'app_shared']) {
    final file = File('${sdk.root}/$templates/$dir/$manifest');
    try {
      if (file.existsSync()) {
        final candidate = file
            .readAsStringSync()
            .replaceAll('{{projectName}}', 'perch_shell');
        // Other template tags can't be rendered here; keep the stock one.
        if (!candidate.contains('{{')) text = candidate;
        break;
      }
    } on FileSystemException {
      break;
    }
  }
  if (identical(text, _stockManifestTemplate)) {
    text = text.replaceAll('{{projectName}}', 'perch_shell');
  }
  try {
    return patchManifestLabel(text);
  } on PatchException {
    return text;
  }
}

/// The manifest entries the project at [projectDir] adds to the generic
/// shell ([shellManifest]): `manifestAdditions` of its main manifest, or
/// `''` when merging it into the shell changes nothing and none of its
/// entries were skipped (`projectOnlyManifestEntries`), or it has none.
/// A project with skipped entries keeps its own key, so its shell (built
/// with the skip warnings) isn't shared with a stock project's.
///
/// Returns null after a message naming the manifest when it is malformed.
String? projectManifestAdditions(
  String? projectManifest,
  String shellManifest,
  String projectDir,
  StringSink err,
) {
  if (projectManifest == null) return '';
  try {
    final merged = mergeProjectManifest(
      shellManifest: shellManifest,
      projectManifest: projectManifest,
    );
    final stock = merged == shellManifest &&
        projectOnlyManifestEntries(projectManifest).isEmpty;
    return stock ? '' : manifestAdditions(projectManifest);
  } on ManifestException catch (e) {
    err.writeln(
      'Could not read $projectDir/$kMainManifest: ${e.message}.',
    );
    return null;
  }
}

// flutter create's app manifest (Flutter 3.29 and later), used when the
// SDK's own template can't be read.
const String _stockManifestTemplate = '''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application
        android:label="{{projectName}}"
        android:name="\${applicationName}"
        android:icon="@mipmap/ic_launcher">
        <activity
            android:name=".MainActivity"
            android:exported="true"
            android:launchMode="singleTop"
            android:taskAffinity=""
            android:theme="@style/LaunchTheme"
            android:configChanges="orientation|keyboardHidden|keyboard|screenSize|smallestScreenSize|locale|layoutDirection|fontScale|screenLayout|density|uiMode"
            android:hardwareAccelerated="true"
            android:windowSoftInputMode="adjustResize">
            <!-- Specifies an Android theme to apply to this Activity as soon as
                 the Android process has started. This theme is visible to the user
                 while the Flutter UI initializes. After that, this theme continues
                 to determine the Window background behind the Flutter UI. -->
            <meta-data
              android:name="io.flutter.embedding.android.NormalTheme"
              android:resource="@style/NormalTheme"
              />
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
        <!-- Don't delete the meta-data below.
             This is used by the Flutter tool to generate GeneratedPluginRegistrant.java -->
        <meta-data
            android:name="flutterEmbedding"
            android:value="2" />
    </application>
    <!-- Required to query activities that can process text, see:
         https://developer.android.com/training/package-visibility and
         https://developer.android.com/reference/android/content/Intent#ACTION_PROCESS_TEXT.

         In particular, this is used by the Flutter engine in io.flutter.plugin.text.ProcessTextPlugin. -->
    <queries>
        <intent>
            <action android:name="android.intent.action.PROCESS_TEXT"/>
            <data android:mimeType="text/plain"/>
        </intent>
    </queries>
</manifest>
''';
