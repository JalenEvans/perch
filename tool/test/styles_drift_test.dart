import 'dart:io';

import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// T-717: the Android style guard of the Dart template verifier.
///
/// The `values/styles.xml` that an SDK's `flutter create` generates must equal
/// the copy embedded in our shell (`apps/perch_shell/android/app/src/main/res/
/// values/styles.xml`), so a Flutter release that changes its launch theme is
/// noticed by `verify_templates`.
///
/// - `bool stylesDrift(String generatedValuesStyles, String ourValuesStyles)`:
///   true when they differ. Only line endings are ignored (CRLF = LF); any
///   other difference counts, trailing newline and whitespace included.
/// - `String? stylesDriftMessage({required String sdkName, required String
///   generated, required String ours})`: null when there is no drift, else
///   an error that names the SDK, the file (`values/styles.xml`) and the first
///   line that differs (`line N`, counting from 1).
const String ourFile =
    '../apps/perch_shell/android/app/src/main/res/values/styles.xml';

const String generated = '''<?xml version="1.0" encoding="utf-8"?>
<resources>
    <!-- Theme applied to the Android Window while the process is starting -->
    <style name="LaunchTheme" parent="@android:style/Theme.Light.NoTitleBar">
        <item name="android:windowBackground">@drawable/launch_background</item>
    </style>
    <style name="NormalTheme" parent="@android:style/Theme.Light.NoTitleBar">
        <item name="android:windowBackground">?android:colorBackground</item>
    </style>
</resources>
''';

String crlf(String text) => text.replaceAll('\n', '\r\n');

void main() {
  group('stylesDrift', () {
    test('identical files: no drift', () {
      expect(stylesDrift(generated, generated), isFalse);
    });

    test('line endings do not count, whichever side has CRLF', () {
      expect(stylesDrift(crlf(generated), generated), isFalse);
      expect(stylesDrift(generated, crlf(generated)), isFalse);
      expect(stylesDrift(crlf(generated), crlf(generated)), isFalse);
    });

    test('mixed line endings in one file do not count either', () {
      final mixed = generated.replaceFirst('\n', '\r\n');
      expect(stylesDrift(mixed, generated), isFalse);
    });

    test('a changed value is drift', () {
      expect(
        stylesDrift(
          generated,
          generated.replaceFirst('launch_background', 'splash_background'),
        ),
        isTrue,
      );
    });

    test('a new parent theme is drift', () {
      expect(
        stylesDrift(
          generated.replaceAll(
            '@android:style/Theme.Light.NoTitleBar',
            '@android:style/Theme.DeviceDefault.NoActionBar',
          ),
          generated,
        ),
        isTrue,
      );
    });

    test('an extra style is drift', () {
      expect(
        stylesDrift(
          generated.replaceFirst(
            '</resources>',
            '    <style name="Extra"/>\n</resources>',
          ),
          generated,
        ),
        isTrue,
      );
    });

    test('a missing file (empty text) is drift', () {
      expect(stylesDrift('', generated), isTrue);
      expect(stylesDrift(generated, ''), isTrue);
    });

    test('only line endings are ignored: a trailing newline counts', () {
      expect(stylesDrift(generated.trimRight(), generated), isTrue);
    });

    test('indentation counts', () {
      expect(
        stylesDrift(
            generated.replaceFirst('    <style', '  <style'), generated),
        isTrue,
      );
    });

    test('it does not depend on the order of the arguments', () {
      final changed = generated.replaceFirst('Light', 'Dark');
      expect(stylesDrift(changed, generated), stylesDrift(generated, changed));
    });
  });

  group('stylesDriftMessage', () {
    test('null when there is no drift', () {
      expect(
        stylesDriftMessage(
          sdkName: 'flutter-3.50.0',
          generated: crlf(generated),
          ours: generated,
        ),
        isNull,
      );
    });

    test('names the SDK, the file and the first differing line', () {
      final changed = generated.replaceFirst(
        '@drawable/launch_background',
        '@drawable/splash',
      );
      final message = stylesDriftMessage(
        sdkName: 'flutter-3.50.0',
        generated: generated,
        ours: changed,
      );
      expect(message, isNotNull);
      expect(message, contains('flutter-3.50.0'));
      expect(message, contains('values/styles.xml'));
      expect(message, contains('line 5'));
    });

    test('the line number ignores line endings', () {
      final changed = generated.replaceFirst('NormalTheme', 'OtherTheme');
      final message = stylesDriftMessage(
        sdkName: '3.29.3',
        generated: crlf(generated),
        ours: changed,
      );
      expect(message, contains('line 7'));
    });

    test('a change on the first line is line 1', () {
      final message = stylesDriftMessage(
        sdkName: '3.10.6',
        generated: generated,
        ours: generated.replaceFirst('utf-8', 'utf-16'),
      );
      expect(message, contains('line 1'));
    });

    test('a shorter file differs at the first missing line', () {
      final lines = generated.trimRight().split('\n');
      final shorter = '${lines.take(3).join('\n')}\n';
      final message = stylesDriftMessage(
        sdkName: '3.10.6',
        generated: generated,
        ours: shorter,
      );
      expect(message, contains('line 4'));
    });

    test('it agrees with stylesDrift', () {
      for (final other in <String>[
        generated,
        crlf(generated),
        generated.replaceFirst('Light', 'Dark'),
        '',
      ]) {
        expect(
          stylesDriftMessage(
                sdkName: 'sdk',
                generated: generated,
                ours: other,
              ) !=
              null,
          stylesDrift(generated, other),
        );
      }
    });
  });

  group('our own embedded copy', () {
    test('it exists and has no drift against itself in CRLF form', () {
      final ours = File(ourFile).readAsStringSync();
      expect(ours, contains('<resources>'));
      expect(stylesDrift(crlf(ours), ours), isFalse);
    });

    test('a change to it is noticed', () {
      final ours = File(ourFile).readAsStringSync();
      expect(stylesDrift(ours.replaceFirst('<style', '<style x="1"'), ours),
          isTrue);
    });
  });
}
