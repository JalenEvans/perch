import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// Plugins whose `android/build.gradle` applies `kotlin-android` only for
/// AGP < 9 and then calls `kotlin { }` (jni 1.0.1, patrol) fail to build in the
/// generic shell of Flutter 3.44 and newer: the template there is AGP 9 with
/// `android.builtInKotlin=false`, so such a library ends up with no Kotlin
/// plugin ("Could not find method kotlin()"), and Flutter's own safety net is
/// fooled by the indented `apply plugin: 'kotlin-android'`.
///
/// The fix, in `lib/src/patch.dart` (exported by `perch_cli.dart`):
/// - `bool builtInKotlinDisabled(String gradleProperties)`: whether the
///   properties turn built-in Kotlin off: the LAST active (not commented) line
///   `android.builtInKotlin` with the value `false` (any case; `=` or `:`,
///   spaces around, CRLF); absent, `true` or commented out is false;
/// - `String patchApplyKotlinToLibraries(String rootBuildGradle, {required bool
///   kotlinDsl})` adds, once, to the shell's ROOT `android/build.gradle(.kts)`:
///   ```
///   subprojects {
///       pluginManager.withPlugin("com.android.library") {
///           pluginManager.apply("org.jetbrains.kotlin.android")
///       }
///   }
///   ```
///   (the same text in Groovy; the tests pin its tokens, not its layout).
///   Every line of the original stays, in order. The block goes BEFORE the
///   `subprojects` block that calls `evaluationDependsOn` when there is one
///   (Flutter evaluates the plugin projects while it evaluates `:app`, and the
///   callback must be registered before that), else at the end. It is
///   idempotent: a file that already has a `pluginManager.withPlugin(
///   "com.android.library")` (either quote style, not in a comment) that applies
///   `org.jetbrains.kotlin.android` is returned as it is. CRLF text gets CRLF
///   lines; an empty text gets just the block;
/// - `perch shell build` of the GENERIC shell applies it to the generated root
///   build file (`build.gradle.kts` is Kotlin DSL, `build.gradle` Groovy)
///   exactly when `builtInKotlinDisabled` holds for the generated
///   `android/gradle.properties`: that is the 3.44.1 and 3.50.0 templates;
///   the 3.10.6 and 3.29.3 ones (AGP 8, no such line) are left as they are.
///   gradle.properties is not touched by it. The project shell, a copy of the
///   user's own `android/`, is never patched.
///
/// The generic shell's output changes, so `kShellRecipeVersion` is 4.
String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

const String withPlugin = 'pluginManager.withPlugin("com.android.library")';
const String applyKotlin =
    'pluginManager.apply("org.jetbrains.kotlin.android")';

int count(String text, String token) => token.allMatches(text).length;

class Template {
  const Template(this.sdk, this.builtInKotlinOff);
  final TestSdk sdk;
  final bool builtInKotlinOff;
  bool get kts => sdk.kts;
  String get root => fixture(sdk.rootGradleFixture);
  String get properties => fixture(sdk.propertiesFixture);
}

const List<Template> templates = <Template>[
  Template(sdk3106, false),
  Template(sdk3293, false),
  Template(sdk3441, true),
  Template(sdk3500, true),
];

/// Every line of [before] is in [after], in order.
void expectOnlyAdditions(String before, String after) {
  final a = after.split('\n');
  var at = 0;
  for (final line in before.split('\n')) {
    final found = a.indexOf(line, at);
    expect(found, isNot(-1), reason: 'line lost or moved: "$line"');
    at = found + 1;
  }
}

int balance(String text) =>
    '{'.allMatches(text).length - '}'.allMatches(text).length;

