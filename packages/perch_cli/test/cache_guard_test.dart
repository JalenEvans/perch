import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

void main() {
  group('isStrictlyInside', () {
    // child, parent, expected
    final cases = <List<Object>>[
      <Object>['/a/cache/x', '/a/cache', true],
      <Object>['/a/cache/x/y/z', '/a/cache', true],
      <Object>['/a/cache/x', '/a/cache/', true],
      <Object>['/a/cache/x/', '/a/cache', true],
      <Object>['/a/cache/../cache/x', '/a/cache', true],
      <Object>['/a/cache/./x', '/a/cache', true],
      // The parent itself is not strictly inside.
      <Object>['/a/cache', '/a/cache', false],
      <Object>['/a/cache/', '/a/cache', false],
      <Object>['/a/cache', '/a/cache/', false],
      <Object>['/a/cache/.', '/a/cache', false],
      // A sibling that merely shares a name prefix.
      <Object>['/a/cache2', '/a/cache', false],
      <Object>['/a/cache2/x', '/a/cache', false],
      <Object>['/a/cache-old/x', '/a/cache', false],
      // Traversal out of the parent.
      <Object>['/a/cache/..', '/a/cache', false],
      <Object>['/a/cache/../x', '/a/cache', false],
      <Object>['/a/cache/x/../../x', '/a/cache', false],
      <Object>['/a/cache/../../etc', '/a/cache', false],
      <Object>['/a/cache/../cache2/x', '/a/cache', false],
      // Ancestors and unrelated paths.
      <Object>['/a', '/a/cache', false],
      <Object>['/', '/a/cache', false],
      <Object>['/other/x', '/a/cache', false],
      <Object>['/etc/passwd', '/a/cache', false],
      // Relative paths are compared as given.
      <Object>['a/cache/x', 'a/cache', true],
      <Object>['a/cache2/x', 'a/cache', false],
      <Object>['a/cache/../x', 'a/cache', false],
    ];
    for (final c in cases) {
      final child = c[0] as String;
      final parent = c[1] as String;
      final expected = c[2] as bool;
      test('"$child" inside "$parent" is $expected', () {
        expect(isStrictlyInside(child, parent), expected);
      });
    }

    test('the check is not symmetric', () {
      expect(isStrictlyInside('/a/cache/x', '/a/cache'), isTrue);
      expect(isStrictlyInside('/a/cache', '/a/cache/x'), isFalse);
    });
  });
}
