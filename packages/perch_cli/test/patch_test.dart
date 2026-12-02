import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

class Sdk {
  const Sdk(this.version, this.gradleFile, this.kts);
  final String version;
  final String gradleFile;
  final bool kts;

  String get gradle => fixture('templates/$version/$gradleFile');
  String get manifest => fixture('templates/$version/AndroidManifest.xml.tmpl');
}

const List<Sdk> sdks = <Sdk>[
  Sdk('3.10.6', 'build.gradle.tmpl', false),
  Sdk('3.29.3', 'build.gradle.kts.tmpl', true),
  Sdk('3.50.0', 'build.gradle.kts.tmpl', true),
];

/// Asserts that [after] differs from [before] in exactly one line, and
/// returns that line from [after].
String onlyChangedLine(String before, String after) {
  final a = before.split('\n');
  final b = after.split('\n');
  expect(b.length, a.length, reason: 'line count must not change');
  final changed = <int>[
    for (var i = 0; i < a.length; i++)
      if (a[i] != b[i]) i,
  ];
  expect(changed, hasLength(1), reason: 'exactly one line should change');
  return b[changed.single];
}

Matcher get patchError => throwsA(
      isA<PatchException>()
          .having((e) => e.patch, 'patch', isNotEmpty)
          .having((e) => e.message, 'message', isNotEmpty),
    );