void main() {
  group('builtInKotlinDisabled', () {
    test('the real templates', () {
      for (final t in templates) {
        expect(builtInKotlinDisabled(t.properties), t.builtInKotlinOff,
            reason: t.sdk.version);
      }
    });

    test('false, in the spellings Gradle reads', () {
      for (final line in <String>[
        'android.builtInKotlin=false',
        'android.builtInKotlin = false',
        '  android.builtInKotlin=false  ',
        'android.builtInKotlin: false',
        'android.builtInKotlin=FALSE',
        'android.builtInKotlin=False',
        '\tandroid.builtInKotlin\t=\tfalse',
      ]) {
        expect(
            builtInKotlinDisabled('org.gradle.jvmargs=-Xmx4G\n$line\n'), isTrue,
            reason: line);
      }
    });

    test('CRLF', () {
      expect(
          builtInKotlinDisabled(
              'a=b\r\nandroid.builtInKotlin=false\r\nc=d\r\n'),
          isTrue);
    });

    test('no final newline', () {
      expect(builtInKotlinDisabled('android.builtInKotlin=false'), isTrue);
    });

    test('true, absent or commented out is not disabled', () {
      for (final text in <String>[
        '',
        'org.gradle.jvmargs=-Xmx4G\n',
        'android.builtInKotlin=true\n',
        'android.builtInKotlin=TRUE\n',
        '# android.builtInKotlin=false\n',
        '  # android.builtInKotlin=false\n',
        '! android.builtInKotlin=false\n',
        'android.builtInKotlin=\n',
        'android.builtInKotlin\n',
        'android.builtInKotlin=falsey\n',
        'android.builtInKotlin=false2\n',
        'android.builtInKotlinX=false\n',
        'xandroid.builtInKotlin=false\n',
        'android.newDsl=false\n',
      ]) {
        expect(builtInKotlinDisabled(text), isFalse, reason: text);
      }
    });

    test('the last assignment wins', () {
      expect(
        builtInKotlinDisabled(
            'android.builtInKotlin=false\nandroid.builtInKotlin=true\n'),
        isFalse,
      );
      expect(
        builtInKotlinDisabled(
            'android.builtInKotlin=true\nandroid.builtInKotlin=false\n'),
        isTrue,
      );
    });

    test('a value in a comment on the same line does not count', () {
      expect(builtInKotlinDisabled('android.builtInKotlin=true # was false\n'),
          isFalse);
    });
  });

  group('patchApplyKotlinToLibraries', () {
    for (final t in templates) {
      group('the real ${t.sdk.version} root build file', () {
        late String after;
        setUp(() =>
            after = patchApplyKotlinToLibraries(t.root, kotlinDsl: t.kts));

        test('has the block once, with both calls', () {
          expect(count(after, withPlugin), 1);
          expect(count(after, applyKotlin), 1);
          expect(
              after.indexOf(withPlugin), lessThan(after.indexOf(applyKotlin)));
          expect(count(after, 'org.jetbrains.kotlin.android'), 1);
        });

        test('the block is a subprojects block, braces balanced', () {
          final at = after.indexOf(withPlugin);
          final before = after.substring(0, at);
          expect(before.trimRight(), endsWith('{'));
          expect(before.substring(before.lastIndexOf('subprojects')).trim(),
              startsWith('subprojects'));
          expect(balance(after), balance(t.root));
        });

        test('every original line is still there, in order', () {
          expectOnlyAdditions(t.root, after);
          expect(after.length, greaterThan(t.root.length));
        });

        test('is idempotent', () {
          expect(patchApplyKotlinToLibraries(after, kotlinDsl: t.kts), after);
          expect(
            patchApplyKotlinToLibraries(
                patchApplyKotlinToLibraries(t.root, kotlinDsl: t.kts),
                kotlinDsl: t.kts),
            after,
          );
        });

        test('it is before the evaluationDependsOn block, when there is one',
            () {
          if (t.root.contains('evaluationDependsOn')) {
            expect(after.indexOf(withPlugin),
                lessThan(after.indexOf('evaluationDependsOn')));
          } else {
            expect(after, startsWith(t.root.trimRight()));
          }
        });

        test('the original other blocks are intact', () {
          expect(after, contains('allprojects {'));
          expect(after, contains('repositories {'));
          expect(after, contains('google()'));
          expect(
              after,
              contains(t.kts
                  ? 'tasks.register<Delete>("clean")'
                  : 'tasks.register("clean", Delete)'));
        });
      });
    }

    test('the root file of 3.10.6 is Groovy, the others Kotlin DSL', () {
      expect(templates.map((t) => t.kts).toList(),
          <bool>[false, true, true, true]);
    });

    test('both DSLs use the double-quoted calls', () {
      for (final dsl in <bool>[true, false]) {
        final patched =
            patchApplyKotlinToLibraries('allprojects {\n}\n', kotlinDsl: dsl);
        expect(count(patched, withPlugin), 1, reason: 'dsl $dsl');
        expect(count(patched, applyKotlin), 1, reason: 'dsl $dsl');
        expect(patched, contains('subprojects {'));
      }
    });

    test('a file without the evaluationDependsOn block gets it at the end', () {
      const text =
          'allprojects {\n    repositories {\n        google()\n    }\n}\n';
      final patched = patchApplyKotlinToLibraries(text, kotlinDsl: true);
      expect(patched, startsWith(text));
      expect(patched.indexOf(withPlugin), greaterThan(text.length - 1));
    });

    test('a file with no final newline still gets a line of its own', () {
      final patched =
          patchApplyKotlinToLibraries('allprojects {}', kotlinDsl: true);
      expect(patched, startsWith('allprojects {}\n'));
      expect(count(patched, withPlugin), 1);
    });

    test('with the block before evaluationDependsOn in a hand-written file',
        () {
      const text = 'allprojects {}\n'
          'subprojects {\n    project.evaluationDependsOn(":app")\n}\n'
          'tasks.register<Delete>("clean") {}\n';
      final patched = patchApplyKotlinToLibraries(text, kotlinDsl: true);
      expect(patched.indexOf(withPlugin),
          lessThan(patched.indexOf('evaluationDependsOn')));
      expect(patched.indexOf(withPlugin),
          greaterThan(patched.indexOf('allprojects')));
      expectOnlyAdditions(text, patched);
    });

    test('an empty text is just the block', () {
      for (final dsl in <bool>[true, false]) {
        final patched = patchApplyKotlinToLibraries('', kotlinDsl: dsl);
        expect(count(patched, withPlugin), 1);
        expect(count(patched, applyKotlin), 1);
        expect(balance(patched), 0);
        expect(patchApplyKotlinToLibraries(patched, kotlinDsl: dsl), patched);
      }
    });

    group('already there', () {
      test('the same block, either quote style, either DSL', () {
        for (final text in <String>[
          'subprojects {\n    $withPlugin {\n        $applyKotlin\n    }\n}\n',
          "subprojects {\n    pluginManager.withPlugin('com.android.library') {\n"
              "        pluginManager.apply('org.jetbrains.kotlin.android')\n    }\n}\n",
          "subprojects { pluginManager.withPlugin('com.android.library') { "
              "pluginManager.apply 'org.jetbrains.kotlin.android' } }\n",
        ]) {
          for (final dsl in <bool>[true, false]) {
            expect(patchApplyKotlinToLibraries(text, kotlinDsl: dsl), text,
                reason: '$dsl $text');
          }
        }
      });

      test('extra blank lines and a trailing comment do not matter', () {
        final text = 'allprojects {}\n\n// done\nsubprojects {\n'
            '    $withPlugin {\n\n        $applyKotlin // here\n    }\n}\n';
        expect(patchApplyKotlinToLibraries(text, kotlinDsl: true), text);
      });
    });

    group('not counted as there', () {
      test('a commented-out block', () {
        const text =
            '// $withPlugin { $applyKotlin }\n/*\n$withPlugin {\n$applyKotlin\n}\n*/\n'
            'allprojects {}\n';
        final patched = patchApplyKotlinToLibraries(text, kotlinDsl: true);
        expect(patched, isNot(text));
        expect(count(patched, withPlugin), 3,
            reason: '2 in comments + the new one');
        expect(patched, startsWith(text.split('allprojects')[0]));
      });

      test('the Kotlin plugin named somewhere else', () {
        const text = 'buildscript {\n    dependencies {\n'
            '        classpath "org.jetbrains.kotlin:kotlin-gradle-plugin:1.7.10"\n'
            '        classpath("org.jetbrains.kotlin.android:x:1")\n    }\n}\n';
        final patched = patchApplyKotlinToLibraries(text, kotlinDsl: false);
        expect(count(patched, withPlugin), 1);
        expect(count(patched, applyKotlin), 1);
      });

      test('a withPlugin for another plugin', () {
        const text =
            'subprojects {\n    pluginManager.withPlugin("com.android.application") {\n'
            '        pluginManager.apply("org.jetbrains.kotlin.android")\n    }\n}\n';
        final patched = patchApplyKotlinToLibraries(text, kotlinDsl: true);
        expect(count(patched, withPlugin), 1);
        expect(patched, startsWith(text.split('subprojects')[0]));
      });

      test('a library callback that applies something else', () {
        const text = 'subprojects {\n    $withPlugin {\n'
            '        pluginManager.apply("some.other.plugin")\n    }\n}\n';
        final patched = patchApplyKotlinToLibraries(text, kotlinDsl: true);
        expect(count(patched, applyKotlin), 1);
        expect(patched, contains('some.other.plugin'));
      });
    });

    test('CRLF text gets CRLF lines and no bare LF', () {
      final crlf = t3500Root.replaceAll('\n', '\r\n');
      final patched = patchApplyKotlinToLibraries(crlf, kotlinDsl: true);
      expect(RegExp(r'(?<!\r)\n').hasMatch(patched), isFalse);
      expect(count(patched, withPlugin), 1);
      expect(patchApplyKotlinToLibraries(patched, kotlinDsl: true), patched);
    });

    test('LF text stays LF', () {
      expect(
          patchApplyKotlinToLibraries(t3500Root, kotlinDsl: true)
              .contains('\r'),
          isFalse);
    });
  });

  group('the generic shell build', () {
    for (final t in templates) {
      group('SDK ${t.sdk.version}', () {
        test(
            t.builtInKotlinOff
                ? 'the root build file gets the block'
                : 'the root build file is left alone', () async {
          final rig = await ShellRig.create(sdk: t.sdk);
          expect(await rig.go(<String>['shell', 'build']), 0,
              reason: rig.err.toString());
          final root = rig.atBuild[rig.rootGradlePath]!;
          if (t.builtInKotlinOff) {
            expect(root, patchApplyKotlinToLibraries(t.root, kotlinDsl: t.kts));
            expect(count(root, withPlugin), 1);
          } else {
            expect(root, t.root);
            expect(root, isNot(contains('withPlugin')));
          }
        });

        test('gradle.properties is not changed by it', () async {
          final rig = await ShellRig.create(sdk: t.sdk);
          await rig.go(<String>['shell', 'build']);
          expect(rig.atBuild[rig.propertiesPath], t.sdk.expectedProperties);
          expect(rig.atBuild[rig.propertiesPath]!.contains('builtInKotlin'),
              t.builtInKotlinOff);
        });

        test('the other patches are still applied', () async {
          final rig = await ShellRig.create(sdk: t.sdk);
          await rig.go(<String>['shell', 'build']);
          expect(
              rig.atBuild[rig.manifestPath], contains('android:label="Perch"'));
          final gradle = rig.atBuild[rig.gradlePath]!;
          expect(gradle, contains('dev.perch.shell'));
          expect(gradle, isNot(contains('flutter.minSdkVersion')));
        });
      });
    }

    group('it follows gradle.properties, not the SDK', () {
      Future<String> rootOf(
        TestSdk sdk, {
        required String properties,
        String? root,
      }) async {
        final rig = await ShellRig.create(sdk: sdk)
          ..propertiesOverride = properties
          ..rootGradleOverride = root;
        expect(await rig.go(<String>['shell', 'build']), 0,
            reason: rig.err.toString());
        return rig.atBuild[rig.rootGradlePath]!;
      }

      final plain = fixture('templates/3.50.0/root.build.gradle.kts.tmpl');

      test('no builtInKotlin line: untouched (3.50.0 template)', () async {
        expect(await rootOf(sdk3500, properties: 'android.useAndroidX=true\n'),
            plain);
      });

      test('builtInKotlin=true: untouched', () async {
        expect(
          await rootOf(sdk3500, properties: 'android.builtInKotlin=true\n'),
          plain,
        );
      });

      test('commented out: untouched', () async {
        expect(
          await rootOf(sdk3500, properties: '# android.builtInKotlin=false\n'),
          plain,
        );
      });

      test('false after other lines, with spaces and CRLF: patched', () async {
        final root = await rootOf(
          sdk3500,
          properties:
              'android.useAndroidX=true\r\nandroid.builtInKotlin = false\r\n',
        );
        expect(root, patchApplyKotlinToLibraries(plain, kotlinDsl: true));
      });

      test('the last assignment decides', () async {
        expect(
          await rootOf(sdk3500,
              properties:
                  'android.builtInKotlin=false\nandroid.builtInKotlin=true\n'),
          plain,
        );
      });

      test('an AGP 8 template whose properties say false: patched, Groovy',
          () async {
        final groovy = fixture('templates/3.10.6/root.build.gradle.tmpl');
        final root = await rootOf(
          sdk3106,
          properties: 'android.useAndroidX=true\nandroid.builtInKotlin=false\n',
        );
        expect(root, patchApplyKotlinToLibraries(groovy, kotlinDsl: false));
        expect(root, startsWith('buildscript {'));
        expect(count(root, withPlugin), 1);
      });

      test('a Kotlin DSL AGP 8 template whose properties say false: patched',
          () async {
        final kts = fixture('templates/3.29.3/root.build.gradle.kts.tmpl');
        final root = await rootOf(
          sdk3293,
          properties: 'android.builtInKotlin=false\n',
        );
        expect(root, patchApplyKotlinToLibraries(kts, kotlinDsl: true));
      });

      test('a root file that already has the block is not patched twice',
          () async {
        final already = patchApplyKotlinToLibraries(plain, kotlinDsl: true);
        final root = await rootOf(
          sdk3500,
          properties: 'android.builtInKotlin=false\n',
          root: already,
        );
        expect(root, already);
        expect(count(root, withPlugin), 1);
      });
    });

    test(
        'a project with its own Gradle files does not change the generic shell',
        () async {
      final rig = await ShellRig.create(sdk: sdk3500);
      final project = makeProject(const ProjectSpec());
      expect(
        await rig.goProject(<String>['shell', 'build', '--shell', 'generic'],
            projectDir: project.path),
        0,
        reason: rig.err.toString(),
      );
      expect(
        rig.atBuild[rig.rootGradlePath],
        patchApplyKotlinToLibraries(
          fixture('templates/3.50.0/root.build.gradle.kts.tmpl'),
          kotlinDsl: true,
        ),
      );
    });

    test('--java-home does not stop the patch', () async {
      final rig = await ShellRig.create(sdk: sdk3500);
      expect(
        await rig.go(<String>['shell', 'build', '--java-home', '/opt/jdk-17']),
        0,
        reason: rig.err.toString(),
      );
      expect(count(rig.atBuild[rig.rootGradlePath]!, withPlugin), 1);
    });
  });

  group('the project shell is untouched', () {
    test('its copy keeps the user\'s root build file, whatever the properties',
        () async {
      final rig = await ShellRig.create(sdk: sdk3500);
      final project = makeProject(const ProjectSpec(helper: true));
      const root =
          'allprojects {\n    repositories {\n        google()\n    }\n}\n';
      File('${project.path}/android/build.gradle.kts').writeAsStringSync(root);
      File('${project.path}/android/gradle.properties').writeAsStringSync(
          'android.useAndroidX=true\nandroid.builtInKotlin=false\n');
      String? built;
      String? properties;
      rig.onProjectBuild = (cwd) {
        built = File('$cwd/android/build.gradle.kts').readAsStringSync();
        properties = File('$cwd/android/gradle.properties').readAsStringSync();
      };
      expect(
        await rig.goProject(<String>['shell', 'build', '--shell', 'project'],
            projectDir: project.path),
        0,
        reason: rig.err.toString(),
      );
      expect(built, root);
      expect(built, isNot(contains('withPlugin')));
      expect(properties, contains('android.builtInKotlin=false'));
    });

    test('the original project is byte-identical afterwards', () async {
      final rig = await ShellRig.create(sdk: sdk3500);
      final project = makeProject(const ProjectSpec(helper: true));
      final file = File('${project.path}/android/build.gradle.kts')
        ..writeAsStringSync('// the user\'s root file\n');
      File('${project.path}/android/gradle.properties')
          .writeAsStringSync('android.builtInKotlin=false\n');
      final before = file.readAsBytesSync();
      await rig.goProject(<String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path);
      expect(file.readAsBytesSync(), before);
    });
  });

  group('recipe 4', () {
    test('the version is 4', () {
      expect(kShellRecipeVersion, 4);
    });

    test('the rig key is the one of recipe 4', () {
      expect(
        shellBuildKey(shellTemplate),
        buildKey8,
      );
    });
  });
}

String get t3500Root => fixture('templates/3.50.0/root.build.gradle.kts.tmpl');
