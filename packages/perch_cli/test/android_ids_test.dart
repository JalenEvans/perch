import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

String groovy(String sdk) => fixture('templates/$sdk/build.gradle.tmpl')
    .replaceAll('{{androidIdentifier}}', 'com.example.app');

String kts(String sdk) => fixture('templates/$sdk/build.gradle.kts.tmpl')
    .replaceAll('{{androidIdentifier}}', 'com.example.app');

String manifestOf(String sdk) =>
    fixture('templates/$sdk/AndroidManifest.xml.tmpl')
        .replaceAll('{{projectName}}', 'app');

const String androidNs = 'http://schemas.android.com/apk/res/android';

String manifest(String body, {String attributes = ''}) =>
    '<manifest xmlns:android="$androidNs"$attributes>\n$body</manifest>\n';

/// `resolveApplicationId({buildGradle, manifest, flavor})` is the id of the
/// DEBUG build, as Gradle would compute it: the flavor's `applicationId` (or
/// defaultConfig's), then the flavor's `applicationIdSuffix`, then the
/// `debug` build type's suffix. Without an `applicationId` it falls back to
/// the `namespace`, then to the manifest's `package=`. Anything that is not a
/// string literal makes it null. Comments are ignored.
void main() {
  group('resolveApplicationId', () {
    test('real Groovy template (3.10.6)', () {
      expect(
        resolveApplicationId(buildGradle: groovy('3.10.6')),
        'com.example.app',
      );
    });

    for (final sdk in <String>['3.29.3', '3.50.0']) {
      test('real kts template ($sdk)', () {
        expect(
          resolveApplicationId(buildGradle: kts(sdk)),
          'com.example.app',
        );
      });
    }

    test('the real hello project (kts)', () {
      expect(
        resolveApplicationId(
          buildGradle: fixture('manifests/hello.build.gradle.kts'),
        ),
        'com.example.perch_hello',
      );
    });

    test('quote and spacing variants', () {
      for (final line in <String>[
        'applicationId "x.y"',
        "applicationId 'x.y'",
        'applicationId   "x.y"',
        'applicationId = "x.y"',
        'applicationId="x.y"',
        'applicationId = \'x.y\'',
        '\tapplicationId = "x.y"',
      ]) {
        expect(
          resolveApplicationId(
            buildGradle: 'android {\n  defaultConfig {\n    $line\n  }\n}\n',
          ),
          'x.y',
          reason: line,
        );
      }
    });

    test('falls back to the namespace when there is no applicationId', () {
      expect(
        resolveApplicationId(
          buildGradle: 'android {\n  namespace = "com.example.ns"\n}\n',
        ),
        'com.example.ns',
      );
      expect(
        resolveApplicationId(
          buildGradle: 'android {\n  namespace "com.example.ns"\n}\n',
        ),
        'com.example.ns',
      );
    });

    test('applicationId wins over the namespace', () {
      expect(
        resolveApplicationId(
          buildGradle: 'android {\n  namespace = "ns.value"\n'
              '  defaultConfig { applicationId = "app.value" }\n}\n',
        ),
        'app.value',
      );
    });

    test('falls back to the manifest package attribute', () {
      expect(
        resolveApplicationId(
          buildGradle: 'android {\n  compileSdk = 34\n}\n',
          manifest: manifest('', attributes: ' package="com.old.style"'),
        ),
        'com.old.style',
      );
      expect(
        resolveApplicationId(
          manifest: manifest('', attributes: ' package="com.old.style"'),
        ),
        'com.old.style',
      );
    });

    test('Gradle values win over the manifest package', () {
      expect(
        resolveApplicationId(
          buildGradle: 'android { defaultConfig { applicationId "g.id" } }',
          manifest: manifest('', attributes: ' package="m.pkg"'),
        ),
        'g.id',
      );
    });

    test('nothing to resolve from gives null', () {
      expect(resolveApplicationId(), isNull);
      expect(resolveApplicationId(buildGradle: ''), isNull);
      expect(resolveApplicationId(buildGradle: 'android {}'), isNull);
      expect(resolveApplicationId(manifest: manifest('')), isNull);
    });

    group('suffixes (debug build)', () {
      test('the debug build type suffix is appended', () {
        for (final text in <String>[
          'android {\n defaultConfig { applicationId "a.b" }\n'
              ' buildTypes {\n  debug { applicationIdSuffix ".debug" }\n }\n}\n',
          "android {\n defaultConfig { applicationId 'a.b' }\n"
              " buildTypes {\n  debug { applicationIdSuffix '.debug' }\n }\n}\n",
          'android {\n defaultConfig { applicationId = "a.b" }\n'
              ' buildTypes {\n  getByName("debug") {\n'
              '   applicationIdSuffix = ".debug"\n  }\n }\n}\n',
          'android {\n defaultConfig { applicationId = "a.b" }\n'
              ' buildTypes {\n  debug {\n'
              '   applicationIdSuffix = ".debug"\n  }\n }\n}\n',
        ]) {
          expect(resolveApplicationId(buildGradle: text), 'a.b.debug',
              reason: text);
        }
      });

      test('a release-only suffix does not apply to the debug build', () {
        expect(
          resolveApplicationId(
            buildGradle: 'android {\n defaultConfig { applicationId "a.b" }\n'
                ' buildTypes {\n  release { applicationIdSuffix ".rel" }\n }\n}',
          ),
          'a.b',
        );
      });

      test('a flavor adds its suffix, then the build type adds its own', () {
        const groovyText = 'android {\n defaultConfig { applicationId "a.b" }\n'
            ' buildTypes {\n  debug { applicationIdSuffix ".debug" }\n }\n'
            ' productFlavors {\n  dev { applicationIdSuffix ".dev" }\n'
            '  prod { }\n }\n}\n';
        expect(
          resolveApplicationId(buildGradle: groovyText, flavor: 'dev'),
          'a.b.dev.debug',
        );
        expect(
          resolveApplicationId(buildGradle: groovyText, flavor: 'prod'),
          'a.b.debug',
        );
      });

      test('kts flavors (create(...) and creating)', () {
        const text = 'android {\n defaultConfig { applicationId = "a.b" }\n'
            ' productFlavors {\n'
            '  create("dev") { applicationIdSuffix = ".dev" }\n'
            '  create("prod") { applicationId = "c.d" }\n'
            ' }\n}\n';
        expect(
            resolveApplicationId(buildGradle: text, flavor: 'dev'), 'a.b.dev');
        expect(
          resolveApplicationId(buildGradle: text, flavor: 'prod'),
          'c.d',
          reason: 'a flavor applicationId replaces the default',
        );
      });

      test('a flavor applicationId plus suffix', () {
        const text = 'android {\n defaultConfig { applicationId "a.b" }\n'
            ' productFlavors {\n  qa {\n   applicationId "q.a"\n'
            '   applicationIdSuffix ".test"\n  }\n }\n}\n';
        expect(
            resolveApplicationId(buildGradle: text, flavor: 'qa'), 'q.a.test');
      });

      test('without a flavor argument flavor settings are ignored', () {
        const text = 'android {\n defaultConfig { applicationId "a.b" }\n'
            ' productFlavors {\n  dev { applicationIdSuffix ".dev" }\n }\n}\n';
        expect(resolveApplicationId(buildGradle: text), 'a.b');
      });

      test('an undefined flavor gives null', () {
        const text = 'android {\n defaultConfig { applicationId "a.b" }\n'
            ' productFlavors {\n  dev { applicationIdSuffix ".dev" }\n }\n}\n';
        expect(resolveApplicationId(buildGradle: text, flavor: 'nope'), isNull);
      });

      test('a flavor without any productFlavors block gives null', () {
        expect(
          resolveApplicationId(
            buildGradle: 'android { defaultConfig { applicationId "a.b" } }',
            flavor: 'dev',
          ),
          isNull,
        );
      });
    });

    group('values that are not string literals give null', () {
      for (final text in <String>[
        'applicationId project.property("appId")',
        'applicationId rootProject.ext.appId',
        'applicationId = System.getenv("APP_ID")',
        'applicationId = appId',
        r'applicationId = "$base.app"',
        r'applicationId "${rootProject.ext.base}.app"',
        'applicationId = "a." + suffix',
      ]) {
        test(text, () {
          expect(
            resolveApplicationId(
              buildGradle: 'android { defaultConfig {\n $text\n} }',
            ),
            isNull,
          );
        });
      }

      test('a dynamic suffix gives null', () {
        expect(
          resolveApplicationId(
            buildGradle: 'android {\n defaultConfig { applicationId "a.b" }\n'
                ' buildTypes { debug { applicationIdSuffix suffixVar } }\n}',
          ),
          isNull,
        );
      });
    });

    group('comments are ignored', () {
      test('line and block comments with applicationId', () {
        const text = '// applicationId "decoy.one"\n'
            '/* applicationId "decoy.two" */\n'
            'android {\n'
            '  // applicationId "decoy.three"\n'
            '  defaultConfig { applicationId "real.id" /* applicationId "x" */ }\n'
            '}\n';
        expect(resolveApplicationId(buildGradle: text), 'real.id');
      });

      test('only commented-out ids give null (or the namespace)', () {
        expect(
          resolveApplicationId(buildGradle: '// applicationId "decoy.one"\n'),
          isNull,
        );
        expect(
          resolveApplicationId(
            buildGradle: '// applicationId "decoy.one"\n'
                'android { namespace = "ns.real" }\n',
          ),
          'ns.real',
        );
      });
    });
  });

  group('resolveLauncherActivity', () {
    test('the real default templates', () {
      for (final sdk in <String>['3.10.6', '3.29.3', '3.50.0']) {
        expect(
          resolveLauncherActivity(manifestOf(sdk),
              namespace: 'com.example.app'),
          'com.example.app.MainActivity',
          reason: sdk,
        );
      }
    });

    test('the real hello manifest', () {
      expect(
        resolveLauncherActivity(
          fixture('manifests/hello.AndroidManifest.xml'),
          namespace: 'com.example.perch_hello',
        ),
        'com.example.perch_hello.MainActivity',
      );
    });

    group('names are resolved against the namespace', () {
      for (final entry in <String, String>{
        '.MainActivity': 'com.example.app.MainActivity',
        'MainActivity': 'com.example.app.MainActivity',
        '.ui.Main': 'com.example.app.ui.Main',
        'com.other.Main': 'com.other.Main',
        'com.example.app.Main': 'com.example.app.Main',
      }.entries) {
        test('"${entry.key}" -> ${entry.value}', () {
          final text = manifest(
            '<application>\n'
            '  <activity android:name="${entry.key}">\n'
            '    <intent-filter>\n'
            '      <action android:name="android.intent.action.MAIN"/>\n'
            '      <category android:name="android.intent.category.LAUNCHER"/>\n'
            '    </intent-filter>\n'
            '  </activity>\n'
            '</application>\n',
          );
          expect(
            resolveLauncherActivity(text, namespace: 'com.example.app'),
            entry.value,
          );
        });
      }
    });

    test('the namespace may differ from the applicationId (it is the input)',
        () {
      final text = manifestOf('3.50.0');
      expect(
        resolveLauncherActivity(text, namespace: 'org.real.ns'),
        'org.real.ns.MainActivity',
      );
    });

    test('an activity-alias is the launcher component', () {
      final text = manifest(
        '<application>\n'
        '  <activity android:name=".MainActivity"/>\n'
        '  <activity-alias android:name=".LauncherAlias"\n'
        '      android:targetActivity=".MainActivity">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity-alias>\n'
        '</application>\n',
      );
      expect(
        resolveLauncherActivity(text, namespace: 'com.example.app'),
        'com.example.app.LauncherAlias',
      );
    });

    test('with several launchers the first in document order wins', () {
      final text = manifest(
        '<application>\n'
        '  <activity android:name=".First">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '  <activity android:name=".Second">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '</application>\n',
      );
      expect(
        resolveLauncherActivity(text, namespace: 'a.b'),
        'a.b.First',
      );
    });

    test('MAIN without LAUNCHER does not count', () {
      final text = manifest(
        '<application>\n'
        '  <activity android:name=".NotLauncher">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.DEFAULT"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '  <activity android:name=".Real">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '</application>\n',
      );
      expect(resolveLauncherActivity(text, namespace: 'a.b'), 'a.b.Real');
    });

    test('LAUNCHER without MAIN does not count', () {
      final text = manifest(
        '<application>\n'
        '  <activity android:name=".A">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.VIEW"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '</application>\n',
      );
      expect(resolveLauncherActivity(text, namespace: 'a.b'), isNull);
    });

    test('MAIN and LAUNCHER in separate intent filters do not count', () {
      final text = manifest(
        '<application>\n'
        '  <activity android:name=".A">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '    </intent-filter>\n'
        '    <intent-filter>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '</application>\n',
      );
      expect(resolveLauncherActivity(text, namespace: 'a.b'), isNull);
    });

    test('a commented-out launcher is ignored', () {
      final text = manifest(
        '<application>\n'
        '  <!-- <activity android:name=".Old">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity> -->\n'
        '  <activity android:name=".Real">\n'
        '    <intent-filter>\n'
        '      <action android:name="android.intent.action.MAIN"/>\n'
        '      <category android:name="android.intent.category.LAUNCHER"/>\n'
        '    </intent-filter>\n'
        '  </activity>\n'
        '</application>\n',
      );
      expect(resolveLauncherActivity(text, namespace: 'a.b'), 'a.b.Real');
    });

    test('no launcher at all gives null', () {
      expect(
        resolveLauncherActivity(
          manifest('<application><activity android:name=".A"/></application>'),
          namespace: 'a.b',
        ),
        isNull,
      );
      expect(resolveLauncherActivity(manifest(''), namespace: 'a.b'), isNull);
    });

    test('malformed XML gives null instead of throwing', () {
      expect(resolveLauncherActivity('<manifest', namespace: 'a.b'), isNull);
      expect(resolveLauncherActivity('', namespace: 'a.b'), isNull);
    });
  });
}
