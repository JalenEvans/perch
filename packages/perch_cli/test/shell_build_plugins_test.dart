import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// The generic shell with the project's plugins.
///
/// When the project's `.flutter-plugins-dependencies` lists native Android
/// plugins, after `flutter create` and the overlay the build writes
/// `generateShellPubspec(template pubspec, pinned)` as the shell's
/// pubspec.yaml, `absolutizeLockPaths(project pubspec.lock)` as its
/// pubspec.lock and `mergeProjectManifest(...)` into its main manifest, then
/// the build runner runs `flutter pub get` (cwd = the build dir) BEFORE
/// `flutter build apk`. The cache key is `shellBuildKey(template,
/// pluginFingerprint:, manifestAdditions:)`.
///
/// "Manifest additions" are relative to the shell: when merging the project's
/// manifest changes nothing, the additions are `''` (so a stock project keeps
/// the plain key). `pub get` runs only when there are plugins; manifest-only
/// additions change the key and the manifest but need no `pub get`.
///
/// The build's manifest steps, in order: the label patch, the merge of the
/// project's additions, then the launcher patch (the deep link and singleTask;
/// see launcher_manifest_test.dart). [shellManifestAfterLabel] is the shell
/// between the first two steps, [shellManifestAfterPatch] what a build with no
/// additions writes.
String shellManifestAfterLabel(ShellRig rig) => patchManifestLabel(
      fixtureText('templates/${rig.sdk.version}/AndroidManifest.xml.tmpl')
          .replaceAll('{{projectName}}', 'perch_shell'),
    );

String shellManifestAfterPatch(ShellRig rig) => patchNetworkStatePermission(
      patchLauncherIntent(shellManifestAfterLabel(rig)),
    );

List<PinnedPlugin> pinnedFor(Directory project) {
  final plugins = File('${project.path}/.flutter-plugins-dependencies');
  final lock = File('${project.path}/pubspec.lock');
  if (!plugins.existsSync() || !lock.existsSync()) return <PinnedPlugin>[];
  return pinPlugins(
    parseAndroidPlugins(plugins.readAsStringSync()),
    parsePubspecLock(lock.readAsStringSync()),
    projectDir: project.path,
  );
}

String projectManifestOf(Directory project) =>
    File('${project.path}/android/app/src/main/AndroidManifest.xml')
        .readAsStringSync();

/// The cache key the build must use for [project].
String expectedKey(ShellRig rig, Directory project) {
  final shell = shellManifestAfterLabel(rig);
  final merged = mergeProjectManifest(
    shellManifest: shell,
    projectManifest: projectManifestOf(project),
  );
  final additions =
      merged == shell ? '' : manifestAdditions(projectManifestOf(project));
  return shellBuildKey(
    shellTemplate,
    pluginFingerprint: pluginFingerprint(pinnedFor(project)),
    manifestAdditions: additions,
  );
}

const String cameraPermission =
    '<uses-permission android:name="android.permission.CAMERA"/>\n    ';

Future<ShellRig> rigFor(Directory project, {TestSdk sdk = sdk3500}) async {
  final rig = await ShellRig.create(sdk: sdk);
  rig.buildKey = expectedKey(rig, project);
  return rig;
}

List<String> argsOf(Call c) => c.arguments;

