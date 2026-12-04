import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// `releaseProblems(...)`: what is inconsistent about a release, as messages
/// (empty when consistent). It is what `tool/release_check.dart` prints.
///
/// It reports, each as one message:
/// - `perchVersion` (`cliVersion`) is not the pubspec version (its `+build`
///   part is not part of the version);
/// - the package's CHANGELOG is not the root one, or its LICENSE is not the
///   root one (line endings are ignored, everything else counts);
/// - the root changelog has no non-empty `## <version>` section;
/// - with a [tag]: it is not `v<version>`. [tag] is a bare ref name: a
///   `refs/tags/...` name is not a release tag and is reported.
const String changelog = '''# Changelog

## 0.1.0 - 2026-12-04

- The first release.

''';

const String license = 'MIT License\n\nCopyright (c) 2026\n';

List<String> problems({
  String pubspecVersion = '0.1.0',
  String cliVersion = '0.1.0',
  String? rootChangelog,
  String? packageChangelog,
  String? rootLicense,
  String? packageLicense,
  String? tag,
}) =>
    releaseProblems(
      pubspecVersion: pubspecVersion,
      cliVersion: cliVersion,
      rootChangelog: rootChangelog ?? changelog,
      packageChangelog: packageChangelog ?? rootChangelog ?? changelog,
      rootLicense: rootLicense ?? license,
      packageLicense: packageLicense ?? rootLicense ?? license,
      tag: tag,
    );

String crlf(String text) => text.replaceAll('\n', '\r\n');

