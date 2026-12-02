import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

const String kt = 'android/app/src/main/kotlin/com/example/app/MainActivity.kt';
const String java =
    'android/app/src/main/java/com/example/app/MainActivity.java';

String template(String sdk, String file) =>
    File('test/fixtures/templates/$sdk/$file')
        .readAsStringSync()
        .replaceAll('{{androidIdentifier}}', 'com.example.app');

const String perchActivity = 'dev.perch.loader.PerchFlutterActivity';
const String perchFragment = 'dev.perch.loader.PerchFlutterFragmentActivity';

/// `rewriteActivitySuperclass(path, source)` points a project's Flutter
/// activity at the Perch loader's subclass. The language comes from [path]
/// (`.kt` or `.java`); `GeneratedPluginRegistrant.java` and every other file
/// type are returned untouched with 0 hits. Comments and string literals are
/// stripped (hand-rolled) before matching, so they never count as hits.
void main() {
  group('Kotlin', () {
    test('the real 3.10.6 template (`class MainActivity: FlutterActivity()`)',
        () {
      final source = template('3.10.6', 'MainActivity.kt.tmpl');
      final result = rewriteActivitySuperclass(kt, source);
      expect(result.hits, 1);
      expect(
        result.source,
        source.replaceFirst(
          ': FlutterActivity()',
          ': $perchActivity()',
        ),
      );
      expect(result.source, contains('class MainActivity: $perchActivity() {'));
      expect(
          result.source,
          contains('import io.flutter.embedding.android.'
              'FlutterActivity'));
    });

    for (final sdk in <String>['3.29.3', '3.50.0']) {
      test('the real $sdk template (`class MainActivity : FlutterActivity()`)',
          () {
        final source = template(sdk, 'MainActivity.kt.tmpl');
        final result = rewriteActivitySuperclass(kt, source);
        expect(result.hits, 1);
        expect(
          result.source,
          source.replaceFirst(': FlutterActivity()', ': $perchActivity()'),
        );
        expect(
            result.source, contains('class MainActivity : $perchActivity()'));
      });
    }

    test('FlutterFragmentActivity', () {
      const source = 'package a\n\nimport io.flutter.embedding.android.'
          'FlutterFragmentActivity\n\n'
          'class MainActivity : FlutterFragmentActivity() {\n}\n';
      final result = rewriteActivitySuperclass(kt, source);
      expect(result.hits, 1);
      expect(
        result.source,
        contains('class MainActivity : $perchFragment() {'),
      );
    });

    test('a fully qualified superclass', () {
      const source = 'package a\n\n'
          'class MainActivity : io.flutter.embedding.android.FlutterActivity()\n';
      final result = rewriteActivitySuperclass(kt, source);
      expect(result.hits, 1);
      expect(result.source,
          'package a\n\nclass MainActivity : $perchActivity()\n');
    });

    test('a fully qualified fragment activity', () {
      const source = 'class M : io.flutter.embedding.android.'
          'FlutterFragmentActivity() {}\n';
      final result = rewriteActivitySuperclass(kt, source);
      expect(result.hits, 1);
      expect(result.source, 'class M : $perchFragment() {}\n');
    });

    test('keeps implemented interfaces', () {
      const source = 'class M : FlutterActivity(), Runnable, Foo {\n}\n';
      final result = rewriteActivitySuperclass(kt, source);
      expect(result.hits, 1);
      expect(result.source, 'class M : $perchActivity(), Runnable, Foo {\n}\n');
    });

    test('spacing variants around the colon and parentheses', () {
      for (final text in <String>[
        'class M:FlutterActivity(){}',
        'class M : FlutterActivity ( ) {}',
        'class M :\n    FlutterActivity() {}',
      ]) {
        final result = rewriteActivitySuperclass(kt, text);
        expect(result.hits, 1, reason: text);
        expect(result.source, contains(perchActivity), reason: text);
        expect(result.source, isNot(contains(' FlutterActivity')),
            reason: text);
      }
    });

    test('two activities in one file are both rewritten', () {
      const source = 'class A : FlutterActivity()\n'
          'class B : FlutterFragmentActivity()\n';
      final result = rewriteActivitySuperclass(kt, source);
      expect(result.hits, 2);
      expect(
          result.source,
          'class A : $perchActivity()\n'
          'class B : $perchFragment()\n');
    });

    test('is idempotent: a rewritten file has no further hits', () {
      final once = rewriteActivitySuperclass(
        kt,
        template('3.29.3', 'MainActivity.kt.tmpl'),
      );
      final twice = rewriteActivitySuperclass(kt, once.source);
      expect(twice.hits, 0);
      expect(twice.source, once.source);
    });

    group('does not match', () {
      for (final source in <String>[
        'class M : MyFlutterActivity() {}',
        'class M : BaseFlutterActivity() {}',
        'class M : FlutterActivityLaunchConfigs() {}',
        'class M : FlutterFragmentActivityX() {}',
        'class M : AppCompatActivity() {}',
        'class M : SomethingElse(FlutterActivity())',
        'val x = FlutterActivity()',
        'class M',
        '',
      ]) {
        test('"$source"', () {
          final result = rewriteActivitySuperclass(kt, source);
          expect(result.hits, 0);
          expect(result.source, source);
        });
      }
    });

    group('comments and strings never count', () {
      for (final entry in <String, String>{
        'line comment': '// class M : FlutterActivity()\nclass M\n',
        'block comment': '/* class M : FlutterActivity() */\nclass M\n',
        'multi-line block comment':
            '/*\n * class M : FlutterActivity()\n */\nclass M\n',
        'doc comment': '/** class M : FlutterActivity() */\nclass M\n',
        'string literal': 'val s = "class M : FlutterActivity()"\n',
        'raw string': 'val s = """\nclass M : FlutterActivity()\n"""\n',
        'trailing comment': 'class M // : FlutterActivity()\n',
        'nested block comment': '/* a /* : FlutterActivity() */ b */\n',
      }.entries) {
        test(entry.key, () {
          final result = rewriteActivitySuperclass(kt, entry.value);
          expect(result.hits, 0);
          expect(result.source, entry.value);
        });
      }

      test('a real hit next to a commented decoy counts once', () {
        const source = '// class Old : FlutterActivity()\n'
            'class M : FlutterActivity()\n';
        final result = rewriteActivitySuperclass(kt, source);
        expect(result.hits, 1);
        expect(
          result.source,
          '// class Old : FlutterActivity()\nclass M : $perchActivity()\n',
        );
      });
    });
  });

  group('Java', () {
    for (final sdk in <String>['3.10.6', '3.29.3', '3.50.0']) {
      test('the real $sdk template', () {
        final source = template(sdk, 'MainActivity.java.tmpl');
        final result = rewriteActivitySuperclass(java, source);
        expect(result.hits, 1);
        expect(
          result.source,
          source.replaceFirst(
            'extends FlutterActivity',
            'extends $perchActivity',
          ),
        );
        expect(result.source,
            contains('public class MainActivity extends $perchActivity {'));
        expect(
            result.source,
            contains('import io.flutter.embedding.android.'
                'FlutterActivity;'));
      });
    }

    test('FlutterFragmentActivity', () {
      const source = 'public class M extends FlutterFragmentActivity {}\n';
      final result = rewriteActivitySuperclass(java, source);
      expect(result.hits, 1);
      expect(result.source, 'public class M extends $perchFragment {}\n');
    });

    test('fully qualified superclasses', () {
      const source =
          'class A extends io.flutter.embedding.android.FlutterActivity {}\n'
          'class B extends io.flutter.embedding.android.'
          'FlutterFragmentActivity {}\n';
      final result = rewriteActivitySuperclass(java, source);
      expect(result.hits, 2);
      expect(
          result.source,
          'class A extends $perchActivity {}\n'
          'class B extends $perchFragment {}\n');
    });

    test('keeps implemented interfaces and generics around it', () {
      const source = 'class M extends FlutterActivity implements Runnable {}\n';
      final result = rewriteActivitySuperclass(java, source);
      expect(result.hits, 1);
      expect(result.source,
          'class M extends $perchActivity implements Runnable {}\n');
    });

    test('whitespace and newlines after extends', () {
      const source = 'class M extends\n    FlutterActivity {}\n';
      final result = rewriteActivitySuperclass(java, source);
      expect(result.hits, 1);
      expect(result.source, contains(perchActivity));
    });

    test('a nested static class is rewritten too', () {
      const source = 'class Outer {\n'
          '  static class Inner extends FlutterActivity {}\n'
          '}\n';
      expect(rewriteActivitySuperclass(java, source).hits, 1);
    });

    test('is idempotent', () {
      final once = rewriteActivitySuperclass(
        java,
        template('3.50.0', 'MainActivity.java.tmpl'),
      );
      final twice = rewriteActivitySuperclass(java, once.source);
      expect(twice.hits, 0);
      expect(twice.source, once.source);
    });

    group('does not match', () {
      for (final source in <String>[
        'class M extends MyFlutterActivity {}',
        'class M extends FlutterActivityAndFragment {}',
        'class M extends FlutterFragmentActivityX {}',
        'class M extends AppCompatActivity {}',
        'class M { FlutterActivity a; }',
        'class M implements FlutterActivity {}',
        '',
      ]) {
        test('"$source"', () {
          final result = rewriteActivitySuperclass(java, source);
          expect(result.hits, 0);
          expect(result.source, source);
        });
      }
    });

    group('comments and strings never count', () {
      for (final entry in <String, String>{
        'line comment': '// class M extends FlutterActivity {}\nclass M {}\n',
        'block comment':
            '/* class M extends FlutterActivity {} */\nclass M {}\n',
        'javadoc': '/**\n * class M extends FlutterActivity\n */\nclass M {}\n',
        'string literal': 'String s = "class M extends FlutterActivity";\n',
        'text block': 'String s = """\nclass M extends FlutterActivity\n""";\n',
      }.entries) {
        test(entry.key, () {
          final result = rewriteActivitySuperclass(java, entry.value);
          expect(result.hits, 0);
          expect(result.source, entry.value);
        });
      }
    });

    group('generic bounds are not superclasses', () {
      for (final source in <String>[
        'class Holder<T extends FlutterActivity> {}\n',
        'class Holder<T extends FlutterFragmentActivity> {}\n',
        'class Holder<T extends FlutterActivity & Runnable> {}\n',
        'class Holder<A, B extends FlutterActivity> {}\n',
        'class Holder<T extends io.flutter.embedding.android.FlutterActivity> '
            '{}\n',
        'class Util {\n  <T extends FlutterActivity> void use(T t) {}\n}\n',
        'interface Maker<T extends FlutterActivity> { T make(); }\n',
        'class Holder<\n    T extends FlutterActivity> {}\n',
      ]) {
        test(source.split('\n').first, () {
          final result = rewriteActivitySuperclass(java, source);
          expect(result.hits, 0);
          expect(result.source, source);
        });
      }

      test('a class with type parameters still rewrites its real superclass',
          () {
        const source = 'class Screen<T> extends FlutterActivity {}\n';
        final result = rewriteActivitySuperclass(java, source);
        expect(result.hits, 1);
        expect(result.source, 'class Screen<T> extends $perchActivity {}\n');
      });

      test('a bound next to a real superclass: only the superclass counts', () {
        const source =
            'class Screen<T extends FlutterActivity> extends FlutterActivity '
            '{}\n';
        final result = rewriteActivitySuperclass(java, source);
        expect(result.hits, 1);
        expect(
          result.source,
          'class Screen<T extends FlutterActivity> extends $perchActivity '
          '{}\n',
        );
      });

      test('a bound on the superclass type argument is not the superclass', () {
        const source = 'class Box extends Base<FlutterActivity> {}\n';
        final result = rewriteActivitySuperclass(java, source);
        expect(result.hits, 0);
        expect(result.source, source);
      });
    });

    test('Kotlin syntax in a .java file is not rewritten', () {
      const source = 'class M : FlutterActivity()\n';
      final result = rewriteActivitySuperclass(java, source);
      expect(result.hits, 0);
      expect(result.source, source);
    });
  });

  group('files that are never rewritten', () {
    test('GeneratedPluginRegistrant.java', () {
      const source =
          'class GeneratedPluginRegistrant extends FlutterActivity {}';
      final result = rewriteActivitySuperclass(
        'android/app/src/main/java/io/flutter/plugins/'
        'GeneratedPluginRegistrant.java',
        source,
      );
      expect(result.hits, 0);
      expect(result.source, source);
    });

    for (final path in <String>[
      'android/app/src/main/AndroidManifest.xml',
      'android/app/build.gradle.kts',
      'lib/main.dart',
      'README.md',
      'android/app/src/main/kotlin/Foo.kts',
    ]) {
      test(path, () {
        const source = 'class M : FlutterActivity()\nclass N extends '
            'FlutterActivity {}\n';
        final result = rewriteActivitySuperclass(path, source);
        expect(result.hits, 0);
        expect(result.source, source);
      });
    }

    test('a Kotlin file named like the registrant is still rewritten', () {
      const source = 'class A : FlutterActivity()\n';
      final result = rewriteActivitySuperclass(
        'android/app/src/main/kotlin/MyGeneratedPluginRegistrant.kt',
        source,
      );
      expect(result.hits, 1);
    });
  });
}
