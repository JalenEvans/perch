import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// V2: the changelog of the release.
///
/// Single source: the repo-root `CHANGELOG.md` is the one that is written;
/// `packages/perch_cli/CHANGELOG.md` is an identical copy (line endings
/// aside), because pub publishes what is inside the package directory. The
/// release notes of a GitHub release are cut out of it by version (see
/// tool/test/release_test.dart).
///
/// The TOP entry (the first `## ` heading after the title) is the current
/// version of the pubspec, as `## <version>`, `## <version> - <date>`,
/// `## [<version>]` or `## [<version>] - <date>`, and its body is not empty.
/// Build metadata (`+1`) of the pubspec version is not part of it.
const String rootChangelog = '../../CHANGELOG.md';
const String packageChangelog = 'CHANGELOG.md';

String lf(String text) => text.replaceAll('\r\n', '\n');

String pubspecVersion() {
  final pubspec = loadYaml(File('pubspec.yaml').readAsStringSync()) as YamlMap;
  final version = '${pubspec['version']}';
  final plus = version.indexOf('+');
  return plus == -1 ? version : version.substring(0, plus);
}

final RegExp heading = RegExp(r'^## \[?([^\]\s]+)\]?(?:\s.*)?$');

/// The `## ` headings of [changelog], with the lines of their bodies.
List<MapEntry<String, List<String>>> sections(String changelog) {
  final out = <MapEntry<String, List<String>>>[];
  for (final line in lf(changelog).split('\n')) {
    final match = heading.firstMatch(line);
    if (match != null) {
      out.add(MapEntry<String, List<String>>(match[1]!, <String>[]));
    } else if (out.isNotEmpty) {
      out.last.value.add(line);
    }
  }
  return out;
}

void main() {
  group('the repo-root CHANGELOG.md', () {
    late String text;
    setUp(() {
      final file = File(rootChangelog);
      expect(file.existsSync(), isTrue, reason: 'no $rootChangelog');
      text = file.readAsStringSync();
    });

    test('starts with a title', () {
      expect(lf(text).trimLeft(), startsWith('# '));
    });

    test('its top entry is the current version', () {
      final all = sections(text);
      expect(all, isNotEmpty, reason: 'no "## <version>" heading');
      expect(all.first.key, pubspecVersion(),
          reason: 'the top entry must be the version being released');
    });

    test('the top entry has a body', () {
      final body = sections(text).first.value.join('\n').trim();
      expect(body, isNotEmpty);
    });

    test('the current version appears once', () {
      expect(
        sections(text).where((s) => s.key == pubspecVersion()),
        hasLength(1),
      );
    });

    test('no entry has an empty body', () {
      for (final section in sections(text)) {
        expect(section.value.join('\n').trim(), isNotEmpty,
            reason: '## ${section.key} is empty');
      }
    });
  });

  group('the copy in the package', () {
    test('exists', () {
      expect(File(packageChangelog).existsSync(), isTrue,
          reason: 'pub publishes CHANGELOG.md from the package directory');
    });

    test('is identical to the repo-root one', () {
      expect(
        lf(File(packageChangelog).readAsStringSync()),
        lf(File(rootChangelog).readAsStringSync()),
      );
    });
  });

  group('the guard itself', () {
    test('reads the headings of every style', () {
      final all = sections(
        '# T\n\n## 0.3.0\n\na\n\n## 0.2.0 - 2026-01-02\n\nb\n\n'
        '## [0.1.0] - 2026-01-01\n\nc\n\n## [0.0.1]\n\nd\n',
      );
      expect(
          all.map((s) => s.key), <String>['0.3.0', '0.2.0', '0.1.0', '0.0.1']);
    });

    test('a prerelease is a version', () {
      expect(sections('## 0.2.0-rc.1\n\nx\n').single.key, '0.2.0-rc.1');
    });

    test('CRLF is read like LF', () {
      expect(sections('## 1.0.0\r\n\r\nx\r\n').single.value.join().trim(), 'x');
    });

    test('### is not a version heading', () {
      expect(sections('## 1.0.0\n\n### Added\n\nx\n'), hasLength(1));
    });
  });
}
