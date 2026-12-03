import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/shell_template.g.dart' show kShellTemplate;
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
  group('shell template embedding', () {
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

  group('the embedded shell carries the launcher and splash resources', () {
    // Tests run from packages/perch_cli.
    const resPath = 'android/app/src/main/res';
    final shellRes = Directory('../../apps/perch_shell/$resPath');
    final embedded = decodeShellTemplate(kShellTemplate);

    String key(File f) =>
        '$resPath/${f.path.substring(shellRes.path.length + 1).replaceAll(r'\', '/')}';

    List<File> shellFiles() => shellRes
        .listSync(recursive: true, followLinks: false)
        .whereType<File>()
        .toList();

    test('the shell app has resource XML to embed', () {
      expect(shellRes.existsSync(), isTrue, reason: shellRes.path);
      expect(
        shellFiles().where((f) => f.path.endsWith('.xml')),
        isNotEmpty,
      );
    });

    test('every *.xml under res is embedded, with identical content', () {
      final xml = shellFiles().where((f) => f.path.endsWith('.xml'));
      final missing = <String>[];
      final different = <String>[];
      for (final f in xml) {
        final k = key(f);
        final content = embedded[k];
        if (content == null) {
          missing.add(k);
        } else if (content != f.readAsStringSync().replaceAll('\r\n', '\n')) {
          different.add(k);
        }
      }
      expect(missing, isEmpty, reason: 'not embedded: $missing');
      expect(different, isEmpty, reason: 'stale content: $different');
    });

    test('no resource that is not XML is embedded (no png, no webp)', () {
      final resources =
          embedded.keys.where((k) => k.startsWith('$resPath/')).toList();
      expect(resources, isNotEmpty);
      expect(
        resources.where((k) => !k.endsWith('.xml')),
        isEmpty,
        reason: 'binary files cannot live in the text template',
      );
      expect(
        embedded.keys.where((k) => RegExp(r'\.(png|webp|jpe?g)$').hasMatch(k)),
        isEmpty,
      );
    });

    test('nothing embedded under res is missing from the shell app', () {
      final onDisk = shellFiles().map(key).toSet();
      final stale = embedded.keys
          .where((k) => k.startsWith('$resPath/') && !onDisk.contains(k))
          .toList();
      expect(stale, isEmpty, reason: 'embedded but gone from the app: $stale');
    });

    test('the adaptive icon uses the foreground and has a monochrome layer',
        () {
      final xml = embedded['$resPath/mipmap-anydpi-v26/ic_launcher.xml'];
      expect(xml, isNotNull);
      expect(xml, contains('<adaptive-icon'));
      expect(xml, contains('@drawable/ic_launcher_foreground'));
      expect(xml, contains('<monochrome'));
      expect(
        embedded['$resPath/drawable/ic_launcher_foreground.xml'],
        isNotNull,
      );
      expect(
        embedded['$resPath/values/ic_launcher_background.xml'],
        isNotNull,
      );
    });
  });

  group('there is no separate round launcher icon', () {
    test('the shell manifest references no roundIcon', () {
      final manifest = File(
        '../../apps/perch_shell/android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(manifest, isNot(contains('roundIcon')));
      expect(manifest, contains('@mipmap/ic_launcher'));
    });

    test('nothing in the embedded resources refers to ic_launcher_round', () {
      final embedded = decodeShellTemplate(kShellTemplate);
      final offenders = embedded.entries
          .where((e) =>
              e.key.contains('ic_launcher_round') ||
              e.value.contains('ic_launcher_round'))
          .map((e) => e.key)
          .toList();
      expect(offenders, isEmpty);
    });
  });
}
