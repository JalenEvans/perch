import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// `shellTemplateHash` is FNV-1a (64-bit; offset basis 0xcbf29ce484222325,
/// prime 0x100000001b3) over this byte stream: for each entry sorted by path,
/// utf8(path), 0x00, utf8(content), 0x00. The result is the first 8 hex digits
/// of the 16-digit, zero-padded, lowercase hex of the final state.
///
/// The vectors below were computed offline with an independent
/// implementation of that definition.
void main() {
  group('shellTemplateHash', () {
    test('known vectors pin the algorithm', () {
      // Empty input hashes to the FNV offset basis: cbf29ce484222325.
      expect(shellTemplateHash(<String, String>{}), 'cbf29ce4');
      // Full state 7361376a23f779aa.
      expect(shellTemplateHash(<String, String>{'a.txt': 'hello'}), '7361376a');
      // Full state 86f2304f1552e101 (entries are sorted by path first).
      expect(
        shellTemplateHash(<String, String>{'b.txt': '2', 'a.txt': '1'}),
        '86f2304f',
      );
      // Full state f3757bee2bce3cfb.
      expect(
        shellTemplateHash(<String, String>{
          'lib/main.dart': '// perch shell main\nvoid main() {}\n',
          'pubspec.yaml': 'name: perch_shell\n# perch shell pubspec\n',
          'android/app/src/main/kotlin/dev/perch/shell/MainActivity.kt':
              'package dev.perch.shell\n\nclass MainActivity\n',
          'android/app/src/main/kotlin/dev/perch/shell/KernelSwap.kt':
              'package dev.perch.shell\n\nobject KernelSwap\n',
        }),
        'f3757bee',
      );
    });

    test('the path/content boundary is unambiguous', () {
      // 'ab' + 'c' and 'a' + 'bc' would collide without the separators.
      expect(shellTemplateHash(<String, String>{'ab': 'c'}), 'ad22872f');
      expect(shellTemplateHash(<String, String>{'a': 'bc'}), '401801fc');
    });

    test('is 8 lowercase hex characters', () {
      final hash = shellTemplateHash(<String, String>{'x': 'y'});
      expect(hash, matches(RegExp(r'^[0-9a-f]{8}$')));
    });

    test('does not depend on insertion order', () {
      final forward = <String, String>{'a': '1', 'b': '2', 'c/d': '3'};
      final backward = <String, String>{'c/d': '3', 'b': '2', 'a': '1'};
      expect(shellTemplateHash(forward), shellTemplateHash(backward));
    });

    test('changes when a path or content changes', () {
      final base = <String, String>{'a': '1', 'b': '2'};
      final changedContent = <String, String>{'a': '1', 'b': '3'};
      final changedPath = <String, String>{'a': '1', 'c': '2'};
      final extra = <String, String>{'a': '1', 'b': '2', 'c': ''};
      expect(shellTemplateHash(changedContent), isNot(shellTemplateHash(base)));
      expect(shellTemplateHash(changedPath), isNot(shellTemplateHash(base)));
      expect(shellTemplateHash(extra), isNot(shellTemplateHash(base)));
    });

    test('hashes UTF-8 bytes of non-ASCII content', () {
      final a = shellTemplateHash(<String, String>{'u': 'café'});
      final b = shellTemplateHash(<String, String>{'u': 'cafe'});
      expect(a, isNot(b));
    });
  });

  group('shellBuildKey', () {
    const template = <String, String>{
      'lib/main.dart': '// perch shell main\nvoid main() {}\n',
      'pubspec.yaml': 'name: perch_shell\n# perch shell pubspec\n',
      'android/app/src/main/kotlin/dev/perch/shell/MainActivity.kt':
          'package dev.perch.shell\n\nclass MainActivity\n',
      'android/app/src/main/kotlin/dev/perch/shell/KernelSwap.kt':
          'package dev.perch.shell\n\nobject KernelSwap\n',
    };

    test('the recipe version is 1', () {
      expect(kShellRecipeVersion, 1);
    });

    test('known vectors: the template plus a __recipe__ entry', () {
      // Full states: e929248e81edd6d0, 91f3e190e735d93f, 1873bc5b5b8f2998.
      expect(shellBuildKey(<String, String>{}), 'e929248e');
      expect(shellBuildKey(<String, String>{'a.txt': 'hello'}), '91f3e190');
      expect(shellBuildKey(template), '1873bc5b');
    });

    test('equals the template hash with a synthetic recipe entry', () {
      expect(
        shellBuildKey(template),
        shellTemplateHash(<String, String>{
          ...template,
          '__recipe__': kShellRecipeVersion.toString(),
        }),
      );
    });

    test('the recipe entry feeds the hash: version 2 would differ', () {
      // Full state d94a5e5f8f0bed79: pins that the entry is __recipe__ -> '2'.
      expect(
        shellTemplateHash(<String, String>{...template, '__recipe__': '2'}),
        'd94a5e5f',
      );
      expect(shellBuildKey(template), isNot('d94a5e5f'));
    });

    test('differs from the plain template hash', () {
      expect(shellBuildKey(template), isNot(shellTemplateHash(template)));
      // The plain hash vectors are unchanged.
      expect(shellTemplateHash(template), 'f3757bee');
    });

    test('is 8 lowercase hex and independent of insertion order', () {
      final reversed = <String, String>{
        for (final key in template.keys.toList().reversed) key: template[key]!,
      };
      expect(shellBuildKey(reversed), shellBuildKey(template));
      expect(shellBuildKey(template), matches(RegExp(r'^[0-9a-f]{8}$')));
    });

    test('changes when the template changes', () {
      final changed = <String, String>{...template, 'pubspec.yaml': 'x'};
      expect(shellBuildKey(changed), isNot(shellBuildKey(template)));
    });
  });
}
