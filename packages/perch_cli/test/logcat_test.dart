import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

List<String> fixtureLines(String name) => File('test/fixtures/logcat/$name')
    .readAsLinesSync()
    .where((l) => l.trim().isNotEmpty)
    .toList();

const String impeller = '[IMPORTANT:flutter/shell/platform/android/'
    'android_context_gl_impeller.cc(105)] '
    'Using the Impeller rendering backend (OpenGLES).';
const String eglError =
    '[ERROR:flutter/impeller/toolkit/egl/egl.cc(56)] EGL Error: Success '
    '(12288) in ../../../flutter/impeller/toolkit/egl/display.cc:161';
const String vm =
    'The Dart VM service is listening on http://127.0.0.1:34395/z2kf0O0Vlvg=/';

void main() {
  group('E17 stripLogcatPrefix', () {
    final stripped = <String, String>{
      // brief format
      'I/flutter ( 1234): hello': 'hello',
      'E/flutter ( 6645): $eglError': eglError,
      'I/flutter ( 6645): $impeller': impeller,
      'I/flutter ( 6645): $vm': vm,
      'I/flutter (12345): wide pid': 'wide pid',
      'I/flutter (   12): narrow pid': 'narrow pid',
      'D/flutter ( 1234): debug level': 'debug level',
      'W/flutter ( 1234): warn level': 'warn level',
      'I/flutter ( 1234):   indented': '  indented',
      'I/flutter ( 1234): a): b: c': 'a): b: c',
      'I/flutter ( 1234): ': '',
      'I/flutter ( 1234): trailing carriage return\r':
          'trailing carriage return',
      // threadtime format
      '12-01 16:43:46.285  5545  5579 I flutter : hello': 'hello',
      '12-01 17:02:36.557  6645  6679 E flutter : $eglError': eglError,
      '12-01 17:02:36.578  6645  6679 I flutter : $impeller': impeller,
      '12-01 17:02:36.701  6645  6685 I flutter : $vm': vm,
      '12-01 16:43:46.285 12345 12346 D flutter : wide ids': 'wide ids',
      '12-01 16:43:46.285  5545  5579 I flutter : key: value: more':
          'key: value: more',
      '12-01 16:43:46.285  5545  5579 I flutter :   indented': '  indented',
    };
    stripped.forEach((line, message) {
      test('"$line" -> "$message"', () {
        expect(stripLogcatPrefix(line), message);
      });
    });

    for (final line in <String>[
      'D/EGL_emulation( 6645): eglCreateContext: 0xb40000752c1300b0',
      'I/dev.perch.shel( 6645): Late-enabling -Xcheck:jni',
      'I/Perch   ( 6645): Swapped kernel: a -> b',
      '12-01 17:02:35.977  6645  6645 I dev.perch.shel: Late-enabling',
      '12-01 17:02:36.176  6645  6645 D NetworkSecurityConfig: platform',
      '--------- beginning of main',
      '',
      'garbage with no prefix',
      'I/flutterX ( 1234): not our tag',
      'I/myflutter ( 1234): not our tag',
      '12-01 16:43:46.285  5545  5579 I flutterX : not our tag',
    ]) {
      test('returns null for "$line"', () {
        expect(stripLogcatPrefix(line), isNull);
      });
    }

    test('real brief fixture: keeps exactly the flutter-tag lines', () {
      final messages = fixtureLines('brief.txt')
          .map(stripLogcatPrefix)
          .whereType<String>()
          .toList();
      expect(messages, <String>[impeller, vm, eglError]);
    });

    test('real threadtime fixture: keeps exactly the flutter-tag lines', () {
      final messages = fixtureLines('threadtime.txt')
          .map(stripLogcatPrefix)
          .whereType<String>()
          .toList();
      expect(messages, <String>[eglError, eglError, impeller, vm]);
    });

    test('the stripped VM line is still found by parseVmServiceLine', () {
      final url = parseVmServiceLine(
        stripLogcatPrefix('I/flutter ( 6645): $vm')!,
      );
      expect(url, Uri.parse('http://127.0.0.1:34395/z2kf0O0Vlvg=/'));
    });
  });
}
