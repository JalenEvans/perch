import 'package:perch_cli/src/host_env.dart';
import 'package:perch_cli/src/paths.dart';
import 'package:test/test.dart';

/// The pure path and environment helpers behind the Windows fixes (T-707,
/// T-708). Provable on any host: Windows-style inputs in plain strings.
///
/// New public functions (in `lib/src/paths.dart` and `lib/src/host_env.dart`):
/// - `String? envValue(Map<String, String> environment, String name,
///   {required String operatingSystem})`: the value of [name], null when
///   absent or empty. On `windows` the name is matched case-insensitively
///   (an exact-case match wins); on every other OS exactly.
/// - `bool samePath(String a, String b)`: the same location, lexically: `\`
///   and `/` alike, `.`/`..` resolved, trailing separators and the case of a
///   drive letter ignored. The rest stays case-sensitive.
/// - `String? relativePathInside(String path, String root)`: [path] relative
///   to [root] (`/`-separated) when it is strictly inside it, same rules as
///   [samePath], else null.
/// - `isStrictlyInside` (existing) follows the same rules when both paths are
///   absolute, Windows-style or not, whatever the host.
/// - the prune of old builds compares directories with [samePath].
void main() {
  group('envValue', () {
    String? win(Map<String, String> env, String name) =>
        envValue(env, name, operatingSystem: 'windows');
    String? posixOs(Map<String, String> env, String name) =>
        envValue(env, name, operatingSystem: 'linux');

    test('windows: any case finds the variable', () {
      final env = <String, String>{
        'Path': r'C:\bin',
        'UserProfile': r'C:\Users\me',
        'LocalAppData': r'C:\Users\me\AppData\Local',
        'PROGRAMFILES': r'C:\Program Files',
      };
      expect(win(env, 'PATH'), r'C:\bin');
      expect(win(env, 'USERPROFILE'), r'C:\Users\me');
      expect(win(env, 'LOCALAPPDATA'), r'C:\Users\me\AppData\Local');
      expect(win(env, 'ProgramFiles'), r'C:\Program Files');
      expect(win(env, 'userprofile'), r'C:\Users\me');
    });

    test('windows: an exact-case match wins over another case', () {
      expect(
        win(<String, String>{'path': 'a', 'Path': 'b', 'PATH': 'c'}, 'Path'),
        'b',
      );
    });

    test('windows: an empty value is no value', () {
      expect(win(<String, String>{'Path': ''}, 'PATH'), isNull);
    });

    test('windows: absent is null', () {
      expect(win(<String, String>{}, 'PATH'), isNull);
    });

    for (final os in <String>['macos', 'linux']) {
      test('$os: names are case-sensitive', () {
        final env = <String, String>{'HOME': '/home/me', 'path': 'x'};
        expect(envValue(env, 'HOME', operatingSystem: os), '/home/me');
        expect(envValue(env, 'home', operatingSystem: os), isNull);
        expect(envValue(env, 'PATH', operatingSystem: os), isNull);
        expect(envValue(env, 'path', operatingSystem: os), 'x');
      });
    }

    test('posix: an empty value is no value', () {
      expect(posixOs(<String, String>{'HOME': ''}, 'HOME'), isNull);
    });
  });

  group('samePath', () {
    const same = <List<String>>[
      <String>[r'C:\a\b', 'C:/a/b'],
      <String>[r'c:\a\b', r'C:\a\b'],
      <String>[r'C:\a\b\', r'C:\a\b'],
      <String>[r'C:\a\b\..\c', r'C:\a\c'],
      <String>[r'C:\a/b\c', r'C:\a\b\c'],
      <String>['/a/b', '/a/b/'],
      <String>['/a/./b', '/a/b'],
      <String>['/a/b/../c', '/a/c'],
      <String>[r'C:\', 'c:/'],
      <String>['a/b', 'a/b/'],
    ];
    for (final pair in same) {
      test('${pair[0]} is ${pair[1]}', () {
        expect(samePath(pair[0], pair[1]), isTrue);
        expect(samePath(pair[1], pair[0]), isTrue, reason: 'both ways');
      });
    }

    const different = <List<String>>[
      <String>[r'C:\a\b', r'C:\a\c'],
      <String>[r'C:\a', r'D:\a'],
      <String>[r'C:\a', r'C:\a\b'],
      <String>['/a', '/A'],
      <String>['/a/b', '/a/bc'],
      <String>['/a', 'a'],
      <String>[r'C:\a', '/a'],
    ];
    for (final pair in different) {
      test('${pair[0]} is not ${pair[1]}', () {
        expect(samePath(pair[0], pair[1]), isFalse);
        expect(samePath(pair[1], pair[0]), isFalse, reason: 'both ways');
      });
    }
  });

  group('relativePathInside', () {
    const inside = <List<String>>[
      <String>[r'C:\proj\sub\a.dart', r'C:\proj', 'sub/a.dart'],
      <String>[r'c:\proj\x', r'C:\proj', 'x'],
      <String>[r'C:\proj\x', r'c:\proj', 'x'],
      <String>['C:/proj/sub/a', r'C:\proj', 'sub/a'],
      <String>[r'C:\proj\sub\', r'C:\proj\', 'sub'],
      <String>[r'C:\x', r'C:\', 'x'],
      <String>['/a/b/c', '/a', 'b/c'],
      <String>['/a/b/', '/a/', 'b'],
      <String>['/x', '/', 'x'],
      <String>['/a/b/../c', '/a', 'c'],
    ];
    for (final c in inside) {
      test('${c[0]} in ${c[1]} is ${c[2]}', () {
        expect(relativePathInside(c[0], c[1]), c[2]);
      });
    }

    const outside = <List<String>>[
      <String>[r'C:\proj', r'C:\proj'],
      <String>[r'C:\proj2\x', r'C:\proj'],
      <String>[r'D:\proj\x', r'C:\proj'],
      <String>[r'C:\proj\..\x', r'C:\proj'],
      <String>[r'C:\', r'C:\proj'],
      <String>['/a', '/a'],
      <String>['/ab/c', '/a'],
      <String>['/A/b', '/a'],
      <String>['/', '/a'],
    ];
    for (final c in outside) {
      test('${c[0]} is not inside ${c[1]}', () {
        expect(relativePathInside(c[0], c[1]), isNull);
      });
    }
  });
}
