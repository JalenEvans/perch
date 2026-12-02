import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

final RegExp literal = RegExp(
  r"const String kShellTemplate\s*=\s*'([A-Za-z0-9+/=]*)';",
);

String extract(String source) {
  final matches = literal.allMatches(source).toList();
  expect(matches, hasLength(1), reason: 'exactly one kShellTemplate literal');
  return matches.single.group(1)!;
}

void main() {
  group('E13 shell template embedding', () {
    final files = <String, String>{
      'lib/main.dart':
          "import 'package:flutter/widgets.dart';\n\nvoid main() {}\n",
      'pubspec.yaml': 'name: perch_shell\n',
      'kotlin/dev/perch/shell/MainActivity.kt':
          'package dev.perch.shell\n\nclass MainActivity\n',
    };

    test('source has exactly one base64 kShellTemplate literal', () {
      final source = generateShellTemplateSource(files);
      expect(literal.allMatches(source), hasLength(1));
      expect(
        RegExp('kShellTemplate').allMatches(source),
        hasLength(1),
        reason: 'the name appears only in its declaration',
      );
    });

    test('round trips through the extracted literal', () {
      final decoded = decodeShellTemplate(
        extract(generateShellTemplateSource(files)),
      );
      expect(decoded, files);
    });

    test('round trips awkward content', () {
      final awkward = <String, String>{
        'empty.txt': '',
        'unicode.txt': 'café ☃ \u{1F426}',
        'quotes.txt': 'it\'s "quoted" \\ back\\slash \$dollar',
        'crlf.txt': 'a\r\nb\r\n',
        'no_newline.txt': 'x',
        'dir with space/file name.dart': 'void main() {}\n',
      };
      final decoded = decodeShellTemplate(
        extract(generateShellTemplateSource(awkward)),
      );
      expect(decoded, awkward);
    });

    test('round trips an empty map', () {
      final source = generateShellTemplateSource(<String, String>{});
      expect(decodeShellTemplate(extract(source)), isEmpty);
    });

    test('is deterministic regardless of insertion order', () {
      final forward = <String, String>{
        'a.txt': '1',
        'b.txt': '2',
        'c/d.txt': '3',
      };
      final backward = <String, String>{
        'c/d.txt': '3',
        'b.txt': '2',
        'a.txt': '1',
      };
      expect(
        generateShellTemplateSource(forward),
        generateShellTemplateSource(backward),
      );
    });

    test('is deterministic across repeated calls', () {
      expect(
        generateShellTemplateSource(files),
        generateShellTemplateSource(files),
      );
    });

    test('different contents give different output', () {
      final changed = <String, String>{
        ...files,
        'pubspec.yaml': 'name: other\n'
      };
      expect(
        generateShellTemplateSource(changed),
        isNot(generateShellTemplateSource(files)),
      );
    });
  });
}