void main() {
  group('consistent: no problems', () {
    test('all clean, no tag', () {
      expect(problems(), isEmpty);
    });

    test('all clean, with the tag', () {
      expect(problems(tag: 'v0.1.0'), isEmpty);
    });

    test('build metadata on the pubspec version is not part of it', () {
      expect(problems(pubspecVersion: '0.1.0+3', tag: 'v0.1.0'), isEmpty);
    });

    test('a prerelease, with its tag', () {
      const text = '# Changelog\n\n## 0.2.0-rc.1\n\n- A candidate.\n';
      expect(
        problems(
          pubspecVersion: '0.2.0-rc.1',
          cliVersion: '0.2.0-rc.1',
          rootChangelog: text,
          tag: 'v0.2.0-rc.1',
        ),
        isEmpty,
      );
    });

    for (final heading in <String>[
      '## 0.1.0',
      '## [0.1.0]',
      '## [0.1.0] - 2026-12-04',
    ]) {
      test('heading "$heading"', () {
        expect(
          problems(rootChangelog: '# Changelog\n\n$heading\n\n- x\n'),
          isEmpty,
        );
      });
    }

    test('the copies may differ only in line endings', () {
      expect(problems(packageChangelog: crlf(changelog)), isEmpty);
      expect(problems(packageLicense: crlf(license)), isEmpty);
      expect(
        problems(
          rootChangelog: crlf(changelog),
          packageChangelog: changelog,
          rootLicense: crlf(license),
          packageLicense: license,
        ),
        isEmpty,
      );
    });

    test('a root changelog with CRLF endings has its notes found', () {
      expect(
        problems(
            rootChangelog: crlf(changelog), packageChangelog: crlf(changelog)),
        isEmpty,
      );
    });

    test('older sections do not matter', () {
      const text = '# Changelog\n\n## 0.1.0\n\n- now\n\n## 0.0.9\n\n- old\n';
      expect(problems(rootChangelog: text), isEmpty);
    });
  });

  group('each problem alone', () {
    test('perchVersion is not the pubspec version', () {
      final found = problems(cliVersion: '0.0.9');
      expect(found, hasLength(1));
      expect(found.single, contains('perchVersion'));
      expect(found.single, contains('0.0.9'));
      expect(found.single, contains('0.1.0'));
    });

    test('perchVersion with build metadata is not the version', () {
      final found = problems(pubspecVersion: '0.1.0+3', cliVersion: '0.1.0+3');
      expect(found, hasLength(1));
      expect(found.single, contains('perchVersion'));
    });

    test('a prerelease perchVersion against a plain pubspec version', () {
      final found = problems(cliVersion: '0.1.0-rc.1');
      expect(found, hasLength(1));
    });

    test('the package changelog is not the root one', () {
      final found = problems(
        packageChangelog: changelog.replaceFirst('first', 'second'),
      );
      expect(found, hasLength(1));
      expect(found.single, contains('CHANGELOG.md'));
      expect(found.single, contains('packages/perch_cli'));
    });

    test('the package changelog is missing a line', () {
      expect(problems(packageChangelog: '# Changelog\n'), hasLength(1));
    });

    test('the package changelog differs by a trailing newline', () {
      expect(
        problems(packageChangelog: changelog.trimRight()),
        hasLength(1),
        reason: 'only line endings are ignored',
      );
    });

    test('the package LICENSE is not the root one', () {
      final found = problems(packageLicense: 'Something else\n');
      expect(found, hasLength(1));
      expect(found.single, contains('LICENSE'));
      expect(found.single, contains('packages/perch_cli'));
    });

    test('the package LICENSE is empty', () {
      expect(problems(packageLicense: ''), hasLength(1));
    });

    test('the root changelog has no section for the version', () {
      final found = problems(
        rootChangelog: '# Changelog\n\n## 0.0.9\n\n- old\n',
      );
      expect(found, hasLength(1));
      expect(found.single, contains('0.1.0'));
    });

    test('the section for the version is empty', () {
      final found = problems(
        rootChangelog: '# Changelog\n\n## 0.1.0\n\n## 0.0.9\n\n- old\n',
      );
      expect(found, hasLength(1));
      expect(found.single, contains('0.1.0'));
    });

    test('an empty changelog', () {
      expect(problems(rootChangelog: ''), hasLength(1));
    });

    test('the changelog is for the next version, not this one', () {
      expect(
        problems(
          rootChangelog: '# Changelog\n\n## 0.2.0\n\n- next\n',
        ),
        hasLength(1),
      );
    });

    test('the tag is another version', () {
      final found = problems(tag: 'v0.2.0');
      expect(found, hasLength(1));
      expect(found.single, contains('v0.2.0'));
      expect(found.single, contains('0.1.0'));
    });

    test('a prerelease tag for a plain version, and the reverse', () {
      expect(problems(tag: 'v0.1.0-rc.1'), hasLength(1));
      const text = '# Changelog\n\n## 0.1.0-rc.1\n\n- x\n';
      expect(
        problems(
          pubspecVersion: '0.1.0-rc.1',
          cliVersion: '0.1.0-rc.1',
          rootChangelog: text,
          tag: 'v0.1.0',
        ),
        hasLength(1),
      );
    });

    test('a tag without the v', () {
      expect(problems(tag: '0.1.0'), hasLength(1));
    });

    test('a full ref name is not a release tag', () {
      final found = problems(tag: 'refs/tags/v0.1.0');
      expect(found, hasLength(1));
      expect(found.single, contains('refs/tags/v0.1.0'));
    });

    test('a branch ref name is not a release tag either', () {
      final found = problems(tag: 'refs/heads/main');
      expect(found, hasLength(1));
      expect(found.single, contains('refs/heads/main'));
    });

    test('a tag that is not a version at all', () {
      final found = problems(tag: 'latest');
      expect(found, hasLength(1));
      expect(found.single, contains('latest'));
    });

    test('an empty tag is a tag', () {
      expect(problems(tag: ''), hasLength(1));
    });
  });

  group('several at once', () {
    test('everything wrong: one message per problem', () {
      final found = problems(
        cliVersion: '0.0.9',
        rootChangelog: '# Changelog\n\n## 0.0.9\n\n- old\n',
        packageChangelog: 'different',
        packageLicense: 'different',
        tag: 'v9.9.9',
      );
      expect(found, hasLength(5));
      expect(found.where((p) => p.contains('perchVersion')), hasLength(1));
      expect(
        found.where((p) => p.contains('CHANGELOG.md differs')),
        hasLength(1),
      );
      expect(found.where((p) => p.contains('LICENSE differs')), hasLength(1));
      expect(found.where((p) => p.contains('v9.9.9')), hasLength(1));
      expect(
        found.where((p) => p.contains('0.1.0') && !p.contains('perchVersion')),
        isNotEmpty,
        reason: 'the missing changelog section is named by its version',
      );
    });

    test('two problems, and only those', () {
      final found = problems(cliVersion: '0.0.9', tag: 'v0.2.0');
      expect(found, hasLength(2));
      expect(found.first, contains('perchVersion'));
      expect(found.last, contains('v0.2.0'));
    });

    test('the same version wrong everywhere is reported for each place', () {
      final found = problems(
        pubspecVersion: '1.0.0',
        cliVersion: '0.1.0',
        tag: 'v0.1.0',
      );
      // perchVersion, no changelog section for 1.0.0, and the tag.
      expect(found, hasLength(3));
    });

    test('a tag problem is added to the others, not instead of them', () {
      final without = problems(cliVersion: '0.0.9');
      final withTag = problems(cliVersion: '0.0.9', tag: 'v0.1.0');
      expect(withTag, without, reason: 'a good tag adds nothing');
      expect(problems(cliVersion: '0.0.9', tag: 'nope'), hasLength(2));
    });
  });

  group('the result', () {
    test('is a list of non-empty messages', () {
      final found = problems(cliVersion: '9', packageLicense: 'x', tag: 'y');
      expect(found, isNotEmpty);
      for (final message in found) {
        expect(message.trim(), isNotEmpty);
      }
    });

    test('is the same for the same input', () {
      expect(problems(cliVersion: '9'), problems(cliVersion: '9'));
    });

    test('no tag means no tag message, whatever else is wrong', () {
      final found = problems(cliVersion: '9');
      expect(found.where((p) => p.toLowerCase().contains('tag')), isEmpty);
    });
  });
}
