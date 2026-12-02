import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// A project dir with an `android/` tree holding [files] (paths relative to
/// the project root).
Directory project(Map<String, String> files) {
  final dir = Directory.systemTemp.createTempSync('perch_native_fp_');
  addTearDown(() => dir.deleteSync(recursive: true));
  files.forEach((path, content) => write(dir, path, content));
  return dir;
}

void write(Directory dir, String path, String content) {
  File('${dir.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

const Map<String, String> baseFiles = <String, String>{
  'android/app/build.gradle': 'apply plugin: "com.android.application"\n',
  'android/settings.gradle': 'include ":app"\n',
  'android/app/src/main/AndroidManifest.xml': '<manifest/>\n',
};

NativeFingerprint fingerprint(
  Directory dir, {
  List<PinnedPlugin> plugins = const <PinnedPlugin>[],
  String engine = '371f77202a73',
  int recipe = 1,
  String? flavor,
}) {
  return computeNativeFingerprint(
    projectDir: dir.path,
    nativePlugins: plugins,
    engineRev12: engine,
    recipeVersion: recipe,
    flavor: flavor,
  );
}

PinnedPlugin hosted(String name, String version, String sha) => PinnedPlugin(
      name: name,
      source: 'hosted',
      version: version,
      hostedUrl: 'https://pub.dev',
      sha256: sha,
    );

final RegExp hex8 = RegExp(r'^[0-9a-f]{8}$');

/// `computeNativeFingerprint` hashes the sources that decide whether a project
/// shell must be rebuilt. `sources` maps:
/// - `android` -> `shellTemplateHash` over `<projectDir>/android/**` (relative
///   to `android/`), without `build/` and `app/build/` dirs, `.gradle/`,
///   `local.properties` and `GeneratedPluginRegistrant.java`;
/// - `plugins` -> `pluginFingerprint(nativePlugins)`;
/// - `engine` -> the engine rev, `recipe` -> the recipe version as text,
///   `flavor` -> the flavor or `''` (all three stored as is).
/// `fp8` is `shellTemplateHash(sources)`.
void main() {
  group('computeNativeFingerprint', () {
    test('sources has exactly the five documented keys', () {
      final fp = fingerprint(project(baseFiles));
      expect(fp.sources.keys.toSet(), <String>{
        'android',
        'plugins',
        'engine',
        'recipe',
        'flavor',
      });
    });

    test('the android source is shellTemplateHash of the files under android/',
        () {
      final fp = fingerprint(project(baseFiles));
      expect(
        fp.sources['android'],
        shellTemplateHash(<String, String>{
          'app/build.gradle': 'apply plugin: "com.android.application"\n',
          'settings.gradle': 'include ":app"\n',
          'app/src/main/AndroidManifest.xml': '<manifest/>\n',
        }),
      );
    });

    test('engine, recipe and flavor are stored as given', () {
      final dir = project(baseFiles);
      final plain = fingerprint(dir);
      expect(plain.sources['engine'], '371f77202a73');
      expect(plain.sources['recipe'], '1');
      expect(plain.sources['flavor'], '');
      final flavored = fingerprint(dir, flavor: 'dev', recipe: 7, engine: 'x');
      expect(flavored.sources['engine'], 'x');
      expect(flavored.sources['recipe'], '7');
      expect(flavored.sources['flavor'], 'dev');
    });

    test('the plugins source is the plugin fingerprint', () {
      final plugins = <PinnedPlugin>[hosted('a', '1.0.0', 'abc')];
      final fp = fingerprint(project(baseFiles), plugins: plugins);
      expect(fp.sources['plugins'], pluginFingerprint(plugins));
      expect(fp.sources['plugins'], '584ea7b4');
    });

    test('fp8 is shellTemplateHash(sources) and 8 lowercase hex characters',
        () {
      final fp = fingerprint(project(baseFiles));
      expect(fp.fp8, shellTemplateHash(fp.sources));
      expect(fp.fp8, matches(hex8));
      expect(fp.sources['android'], matches(hex8));
    });

    test('is deterministic: the same project gives the same fingerprint', () {
      final dir = project(baseFiles);
      expect(fingerprint(dir).fp8, fingerprint(dir).fp8);
      expect(fingerprint(dir).sources, fingerprint(dir).sources);
    });

    test('does not depend on file creation order or modification times', () {
      final a = project(baseFiles);
      final b = project(<String, String>{
        for (final key in baseFiles.keys.toList().reversed)
          key: baseFiles[key]!,
      });
      File('${b.path}/android/settings.gradle')
          .setLastModifiedSync(DateTime.utc(2001, 1, 1));
      expect(fingerprint(a).fp8, fingerprint(b).fp8);
    });

    test('the same project in another directory has the same fingerprint', () {
      expect(
        fingerprint(project(baseFiles)).fp8,
        fingerprint(project(baseFiles)).fp8,
      );
    });

    test('a missing android dir hashes like an empty one', () {
      final fp = fingerprint(project(<String, String>{}));
      expect(fp.sources['android'], shellTemplateHash(<String, String>{}));
    });

    group('changing one source changes only its hash', () {
      List<String> changedBy(Directory dir, void Function() mutate) {
        final before = fingerprint(dir);
        mutate();
        final after = fingerprint(dir);
        expect(after.fp8, isNot(before.fp8));
        return changedSources(before, after);
      }

      test('editing a native source', () {
        final dir = project(baseFiles);
        expect(
          changedBy(
            dir,
            () => write(dir, 'android/app/build.gradle', 'changed\n'),
          ),
          <String>['android'],
        );
      });

      test('adding a native source', () {
        final dir = project(baseFiles);
        expect(
          changedBy(
            dir,
            () => write(dir, 'android/app/src/main/kotlin/Foo.kt', 'x'),
          ),
          <String>['android'],
        );
      });

      test('renaming a native source', () {
        final dir = project(baseFiles);
        expect(
          changedBy(dir, () {
            File('${dir.path}/android/settings.gradle')
                .renameSync('${dir.path}/android/settings2.gradle');
          }),
          <String>['android'],
        );
      });

      test('deleting a native source', () {
        final dir = project(baseFiles);
        expect(
          changedBy(
            dir,
            () => File('${dir.path}/android/settings.gradle').deleteSync(),
          ),
          <String>['android'],
        );
      });

      test('an empty new file counts (the path is part of the hash)', () {
        final dir = project(baseFiles);
        expect(
          changedBy(
              dir, () => write(dir, 'android/app/proguard-rules.pro', '')),
          <String>['android'],
        );
      });

      test('the plugin set', () {
        final dir = project(baseFiles);
        final before = fingerprint(dir);
        final after = fingerprint(
          dir,
          plugins: <PinnedPlugin>[hosted('a', '1.0.0', 'abc')],
        );
        expect(changedSources(before, after), <String>['plugins']);
        expect(after.fp8, isNot(before.fp8));
      });

      test('a plugin version', () {
        final dir = project(baseFiles);
        final before = fingerprint(
          dir,
          plugins: <PinnedPlugin>[hosted('a', '1.0.0', 'abc')],
        );
        final after = fingerprint(
          dir,
          plugins: <PinnedPlugin>[hosted('a', '1.0.1', 'abc')],
        );
        expect(changedSources(before, after), <String>['plugins']);
      });

      test('the engine revision', () {
        final dir = project(baseFiles);
        final before = fingerprint(dir);
        final after = fingerprint(dir, engine: 'cf56914b326e');
        expect(changedSources(before, after), <String>['engine']);
        expect(after.fp8, isNot(before.fp8));
      });

      test('the recipe version', () {
        final dir = project(baseFiles);
        final before = fingerprint(dir);
        final after = fingerprint(dir, recipe: 2);
        expect(changedSources(before, after), <String>['recipe']);
        expect(after.fp8, isNot(before.fp8));
      });

      test('the flavor', () {
        final dir = project(baseFiles);
        final before = fingerprint(dir);
        final after = fingerprint(dir, flavor: 'dev');
        expect(changedSources(before, after), <String>['flavor']);
        expect(after.fp8, isNot(before.fp8));
        expect(
          fingerprint(dir, flavor: 'prod').fp8,
          isNot(fingerprint(dir, flavor: 'dev').fp8),
        );
      });

      test('several at once are all reported, sorted', () {
        final dir = project(baseFiles);
        final before = fingerprint(dir);
        write(dir, 'android/app/build.gradle', 'changed\n');
        final after = fingerprint(dir, engine: 'cf56914b326e', flavor: 'dev');
        expect(
          changedSources(before, after),
          <String>['android', 'engine', 'flavor'],
        );
      });
    });

    test('nothing changed: no changed sources', () {
      final dir = project(baseFiles);
      expect(changedSources(fingerprint(dir), fingerprint(dir)), isEmpty);
    });

    group('files that never count', () {
      void expectNoChange(
        String path, {
        String content = 'x',
        String changed = 'y',
      }) {
        final dir = project(<String, String>{...baseFiles, path: content});
        final before = fingerprint(dir);
        write(dir, path, changed);
        final after = fingerprint(dir);
        expect(after.sources['android'], before.sources['android'],
            reason: path);
        expect(after.fp8, before.fp8, reason: path);
      }

      void expectIgnoredWhenAdded(String path) {
        final dir = project(baseFiles);
        final before = fingerprint(dir);
        write(dir, path, 'build output');
        expect(fingerprint(dir).fp8, before.fp8, reason: path);
      }

      for (final path in <String>[
        'android/build/outputs/apk/debug/app-debug.apk',
        'android/build/reports/problems.html',
        'android/app/build/outputs/flutter-apk/app-debug.apk',
        'android/app/build/intermediates/x.bin',
        'android/.gradle/8.5/checksums/checksums.lock',
        'android/local.properties',
        'android/app/src/main/java/io/flutter/plugins/'
            'GeneratedPluginRegistrant.java',
      ]) {
        test(
            'adding $path changes nothing', () => expectIgnoredWhenAdded(path));
        test('editing $path changes nothing', () => expectNoChange(path));
      }

      test('files outside android/ do not count', () {
        final dir = project(<String, String>{
          ...baseFiles,
          'lib/main.dart': 'one',
          'pubspec.yaml': 'name: x',
        });
        final before = fingerprint(dir);
        write(dir, 'lib/main.dart', 'two');
        write(dir, 'pubspec.yaml', 'name: y');
        write(dir, 'README.md', 'docs');
        expect(fingerprint(dir).fp8, before.fp8);
      });
    });

    group('files that do count', () {
      for (final path in <String>[
        'android/app/src/main/AndroidManifest.xml',
        'android/app/src/debug/AndroidManifest.xml',
        'android/app/src/main/kotlin/com/example/MainActivity.kt',
        'android/app/src/main/res/values/colors.xml',
        'android/gradle.properties',
        'android/gradle/wrapper/gradle-wrapper.properties',
        'android/key.properties',
        'android/app/google-services.json',
        'android/app/proguard-rules.pro',
        // Only the registrant file is special, not similar names.
        'android/app/src/main/java/MyGeneratedPluginRegistrant.java',
        // Only /android/build and /android/app/build are build dirs.
        'android/app/src/main/kotlin/com/example/build/Foo.kt',
        'android/app/local.properties',
      ]) {
        test('$path is part of the android hash', () {
          final dir = project(baseFiles);
          final before = fingerprint(dir);
          write(dir, path, 'content');
          expect(fingerprint(dir).sources['android'],
              isNot(before.sources['android']),
              reason: path);
        });
      }
    });

    test('binary files are hashed by content, without throwing', () {
      final dir = project(baseFiles);
      File('${dir.path}/android/app/debug.keystore')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[0, 159, 146, 150, 255, 254]);
      final before = fingerprint(dir);
      File('${dir.path}/android/app/debug.keystore')
          .writeAsBytesSync(<int>[0, 159, 146, 150, 255, 1]);
      expect(fingerprint(dir).fp8, isNot(before.fp8));
    });
  });

  group('changedSources', () {
    NativeFingerprint of(Map<String, String> sources) =>
        NativeFingerprint(sources);

    test('compares per-source hashes and lists the differing names sorted', () {
      final before = of(<String, String>{'android': '11111111', 'engine': 'a'});
      final after = of(<String, String>{'android': '22222222', 'engine': 'a'});
      expect(changedSources(before, after), <String>['android']);
    });

    test('a source present on one side only counts as changed', () {
      final before = of(<String, String>{'android': '1'});
      final after = of(<String, String>{'android': '1', 'flavor': 'dev'});
      expect(changedSources(before, after), <String>['flavor']);
      expect(changedSources(after, before), <String>['flavor']);
    });

    test('fp8 depends only on the sources', () {
      final a = of(<String, String>{'android': '1', 'engine': 'e'});
      final b = of(<String, String>{'engine': 'e', 'android': '1'});
      expect(a.fp8, b.fp8);
      expect(a.fp8, shellTemplateHash(a.sources));
    });
  });
}