void main() {
  group('no plugins, no manifest additions: nothing changes', () {
    test('no pub get, the plain key, the plain call list', () async {
      final project = makeProject();
      final rig = await rigFor(project);
      expect(rig.buildKey, buildKey8);

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(
        rig.builds.map((c) => c.arguments.first).toList(),
        <String>['create', 'build'],
      );
      expect(rig.atBuild['pubspec.yaml'], shellTemplate['pubspec.yaml']);
      expect(
        rig.atBuild[rig.manifestPath],
        shellManifestAfterPatch(rig),
        reason: 'the manifest is only patched, not merged',
      );
    });

    test('a project with no .flutter-plugins-dependencies file at all',
        () async {
      final project = makeProject();
      expect(
        File('${project.path}/.flutter-plugins-dependencies').existsSync(),
        isFalse,
      );
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);
      expect(rig.builds.any((c) => c.arguments.first == 'pub'), isFalse);
    });

    test('only non-native android plugins count as none', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final file = File('${project.path}/.flutter-plugins-dependencies');
      final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
      final android =
          (json['plugins']! as Map<String, Object?>)['android']! as List;
      for (final plugin in android) {
        (plugin as Map<String, Object?>)['native_build'] = false;
      }
      file.writeAsStringSync(jsonEncode(json));
      final rig = await rigFor(project);
      expect(rig.buildKey, buildKey8);

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds.any((c) => c.arguments.first == 'pub'), isFalse);
    });

    test('a Dart-only edit does not change the key (cache hit)', () async {
      final project = makeProject();
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);
      File('${project.path}/lib/main.dart').writeAsStringSync('// edited\n');
      final callsBefore = rig.builds.length;

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds, hasLength(callsBefore), reason: 'cache hit');
    });
  });

  group('native plugins', () {
    test('create, pub get, then build, in that order', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(
        rig.builds.map((c) => c.arguments.first).toList(),
        <String>['create', 'pub', 'build'],
      );
      final pubGet = rig.builds[1];
      expect(pubGet.executable, '${rig.sdkRoot}/bin/flutter');
      expect(pubGet.arguments, <String>['pub', 'get']);
      expect(pubGet.workingDirectory, rig.buildDir);
    });

    test('a manual build does not claim the flutter lock for pub get',
        () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);
      expect(
        rig.builds[1].environment?['FLUTTER_ALREADY_LOCKED'],
        isNot('true'),
      );
    });

    test('pubspec.yaml is the template extended with the pinned plugins',
        () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);

      expect(
        rig.atPubGet['pubspec.yaml'],
        generateShellPubspec(
            shellTemplate['pubspec.yaml']!, pinnedFor(project)),
      );
      expect(
          rig.atPubGet['pubspec.yaml'], contains('shared_preferences_android'));
      expect(rig.atBuild['pubspec.yaml'], rig.atPubGet['pubspec.yaml']);
    });

    test('pubspec.lock is the project lock with path entries absolutized',
        () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);

      final projectLock =
          File('${project.path}/pubspec.lock').readAsStringSync();
      expect(
        rig.atPubGet['pubspec.lock'],
        absolutizeLockPaths(projectLock, projectDir: project.path),
      );
      expect(rig.atBuild['pubspec.lock'], rig.atPubGet['pubspec.lock']);
    });

    test('the files are written before pub get runs, not after', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);
      expect(rig.atPubGet['pubspec.yaml'], isNotNull);
      expect(rig.atPubGet['pubspec.lock'], isNotNull);
      expect(rig.atPubGet[rig.gradlePath], isNotNull,
          reason: 'the gradle file was already patched');
    });

    test('the build is named after the plugin-aware key', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      expect(rig.buildKey, isNot(buildKey8));
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);

      expect(
        rig.builds.last.arguments,
        contains(
          '--build-name=${rig.sdk.version}-perch-${rig.sdk.rev12}-'
          't${rig.buildKey}',
        ),
      );
      expect(rig.builds.first.arguments.last, rig.buildDir);
      expect(File(rig.apkPath).existsSync(), isTrue);
    });

    test('the key is shellBuildKey with the plugin fingerprint', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      expect(
        rig.buildKey,
        shellBuildKey(
          shellTemplate,
          pluginFingerprint: pluginFingerprint(pinnedFor(project)),
        ),
      );
    });

    test('the second run is a cache hit', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);
      final built = rig.builds.length;

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds, hasLength(built));
      expect(rig.outLines, contains(rig.apkPath));
    });

    test('a changed plugin pin builds a different shell', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      await rig.goProject(<String>['shell', 'build'], projectDir: project.path);
      final firstDir = rig.buildDir;
      final firstBuilds = rig.builds.length;

      // The same plugin version republished: another sha256 in the lock.
      final lock = File('${project.path}/pubspec.lock');
      final text = lock.readAsStringSync();
      final at = text.indexOf('  shared_preferences_android:\n');
      expect(at, isNonNegative);
      final shaLine = RegExp(r'sha256: "?[0-9a-f]{64}"?').matchAsPrefix(
        text,
        text.indexOf('sha256:', at),
      );
      expect(shaLine, isNotNull);
      lock.writeAsStringSync(
        text.replaceRange(shaLine!.start, shaLine.end, 'sha256: "${'f' * 64}"'),
      );
      rig.buildKey = expectedKey(rig, project);
      expect(rig.buildDir, isNot(firstDir));

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds.length, greaterThan(firstBuilds),
          reason: 'a new key is a cache miss');
      expect(Directory(firstDir).existsSync(), isTrue);
    });
  });

  group('manifest additions', () {
    test('a permission only: manifest merged, new key, no pub get', () async {
      final project = makeProject(
        const ProjectSpec(manifestExtras: cameraPermission),
      );
      final rig = await rigFor(project);
      expect(rig.buildKey, isNot(buildKey8));

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.builds.any((c) => c.arguments.first == 'pub'), isFalse);
      expect(
        rig.atBuild[rig.manifestPath],
        patchNetworkStatePermission(
          patchLauncherIntent(
            mergeProjectManifest(
              shellManifest: shellManifestAfterLabel(rig),
              projectManifest: projectManifestOf(project),
            ),
          ),
        ),
      );
      expect(
          rig.atBuild[rig.manifestPath], contains('android.permission.CAMERA'));
      expect(rig.atBuild['pubspec.yaml'], shellTemplate['pubspec.yaml']);
    });

    test('the key follows manifestAdditions', () async {
      final project = makeProject(
        const ProjectSpec(manifestExtras: cameraPermission),
      );
      final rig = await rigFor(project);
      expect(
        rig.buildKey,
        shellBuildKey(
          shellTemplate,
          manifestAdditions: manifestAdditions(projectManifestOf(project)),
        ),
      );
    });

    test('another permission is another shell', () async {
      final a = makeProject(
        const ProjectSpec(manifestExtras: cameraPermission),
      );
      final b = makeProject(
        const ProjectSpec(
          manifestExtras: '<uses-permission '
              'android:name="android.permission.RECORD_AUDIO"/>\n    ',
        ),
      );
      final rigA = await rigFor(a);
      final rigB = await rigFor(b);
      expect(rigA.buildKey, isNot(rigB.buildKey));
    });

    test('plugins and manifest additions together', () async {
      final project = makeProject(
        const ProjectSpec(plugins: true, manifestExtras: cameraPermission),
      );
      final rig = await rigFor(project);
      expect(
        rig.buildKey,
        shellBuildKey(
          shellTemplate,
          pluginFingerprint: pluginFingerprint(pinnedFor(project)),
          manifestAdditions: manifestAdditions(projectManifestOf(project)),
        ),
      );

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(
        rig.builds.map((c) => c.arguments.first).toList(),
        <String>['create', 'pub', 'build'],
      );
      expect(
        rig.atPubGet[rig.manifestPath],
        contains('android.permission.CAMERA'),
        reason: 'merged before pub get',
      );
    });
  });

  group('older Flutter (3.10.6) project files', () {
    test('the 3.10.6 plugin file and lock work the same way', () async {
      final project = makeProject(
        const ProjectSpec(plugins: true, pluginSet: 'hello-3.10.6'),
      );
      final rig = await rigFor(project, sdk: sdk3106);

      final code = await rig.goProject(
        <String>['shell', 'build', '--java-home', '/jdk17/home'],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(
        rig.builds.map((c) => c.arguments.first).toList(),
        <String>['create', 'pub', 'build'],
      );
      expect(
        rig.atPubGet['pubspec.yaml'],
        generateShellPubspec(
            shellTemplate['pubspec.yaml']!, pinnedFor(project)),
      );
      expect(pinnedFor(project).map((p) => p.name).toList(), <String>[
        'path_provider_android',
        'shared_preferences_android',
        'url_launcher_android',
      ]);
    });
  });

  group('plugin errors', () {
    test('pub get fails: exit 1, no build, no stamp, lock released', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      rig.pubGetExit = 1;

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(
        rig.builds.map((c) => c.arguments.first).toList(),
        <String>['create', 'pub'],
      );
      expect(rig.stampExists, isFalse);
      expect(rig.err.toString(), isNotEmpty);
      expect(File(rig.lockPath).existsSync(), isFalse);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
    });

    test('pub get throws ProcessException: exit 1, no throw', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final rig = await rigFor(project);
      rig.pubGetThrows = true;

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a plugin missing from pubspec.lock: exit 1 naming it, no flutter run',
        () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final lock = File('${project.path}/pubspec.lock');
      // Drop url_launcher_android from the lock.
      final text = lock.readAsStringSync();
      final start = text.indexOf('  url_launcher_android:');
      final end = text.indexOf('  url_launcher_ios:');
      expect(start, isNonNegative);
      lock.writeAsStringSync(text.replaceRange(start, end, ''));
      final rig = await ShellRig.create();

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('url_launcher_android'));
      expect(rig.builds, isEmpty);
      expect(File(rig.lockPath).existsSync(), isFalse);
    });

    test('plugins but no pubspec.lock: exit 1 naming the file', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      File('${project.path}/pubspec.lock').deleteSync();
      final rig = await ShellRig.create();

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('pubspec.lock'));
      expect(rig.builds, isEmpty);
    });

    test('a malformed .flutter-plugins-dependencies: exit 1 naming the file',
        () async {
      final project = makeProject();
      File('${project.path}/.flutter-plugins-dependencies')
          .writeAsStringSync('not json');
      final rig = await ShellRig.create();

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('.flutter-plugins-dependencies'));
      expect(rig.builds, isEmpty);
    });

    test('a malformed project manifest: exit 1 naming the manifest', () async {
      final project = makeProject();
      File('${project.path}/android/app/src/main/AndroidManifest.xml')
          .writeAsStringSync('<manifest');
      final rig = await ShellRig.create();

      final code = await rig.goProject(
        <String>['shell', 'build'],
        projectDir: project.path,
      );
      expect(code, 1);
      expect(rig.err.toString(), contains('AndroidManifest.xml'));
      expect(rig.builds, isEmpty);
    });
  });

  group('install-triggered generic build with plugins', () {
    String dumpFor(String key) =>
        fixtureText('dumpsys/installed.txt').replaceFirst(
          'versionName=0.1.0',
          'versionName=3.50.0-perch-371f77202a73-t$key',
        );

    Future<Directory> bundle() async {
      final dir = await Directory.systemTemp.createTemp('perch_plug_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
      return dir;
    }

    test('a shell built without these plugins is replaced', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      late ShellRig rig;
      final dump = dumpFor(buildKey8);
      rig = await ShellRig.create(
        handler: (call) => call.arguments.contains('dumpsys') ? ok(dump) : null,
      );
      rig.buildKey = expectedKey(rig, project);
      final dir = await bundle();

      final code = await rig.goProject(
        <String>['android', 'install', dir.path],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(
        rig.builds.map((c) => c.arguments.first).toList(),
        <String>['create', 'pub', 'build'],
      );
      for (final call in rig.builds) {
        expect(call.environment?['FLUTTER_ALREADY_LOCKED'], 'true',
            reason: call.arguments.first);
      }
      expect(rig.runnerArgs[1], <String>['install', '-r', '-d', rig.apkPath]);
      expect(rig.runnerArgs.any((a) => a.contains('uninstall')), isFalse);
    });

    test('a shell built with these plugins matches: no build', () async {
      final project = makeProject(const ProjectSpec(plugins: true));
      final probe = await ShellRig.create();
      final key = expectedKey(probe, project);
      final dump = dumpFor(key);
      final rig = await ShellRig.create(
        handler: (call) => call.arguments.contains('dumpsys') ? ok(dump) : null,
      );
      rig.buildKey = key;
      final dir = await bundle();

      final code = await rig.goProject(
        <String>['android', 'install', dir.path],
        projectDir: project.path,
      );
      expect(code, 0);
      expect(rig.builds, isEmpty);
      expect(rig.runnerArgs.any((a) => a.contains('uninstall')), isFalse);
    });
  });
}