void main() {
  group('E6 patchApplicationId', () {
    for (final sdk in sdks) {
      group('real ${sdk.version} template', () {
        test('rewrites only the applicationId line, keeping syntax', () {
          final before = sdk.gradle;
          final after = patchApplicationId(before);
          final line = onlyChangedLine(before, after);
          expect(
            line.trim(),
            sdk.kts
                ? 'applicationId = "dev.perch.shell"'
                : 'applicationId "dev.perch.shell"',
          );
          expect(line, startsWith('        '), reason: 'indent preserved');
        });

        test('is idempotent', () {
          final once = patchApplicationId(sdk.gradle);
          expect(patchApplicationId(once), once);
        });
      });
    }

    final cases = <String, String>{
      'groovy double quotes': 'applicationId "com.example.app"',
      'groovy single quotes': "applicationId 'com.example.app'",
      'groovy extra spaces': 'applicationId    "com.example.app"',
      'kts equals': 'applicationId = "com.example.app"',
      'kts tight equals': 'applicationId="com.example.app"',
      'tab indent': '\tapplicationId = "com.example.app"',
      'placeholder': 'applicationId = "{{androidIdentifier}}"',
    };
    cases.forEach((name, line) {
      test('synthetic: $name', () {
        final text = 'defaultConfig {\n  $line\n  versionCode 1\n}\n';
        final patched = patchApplicationId(text);
        expect(patched, contains('dev.perch.shell'));
        expect(patched, isNot(contains('com.example.app')));
        expect(patched, isNot(contains('{{androidIdentifier}}')));
        expect(
          RegExp(r'''applicationId\s*=?\s*['"]dev\.perch\.shell['"]''')
              .hasMatch(patched),
          isTrue,
        );
        expect(patched, contains('versionCode 1'));
        expect(patchApplicationId(patched), patched);
      });
    });

    test('does not touch namespace', () {
      const text = 'android {\n  namespace = "com.example.app"\n'
          '  defaultConfig {\n    applicationId = "com.example.app"\n  }\n}\n';
      final patched = patchApplicationId(text);
      expect(patched, contains('namespace = "com.example.app"'));
    });

    for (final entry in <String, String>{
      'empty text': '',
      'no applicationId': 'android {\n  namespace = "x"\n}\n',
      'only a commented-out applicationId':
          '// applicationId "com.example.app"\n',
    }.entries) {
      test('throws PatchException for ${entry.key}', () {
        expect(() => patchApplicationId(entry.value), patchError);
      });
    }
  });

  group('E6 patchNamespace', () {
    for (final sdk in sdks) {
      group('real ${sdk.version} template', () {
        test('rewrites only the namespace line, keeping syntax', () {
          final before = sdk.gradle;
          final after = patchNamespace(before);
          final line = onlyChangedLine(before, after);
          expect(
            line.trim(),
            sdk.kts
                ? 'namespace = "dev.perch.shell"'
                : 'namespace "dev.perch.shell"',
          );
        });

        test('is idempotent', () {
          final once = patchNamespace(sdk.gradle);
          expect(patchNamespace(once), once);
        });
      });
    }

    final cases = <String, String>{
      'groovy': 'namespace "com.example.app"',
      'groovy single quotes': "namespace 'com.example.app'",
      'kts': 'namespace = "com.example.app"',
      'placeholder': 'namespace = "{{androidIdentifier}}"',
    };
    cases.forEach((name, line) {
      test('synthetic: $name', () {
        final text = 'android {\n  $line\n  compileSdk 34\n}\n';
        final patched = patchNamespace(text);
        expect(
          RegExp(r'''namespace\s*=?\s*['"]dev\.perch\.shell['"]''')
              .hasMatch(patched),
          isTrue,
        );
        expect(patched, isNot(contains('com.example.app')));
        expect(patched, isNot(contains('{{androidIdentifier}}')));
        expect(patched, contains('compileSdk 34'));
        expect(patchNamespace(patched), patched);
      });
    });

    test('does not touch applicationId', () {
      const text = 'android {\n  namespace = "com.example.app"\n'
          '  defaultConfig {\n    applicationId = "com.example.app"\n  }\n}\n';
      final patched = patchNamespace(text);
      expect(patched, contains('applicationId = "com.example.app"'));
    });

    for (final entry in <String, String>{
      'empty text': '',
      'no namespace': 'android {\n  compileSdk 34\n}\n',
      'only a commented-out namespace': '// namespace "com.example.app"\n',
    }.entries) {
      test('throws PatchException for ${entry.key}', () {
        expect(() => patchNamespace(entry.value), patchError);
      });
    }
  });

  group('E7 patchMinSdk', () {
    for (final sdk in sdks) {
      group('real ${sdk.version} template', () {
        test('rewrites only the minSdk line, keeping syntax', () {
          final before = sdk.gradle;
          final after = patchMinSdk(before);
          final line = onlyChangedLine(before, after);
          expect(
            line.trim(),
            sdk.kts ? 'minSdk = 30' : 'minSdkVersion 30',
          );
        });

        test('is idempotent', () {
          final once = patchMinSdk(sdk.gradle);
          expect(patchMinSdk(once), once);
        });
      });
    }

    final cases = <String, List<String>>{
      // input line: [expected pattern]
      'groovy flutter constant': <String>[
        'minSdkVersion flutter.minSdkVersion'
      ],
      'kts flutter constant': <String>['minSdk = flutter.minSdkVersion'],
      'groovy literal': <String>['minSdkVersion 21'],
      'kts literal': <String>['minSdk = 24'],
      'groovy higher literal': <String>['minSdkVersion 33'],
      'groovy equals literal': <String>['minSdkVersion = 21'],
    };
    cases.forEach((name, input) {
      test('synthetic: $name', () {
        final text = 'defaultConfig {\n  ${input.single}\n  targetSdk 34\n}\n';
        final patched = patchMinSdk(text);
        expect(
          RegExp(r'minSdk(Version)?\s*=?\s*30\b').hasMatch(patched),
          isTrue,
          reason: patched,
        );
        expect(patched, isNot(contains('flutter.minSdkVersion')));
        expect(patched, isNot(contains('21')));
        expect(patched, contains('targetSdk 34'));
        expect(patchMinSdk(patched), patched);
      });
    });

    test('preserves the syntax family (Version suffix and equals)', () {
      expect(
        patchMinSdk('  minSdkVersion flutter.minSdkVersion\n'),
        '  minSdkVersion 30\n',
      );
      expect(
        patchMinSdk('  minSdk = flutter.minSdkVersion\n'),
        '  minSdk = 30\n',
      );
    });

    for (final entry in <String, String>{
      'empty text': '',
      'no minSdk': 'defaultConfig {\n  targetSdk 34\n}\n',
      'only a commented-out minSdk': '// minSdkVersion 21\n',
    }.entries) {
      test('throws PatchException for ${entry.key}', () {
        expect(() => patchMinSdk(entry.value), patchError);
      });
    }
  });

  group('E9 patchManifestLabel', () {
    for (final sdk in sdks) {
      group('real ${sdk.version} template', () {
        test('rewrites only the application label', () {
          final before = sdk.manifest;
          final after = patchManifestLabel(before);
          final line = onlyChangedLine(before, after);
          expect(line.trim(), 'android:label="Perch"');
          expect(after, isNot(contains('{{projectName}}')));
        });

        test('is idempotent', () {
          final once = patchManifestLabel(sdk.manifest);
          expect(patchManifestLabel(once), once);
        });
      });
    }

    test('handles label on the same line as <application', () {
      const text = '<manifest>\n'
          '  <application android:label="perch_shell" android:name="x">\n'
          '  </application>\n'
          '</manifest>\n';
      final patched = patchManifestLabel(text);
      expect(patched, contains('android:label="Perch"'));
      expect(patched, isNot(contains('perch_shell')));
      expect(patched, contains('android:name="x"'));
    });

    test('replaces a string-resource label', () {
      const text = '<application\n  android:label="@string/app_name"\n>\n';
      expect(
        patchManifestLabel(text),
        '<application\n  android:label="Perch"\n>\n',
      );
    });

    test('changes only the application label, not an activity label', () {
      const text = '<application\n'
          '    android:label="old"\n'
          '    android:icon="@mipmap/ic">\n'
          '  <activity\n'
          '      android:label="Activity Label"\n'
          '      android:name=".MainActivity">\n'
          '  </activity>\n'
          '</application>\n';
      final patched = patchManifestLabel(text);
      expect(patched, contains('android:label="Perch"'));
      expect(patched, contains('android:label="Activity Label"'));
      expect(patched, isNot(contains('android:label="old"')));
    });

    for (final entry in <String, String>{
      'empty text': '',
      'no label attribute': '<manifest>\n<application android:name="x">\n',
    }.entries) {
      test('throws PatchException for ${entry.key}', () {
        expect(() => patchManifestLabel(entry.value), patchError);
      });
    }
  });

  group('E10 setGradleJavaHome', () {
    const key = 'org.gradle.java.home=';
    const template = 'org.gradle.jvmargs=-Xmx4G -XX:MaxMetaspaceSize=2G\n'
        'android.useAndroidX=true\n'
        'android.enableJetifier=true\n';

    List<String> keyLines(String text) =>
        text.split('\n').where((l) => l.startsWith(key)).toList();

    test('adds exactly one line to the template, keeping existing lines', () {
      final out = setGradleJavaHome(template, '/opt/jdk17');
      expect(keyLines(out), <String>['$key/opt/jdk17']);
      for (final line in template.trimRight().split('\n')) {
        expect(out, contains(line));
      }
    });

    test('preserves spaces in the path', () {
      final out = setGradleJavaHome(template, '/Library/Java/Java Home 17');
      expect(keyLines(out), <String>['$key/Library/Java/Java Home 17']);
    });

    test('never glues onto a final line without a trailing newline', () {
      final out = setGradleJavaHome('android.useAndroidX=true', '/opt/jdk17');
      expect(out.split('\n'), contains('android.useAndroidX=true'));
      expect(keyLines(out), <String>['$key/opt/jdk17']);
    });

    test('works on empty properties', () {
      final out = setGradleJavaHome('', '/opt/jdk17');
      expect(keyLines(out), <String>['$key/opt/jdk17']);
    });

    test('replaces an existing line in place, leaving the others', () {
      const props = 'a=1\norg.gradle.java.home=/old/jdk\nb=2\n';
      final out = setGradleJavaHome(props, '/new/jdk');
      expect(out, 'a=1\norg.gradle.java.home=/new/jdk\nb=2\n');
    });

    test('collapses duplicate existing lines to exactly one', () {
      const props =
          'org.gradle.java.home=/one\na=1\norg.gradle.java.home=/two\n';
      final out = setGradleJavaHome(props, '/new/jdk');
      expect(keyLines(out), <String>['$key/new/jdk']);
      expect(out, contains('a=1'));
    });

    test('keeps a commented-out line and still adds an active one', () {
      const props = '#org.gradle.java.home=/old\na=1\n';
      final out = setGradleJavaHome(props, '/new/jdk');
      expect(out, contains('#org.gradle.java.home=/old'));
      expect(keyLines(out), <String>['$key/new/jdk']);
    });

    test('is idempotent', () {
      final once = setGradleJavaHome(template, '/opt/jdk17');
      expect(setGradleJavaHome(once, '/opt/jdk17'), once);
    });

    test('a later call with another path leaves exactly one line', () {
      final once = setGradleJavaHome(template, '/opt/jdk17');
      final twice = setGradleJavaHome(once, '/opt/jdk21');
      expect(keyLines(twice), <String>['$key/opt/jdk21']);
    });
  });

  group('capGradleJvmArgs', () {
    String props(String jvmargs) => 'org.gradle.jvmargs=$jvmargs\n'
        'android.useAndroidX=true\n';

    test('real 3.50.0 template: -Xmx8G becomes -Xmx4G, nothing else changes',
        () {
      final before = fixture('templates/3.50.0/gradle.properties.tmpl');
      expect(before, contains('-Xmx8G'));
      final after = capGradleJvmArgs(before);
      expect(after, before.replaceFirst('-Xmx8G', '-Xmx4G'));
      expect(
        after,
        contains(
          'org.gradle.jvmargs=-Xmx4G -XX:MaxMetaspaceSize=4G '
          '-XX:ReservedCodeCacheSize=512m -XX:+HeapDumpOnOutOfMemoryError',
        ),
      );
    });

    test('real 3.10.6 template (-Xmx1536M) is unchanged', () {
      final before = fixture('templates/3.10.6/gradle.properties.tmpl');
      expect(capGradleJvmArgs(before), before);
    });

    final replaced = <String, String>{
      '-Xmx8G': '-Xmx4G',
      '-Xmx5G': '-Xmx4G',
      '-Xmx8192m': '-Xmx4G',
      '-Xmx8192M': '-Xmx4G',
      '-Xmx4097m': '-Xmx4G',
      '-Xmx16g': '-Xmx4G',
      '-Xmx8G -XX:MaxMetaspaceSize=4G': '-Xmx4G -XX:MaxMetaspaceSize=4G',
      '-XX:A -Xmx8G -XX:B': '-XX:A -Xmx4G -XX:B',
    };
    replaced.forEach((before, after) {
      test('"$before" -> "$after"', () {
        expect(capGradleJvmArgs(props(before)), props(after));
      });
    });

    for (final unchanged in <String>[
      '-Xmx4G',
      '-Xmx4096m',
      '-Xmx3G',
      '-Xmx2048M',
      '-Xmx1536M',
      '-Xmx512m',
      '-XX:MaxMetaspaceSize=4G',
      '',
    ]) {
      test('"$unchanged" is left as is (nothing added)', () {
        expect(capGradleJvmArgs(props(unchanged)), props(unchanged));
      });
    }

    test('a properties file without a jvmargs line is unchanged', () {
      const text = 'android.useAndroidX=true\n';
      expect(capGradleJvmArgs(text), text);
      expect(capGradleJvmArgs(''), '');
    });

    test('a commented-out jvmargs line is left alone', () {
      const text = '#org.gradle.jvmargs=-Xmx8G\nandroid.useAndroidX=true\n';
      expect(capGradleJvmArgs(text), text);
    });

    test('other lines mentioning -Xmx are left alone', () {
      const text = 'some.other.prop=-Xmx8G\n';
      expect(capGradleJvmArgs(text), text);
    });

    test('is idempotent', () {
      final once = capGradleJvmArgs(props('-Xmx8G -XX:A'));
      expect(capGradleJvmArgs(once), once);
    });

    test('a file with no trailing newline keeps its shape', () {
      expect(
        capGradleJvmArgs('org.gradle.jvmargs=-Xmx8G'),
        'org.gradle.jvmargs=-Xmx4G',
      );
    });
  });
}
