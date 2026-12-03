import 'package:test/test.dart';

import 'support/platform.dart';

/// The portability helpers themselves (C-708).
void main() {
  group('posix', () {
    test('turns backslashes into slashes', () {
      expect(posix(r'C:\Users\me\x'), 'C:/Users/me/x');
      expect(posix(r'a\b/c\d'), 'a/b/c/d');
    });

    test('leaves a POSIX path alone', () {
      expect(posix('/a/b c/d'), '/a/b c/d');
      expect(posix(''), '');
    });
  });

  group('named skips', () {
    test('a skip is false, or says why', () {
      for (final skip in <Object>[
        symlinkSkip,
        chmodSkip,
        ownershipSkip,
        windowsSkip('anything'),
      ]) {
        expect(
            skip is bool ? skip == false : (skip as String).isNotEmpty, isTrue);
      }
    });

    test('they only apply on a Windows host', () {
      expect(windowsSkip('x'), isWindowsHost ? 'x' : false);
      expect(symlinkSkip is String, isWindowsHost);
      expect(chmodSkip is String, isWindowsHost);
      expect(ownershipSkip is String, isWindowsHost);
    });

    test('the reasons are worded for a reader of the report', () {
      if (!isWindowsHost) return;
      expect(symlinkSkip, contains('symbolic links'));
      expect(chmodSkip, contains('chmod'));
      expect(ownershipSkip, contains('ownership'));
    });
  });
}
