import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// One of the SDKs whose `flutter create` templates are fixtures.
class Sdk {
  const Sdk(this.version, this.kts);
  final String version;
  final bool kts;

  String get gradleName => kts ? 'build.gradle.kts' : 'build.gradle';
  String get gradleFixture => 'templates/$version/'
      '${kts ? 'build.gradle.kts.tmpl' : 'build.gradle.tmpl'}';
}

const List<Sdk> sdks = <Sdk>[
  Sdk('3.10.6', false),
  Sdk('3.29.3', true),
  Sdk('3.50.0', true),
];

/// A project dir laid out like `flutter create` (kotlin) produced it, from
/// the SDK's real template files. Every test starts from this and changes one
/// thing, so the baseline must choose the generic shell.
Directory freshProject(Sdk sdk) {
  final dir = Directory.systemTemp.createTempSync('perch_choice_');
  addTearDown(() => dir.deleteSync(recursive: true));
  void put(String path, String content) {
    File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  put(
    'android/app/src/main/kotlin/com/example/app/MainActivity.kt',
    fixture('templates/${sdk.version}/MainActivity.kt.tmpl')
        .replaceAll('{{androidIdentifier}}', 'com.example.app'),
  );
  put(
    'android/app/src/main/AndroidManifest.xml',
    fixture('templates/${sdk.version}/AndroidManifest.xml.tmpl')
        .replaceAll('{{projectName}}', 'app'),
  );
  put(
    'android/app/${sdk.gradleName}',
    fixture(sdk.gradleFixture)
        .replaceAll('{{androidIdentifier}}', 'com.example.app'),
  );
  put(
    'android/app/src/debug/AndroidManifest.xml',
    fixture('templates/${sdk.version}/debug.AndroidManifest.xml.tmpl'),
  );
  put(
    'android/app/src/profile/AndroidManifest.xml',
    fixture('templates/${sdk.version}/debug.AndroidManifest.xml.tmpl'),
  );
  return dir;
}

void write(Directory dir, String path, String content) {
  File('${dir.path}/$path')
    ..createSync(recursive: true)
    ..writeAsStringSync(content);
}

void edit(Directory dir, String path, String Function(String) change) {
  final file = File('${dir.path}/$path');
  file.writeAsStringSync(change(file.readAsStringSync()));
}

const String mainKt =
    'android/app/src/main/kotlin/com/example/app/MainActivity.kt';
const String manifest = 'android/app/src/main/AndroidManifest.xml';

/// `chooseShell(projectDir, {preference, pluginNames})` picks the generic or
/// the project shell and says why, as [ShellReason] codes (compared as sets).
void main() {
  for (final sdk in sdks) {
    group('chooseShell on a fresh Flutter ${sdk.version} project', () {
      late Directory dir;
      setUp(() => dir = freshProject(sdk));

      Matcher project(Iterable<ShellReason> reasons) => isA<ShellChoice>()
          .having((c) => c.kind, 'kind', ShellKind.project)
          .having((c) => c.reasons, 'reasons', unorderedEquals(reasons));

      final generic = isA<ShellChoice>()
          .having((c) => c.kind, 'kind', ShellKind.generic)
          .having((c) => c.reasons, 'reasons', isEmpty);

      test('the untouched template chooses the generic shell', () {
        expect(chooseShell(dir.path), generic);
      });

      test('plugins that merge fine keep the generic shell', () {
        expect(
          chooseShell(
            dir.path,
            pluginNames: <String>[
              'shared_preferences_android',
              'path_provider_android',
              'url_launcher_android',
            ],
          ),
          generic,
        );
      });

      test('extra manifest permissions, queries and meta-data are fine', () {
        edit(
            dir,
            manifest,
            (text) => text.replaceFirst(
                  '<application',
                  '<uses-permission android:name="android.permission.CAMERA"/>\n'
                      '    <queries><package android:name="com.example"/></queries>\n'
                      '    <application',
                ));
        expect(chooseShell(dir.path), generic);
      });

      test('the allow-listed MainActivity written with Java is generic too',
          () {
        File('${dir.path}/$mainKt').deleteSync();
        write(
          dir,
          'android/app/src/main/java/com/example/app/MainActivity.java',
          fixture('templates/${sdk.version}/MainActivity.java.tmpl')
              .replaceAll('{{androidIdentifier}}', 'com.example.app'),
        );
        expect(chooseShell(dir.path), generic);
      });

      group('native sources', () {
        test('another Kotlin file', () {
          write(
            dir,
            'android/app/src/main/kotlin/com/example/app/Helper.kt',
            'package com.example.app\nclass Helper\n',
          );
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.nativeSources]),
          );
        });

        test('a Java file', () {
          write(
            dir,
            'android/app/src/main/java/com/example/app/Helper.java',
            'package com.example.app;\nclass Helper {}\n',
          );
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.nativeSources]),
          );
        });

        test('native code in another source set (debug)', () {
          write(
            dir,
            'android/app/src/debug/kotlin/com/example/app/DebugTools.kt',
            'package com.example.app\nclass DebugTools\n',
          );
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.nativeSources]),
          );
        });

        test('a MainActivity with a body', () {
          write(
            dir,
            mainKt,
            'package com.example.app\n\n'
            'import io.flutter.embedding.android.FlutterActivity\n\n'
            'class MainActivity : FlutterActivity() {\n'
            '    override fun onResume() {\n        super.onResume()\n    }\n'
            '}\n',
          );
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.nativeSources]),
          );
        });

        test('a MainActivity that implements an interface', () {
          write(
            dir,
            mainKt,
            'package com.example.app\n\n'
            'import io.flutter.embedding.android.FlutterActivity\n\n'
            'class MainActivity : FlutterActivity(), Runnable {\n'
            '    override fun run() {}\n}\n',
          );
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.nativeSources]),
          );
        });

        test('a MainActivity extending FlutterFragmentActivity', () {
          write(
            dir,
            mainKt,
            'package com.example.app\n\n'
            'import io.flutter.embedding.android.FlutterFragmentActivity\n\n'
            'class MainActivity : FlutterFragmentActivity()\n',
          );
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.customActivity]),
          );
        });

        test('a decoy in a comment does not make MainActivity non-trivial', () {
          write(
            dir,
            mainKt,
            '// class Old : FlutterFragmentActivity()\n'
            'package com.example.app\n\n'
            'import io.flutter.embedding.android.FlutterActivity\n\n'
            '/* override fun onResume() {} */\n'
            'class MainActivity : FlutterActivity()\n',
          );
          expect(chooseShell(dir.path), generic);
        });

        test('GeneratedPluginRegistrant is not a native source', () {
          write(
            dir,
            'android/app/src/main/java/io/flutter/plugins/'
                'GeneratedPluginRegistrant.java',
            'package io.flutter.plugins;\nclass GeneratedPluginRegistrant {}\n',
          );
          expect(chooseShell(dir.path), generic);
        });
      });

      group('application and manifest components', () {
        void setApplication(String attribute) => edit(
              dir,
              manifest,
              (text) => text.replaceFirst(
                'android:name="\${applicationName}"',
                attribute,
              ),
            );

        test('a custom Application class', () {
          setApplication('android:name=".MyApplication"');
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.customApplication]),
          );
        });

        test('io.flutter.app.FlutterApplication is fine', () {
          setApplication('android:name="io.flutter.app.FlutterApplication"');
          expect(chooseShell(dir.path), generic);
        });

        test('no android:name on <application> is fine', () {
          setApplication('');
          expect(chooseShell(dir.path), generic);
        });

        for (final component in <String>[
          '<service android:name=".MyService"/>',
          '<receiver android:name=".MyReceiver" android:exported="false"/>',
          '<provider android:name=".MyProvider" '
              'android:authorities="a.b.provider"/>',
          '<activity-alias android:name=".Alias" '
              'android:targetActivity=".MainActivity"/>',
          '<activity android:name=".SecondActivity"/>',
        ]) {
          test('extra component: $component', () {
            edit(
              dir,
              manifest,
              (text) => text.replaceFirst(
                '</application>',
                '    $component\n    </application>',
              ),
            );
            expect(
              chooseShell(dir.path),
              project(<ShellReason>[ShellReason.manifestComponents]),
            );
          });
        }

        test('a commented-out component does not count', () {
          edit(
            dir,
            manifest,
            (text) => text.replaceFirst(
              '</application>',
              '    <!-- <service android:name=".Old"/> -->\n    </application>',
            ),
          );
          expect(chooseShell(dir.path), generic);
        });
      });

      group('plugins', () {
        for (final name in kProjectShellPluginNames) {
          test('$name needs the project shell', () {
            expect(
              chooseShell(dir.path, pluginNames: <String>[name]),
              project(<ShellReason>[ShellReason.identityPlugin]),
            );
          });
        }

        test('one listed plugin among harmless ones', () {
          expect(
            chooseShell(
              dir.path,
              pluginNames: <String>[
                'path_provider_android',
                kProjectShellPluginNames.first,
                'url_launcher_android',
              ],
            ),
            project(<ShellReason>[ShellReason.identityPlugin]),
          );
        });
      });

      group('build hooks', () {
        test('a hook/ directory with a build script', () {
          write(dir, 'hook/build.dart', 'void main() {}\n');
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.hookDir]),
          );
        });

        test('an empty hook/ directory', () {
          Directory('${dir.path}/hook').createSync();
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.hookDir]),
          );
        });

        test('a hook FILE is not a hook dir', () {
          write(dir, 'hook', 'not a directory');
          expect(chooseShell(dir.path), generic);
        });
      });

      group('gradle features', () {
        void appendGradle(String text) => edit(
            dir, 'android/app/${sdk.gradleName}', (old) => '$old\n$text\n');

        test('core library desugaring', () {
          appendGradle(sdk.kts
              ? 'android { compileOptions { isCoreLibraryDesugaringEnabled = '
                  'true } }'
              : 'android { compileOptions { coreLibraryDesugaringEnabled true } }');
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.gradleDesugaring]),
          );
        });

        test('product flavors', () {
          appendGradle(sdk.kts
              ? 'android { flavorDimensions += "env"\n productFlavors { '
                  'create("dev") { dimension = "env" } } }'
              : 'android { flavorDimensions "env"\n productFlavors { '
                  'dev { dimension "env" } } }');
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.gradleFlavors]),
          );
        });

        test('manifest placeholders', () {
          appendGradle(sdk.kts
              ? 'android { defaultConfig { manifestPlaceholders["k"] = "v" } }'
              : 'android { defaultConfig { manifestPlaceholders = [k: "v"] } }');
          expect(
            chooseShell(dir.path),
            project(<ShellReason>[ShellReason.gradlePlaceholders]),
          );
        });

        test('features mentioned only in comments do not count', () {
          appendGradle('// productFlavors { }\n'
              '/* manifestPlaceholders = [a: "b"] */\n'
              '// coreLibraryDesugaringEnabled true');
          expect(chooseShell(dir.path), generic);
        });
      });

      test('several reasons accumulate', () {
        write(dir, 'hook/build.dart', 'void main() {}\n');
        write(
          dir,
          'android/app/src/main/kotlin/com/example/app/Helper.kt',
          'class Helper\n',
        );
        expect(
          chooseShell(
            dir.path,
            pluginNames: <String>[kProjectShellPluginNames.first],
          ),
          project(<ShellReason>[
            ShellReason.hookDir,
            ShellReason.nativeSources,
            ShellReason.identityPlugin,
          ]),
        );
      });

      group('the --shell preference', () {
        test('generic forces generic even for a project that needs more', () {
          write(dir, 'hook/build.dart', 'void main() {}\n');
          final choice = chooseShell(
            dir.path,
            preference: ShellPreference.generic,
          );
          expect(choice.kind, ShellKind.generic);
          expect(choice.reasons, <ShellReason>[ShellReason.forcedGeneric]);
        });

        test('project forces project on a trivial template', () {
          final choice = chooseShell(
            dir.path,
            preference: ShellPreference.project,
          );
          expect(choice.kind, ShellKind.project);
          expect(choice.reasons, <ShellReason>[ShellReason.forcedProject]);
        });

        test('auto is the default', () {
          expect(
            chooseShell(dir.path, preference: ShellPreference.auto).kind,
            chooseShell(dir.path).kind,
          );
        });
      });
    });
  }

  group('chooseShell without a normal project', () {
    test('no android directory at all: generic', () {
      final dir = Directory.systemTemp.createTempSync('perch_choice_empty_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final choice = chooseShell(dir.path);
      expect(choice.kind, ShellKind.generic);
      expect(choice.reasons, isEmpty);
    });

    test('a nonexistent project dir: generic, never throws', () {
      final choice = chooseShell('/nonexistent/perch/project');
      expect(choice.kind, ShellKind.generic);
    });
  });

  group('kProjectShellPluginNames', () {
    test('lists the identity and activity plugins', () {
      for (final name in <String>[
        'local_auth',
        'local_auth_android',
        'google_sign_in',
        'google_sign_in_android',
        'firebase_auth',
      ]) {
        expect(kProjectShellPluginNames, contains(name));
      }
    });

    test('does not list the plugins the generic shell supports', () {
      for (final name in <String>[
        'shared_preferences',
        'shared_preferences_android',
        'path_provider',
        'path_provider_android',
        'url_launcher',
        'url_launcher_android',
      ]) {
        expect(kProjectShellPluginNames, isNot(contains(name)));
      }
    });
  });

  group('parseShellPreference', () {
    test('generic, project and auto', () {
      expect(parseShellPreference('generic'), ShellPreference.generic);
      expect(parseShellPreference('project'), ShellPreference.project);
      expect(parseShellPreference('auto'), ShellPreference.auto);
    });

    for (final bad in <String>['', 'Generic', 'PROJECT', 'both', ' auto']) {
      test('"$bad" is null', () {
        expect(parseShellPreference(bad), isNull);
      });
    }
  });
}
