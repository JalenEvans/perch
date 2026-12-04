import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// The pure parts of a release (V3, V4, V5): the logic behind the release
/// workflow, as functions of `perch_tool` so they are tested without a
/// release.
///
/// Everything here throws [ReleaseError] (`message`; `toString` contains it)
/// for what cannot be released.
///
/// - `ReleaseTag versionFromTag(String tag)`: [tag] is the bare tag name
///   (`github.ref_name`), `v<major>.<minor>.<patch>` with an optional
///   `-<prerelease>` (dot-separated alphanumerics and hyphens). `ReleaseTag`
///   has `version` (without the `v`) and `prerelease` (true when there is a
///   `-<prerelease>`). No leading zeros in the numbers.
/// - `String? checkTagMatchesPubspec(String tag, String pubspecVersion)`:
///   null when the tag is the pubspec's version (build metadata, `+1`, is
///   ignored on the pubspec side); otherwise a message naming both. A tag
///   that is not a release tag gives a message naming the tag.
/// - `String releaseNotes(String changelog, String version)`: the text of
///   the `## <version>` section of [changelog] (also `## <version> - <date>`,
///   `## [<version>]` and `## [<version>] - <date>`): from after its heading to
///   the next `## ` heading or the end, with surrounding blank lines removed,
///   line endings made LF, `###` subsections kept. The version must match
///   exactly. Missing, or with an empty body: [ReleaseError] naming it.
/// - `String checksumFile(Map<String, String> sha256ByName)`: the text of a
///   `SHA256SUMS` file that `sha256sum -c` reads: one `<64 lowercase hex>  <name>`
///   line per entry (two spaces), sorted by name, LF, a final newline; an
///   empty map gives ''. Uppercase digests are lowercased; a digest that is
///   not 64 hex digits, or a name with whitespace or a path separator, is an
///   error.
/// - `const String checksumsFileName = 'SHA256SUMS'`.
/// - `List<String> assetNames(String version)`: the five archives of the
///   release, in this order: `perch-<version>-macos-arm64.tar.gz`,
///   `perch-<version>-macos-x64.tar.gz`, `perch-<version>-linux-x64.tar.gz`,
///   `perch-<version>-linux-arm64.tar.gz`, `perch-<version>-windows-x64.zip`.
///   (macOS and Linux get a `.tar.gz`, Windows a `.zip`. Inside, the folder
///   `perch-<version>-<os>-<arch>/` holds `perch` (`perch.exe` on Windows).)
final RegExp sha256Line = RegExp(r'^[0-9a-f]{64}  \S+$');

const String digestA =
    'a3f5c1e2b4d6978081726354a3f5c1e2b4d6978081726354a3f5c1e2b4d69780';
const String digestB =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

void main() {
  group('versionFromTag', () {
    test('a release', () {
      final tag = versionFromTag('v0.1.0');
      expect(tag.version, '0.1.0');
      expect(tag.prerelease, isFalse);
    });

    test('bigger numbers', () {
      expect(versionFromTag('v12.345.6789').version, '12.345.6789');
      expect(versionFromTag('v1.10.0').version, '1.10.0');
    });

    test('a prerelease', () {
      final tag = versionFromTag('v0.2.0-rc.1');
      expect(tag.version, '0.2.0-rc.1');
      expect(tag.prerelease, isTrue);
    });

    for (final pre in <String>[
      'beta',
      'alpha.2',
      'rc.1',
      'dev-3',
      '0',
      'x.y-z'
    ]) {
      test('prerelease -$pre', () {
        final tag = versionFromTag('v1.0.0-$pre');
        expect(tag.version, '1.0.0-$pre');
        expect(tag.prerelease, isTrue);
      });
    }

    for (final bad in <String>[
      '',
      '0.1.0',
      'V0.1.0',
      'v',
      'v1',
      'v1.2',
      'v1.2.3.4',
      'vfoo',
      'v1.2.x',
      'v01.2.3',
      'v1.02.3',
      'v1.2.03',
      'v1.2.3-',
      'v1.2.3-rc..1',
      'v1.2.3-rc!',
      'v-1.2.3',
      ' v1.2.3',
      'v1.2.3 ',
      'v1.2.3\n',
      'refs/tags/v0.1.0',
      'release-1.2.3',
    ]) {
      test('error for "${bad.replaceAll('\n', r'\n')}"', () {
        expect(
          () => versionFromTag(bad),
          throwsA(
            isA<ReleaseError>()
                .having((e) => e.message, 'message', contains(bad.trim())),
          ),
        );
      });
    }

    test('ReleaseError is an Exception whose text carries the message', () {
      try {
        versionFromTag('nope');
        fail('should have thrown');
      } on ReleaseError catch (e) {
        expect(e, isA<Exception>());
        expect(e.toString(), contains('nope'));
      }
    });
  });

  group('checkTagMatchesPubspec', () {
    test('the same version: null', () {
      expect(checkTagMatchesPubspec('v0.1.0', '0.1.0'), isNull);
      expect(checkTagMatchesPubspec('v0.2.0-rc.1', '0.2.0-rc.1'), isNull);
    });

    test('build metadata on the pubspec side is ignored', () {
      expect(checkTagMatchesPubspec('v0.1.0', '0.1.0+3'), isNull);
    });

    test('a mismatch names both', () {
      final message = checkTagMatchesPubspec('v0.2.0', '0.1.0');
      expect(message, isNotNull);
      expect(message, contains('v0.2.0'));
      expect(message, contains('0.1.0'));
    });

    test('a prerelease tag is not the release version', () {
      expect(checkTagMatchesPubspec('v0.1.0-rc.1', '0.1.0'), isNotNull);
      expect(checkTagMatchesPubspec('v0.1.0', '0.1.0-rc.1'), isNotNull);
    });

    test('a longer number is not the same version', () {
      expect(checkTagMatchesPubspec('v0.1.0', '0.1.00'), isNotNull);
      expect(checkTagMatchesPubspec('v1.1.0', '1.10.0'), isNotNull);
    });

    test('a tag that is not a release tag names the tag', () {
      final message = checkTagMatchesPubspec('latest', '0.1.0');
      expect(message, isNotNull);
      expect(message, contains('latest'));
    });
  });

  group('releaseNotes', () {
    const changelog = '''
# Changelog

All notable changes.

## 0.2.0 - 2026-12-20

### Added

- The second thing.

### Fixed

- A fix.

## 0.1.0 - 2026-12-04

- The first release.
- With two lines.

## 0.0.9

Old news.
''';

    test('that section only, without its heading', () {
      expect(
        releaseNotes(changelog, '0.1.0'),
        '- The first release.\n- With two lines.',
      );
    });

    test('the newest section: subsections are kept', () {
      expect(
        releaseNotes(changelog, '0.2.0'),
        '### Added\n\n- The second thing.\n\n### Fixed\n\n- A fix.',
      );
    });

    test('the last section runs to the end of the file', () {
      expect(releaseNotes(changelog, '0.0.9'), 'Old news.');
    });

    test('CRLF line endings: the notes are LF', () {
      final crlf = changelog.replaceAll('\n', '\r\n');
      final notes = releaseNotes(crlf, '0.1.0');
      expect(notes, '- The first release.\n- With two lines.');
      expect(notes, isNot(contains('\r')));
    });

    for (final heading in <String>[
      '## 0.1.0',
      '## 0.1.0 - 2026-12-04',
      '## [0.1.0]',
      '## [0.1.0] - 2026-12-04',
    ]) {
      test('heading "$heading"', () {
        expect(
          releaseNotes(
              '# Changelog\n\n$heading\n\nNotes.\n\n## 0.0.1\n\nx\n', '0.1.0'),
          'Notes.',
        );
      });
    }

    test('the version must match exactly', () {
      const text = '## 0.1.0-rc.1\n\nRC notes.\n\n## 0.1.0\n\nFinal notes.\n';
      expect(releaseNotes(text, '0.1.0'), 'Final notes.');
      expect(releaseNotes(text, '0.1.0-rc.1'), 'RC notes.');
      expect(() => releaseNotes(text, '0.1'), throwsA(isA<ReleaseError>()));
      expect(() => releaseNotes(text, '0.1.00'), throwsA(isA<ReleaseError>()));
    });

    test('blank lines around the notes are removed, those inside stay', () {
      expect(
        releaseNotes('## 1.0.0\n\n\n\nA\n\nB\n\n\n## 0.9.0\n\nz\n', '1.0.0'),
        'A\n\nB',
      );
    });

    test('a ### heading does not end the section', () {
      expect(
        releaseNotes('## 1.0.0\n\n### Added\n\n- x\n', '1.0.0'),
        '### Added\n\n- x',
      );
    });

    test('a version that is not in the file: an error naming it', () {
      expect(
        () => releaseNotes(changelog, '9.9.9'),
        throwsA(
          isA<ReleaseError>()
              .having((e) => e.message, 'message', contains('9.9.9')),
        ),
      );
    });

    test('an empty section: an error naming it', () {
      expect(
        () => releaseNotes('## 1.0.0\n\n\n## 0.9.0\n\nz\n', '1.0.0'),
        throwsA(
          isA<ReleaseError>()
              .having((e) => e.message, 'message', contains('1.0.0')),
        ),
      );
      expect(
        () => releaseNotes('## 1.0.0\n', '1.0.0'),
        throwsA(isA<ReleaseError>()),
      );
    });

    test('an empty changelog: an error', () {
      expect(() => releaseNotes('', '1.0.0'), throwsA(isA<ReleaseError>()));
    });

    test('an Unreleased section is not a version', () {
      expect(
        () => releaseNotes('## Unreleased\n\n- x\n', '1.0.0'),
        throwsA(isA<ReleaseError>()),
      );
    });
  });

  group('checksumFile', () {
    test('one line per entry, two spaces, sorted by name, LF', () {
      final text = checksumFile(<String, String>{
        'perch-0.1.0-windows-x64.zip': digestB,
        'perch-0.1.0-linux-x64.tar.gz': digestA,
      });
      expect(
          text,
          '$digestA  perch-0.1.0-linux-x64.tar.gz\n'
          '$digestB  perch-0.1.0-windows-x64.zip\n');
    });

    test('every line is what sha256sum -c reads', () {
      final text = checksumFile(<String, String>{
        for (final name in assetNames('0.1.0')) name: digestA,
      });
      final lines = text.trimRight().split('\n');
      expect(lines, hasLength(5));
      for (final line in lines) {
        expect(line, matches(sha256Line));
      }
      expect(text, isNot(contains('\r')));
      expect(text.endsWith('\n'), isTrue);
      expect(text.endsWith('\n\n'), isFalse);
    });

    test('the order does not depend on the map order', () {
      final one = checksumFile(<String, String>{'b': digestA, 'a': digestB});
      final two = checksumFile(<String, String>{'a': digestB, 'b': digestA});
      expect(one, two);
      expect(one.split('\n').first, endsWith('  a'));
    });

    test('sorted by name, not by digest', () {
      final text = checksumFile(<String, String>{'z': digestA, 'a': digestB});
      expect(text.split('\n').first, '$digestB  a');
    });

    test('uppercase digests are lowercased', () {
      expect(
        checksumFile(<String, String>{'f': digestA.toUpperCase()}),
        '$digestA  f\n',
      );
    });

    test('an empty map gives an empty file', () {
      expect(checksumFile(const <String, String>{}), '');
    });

    for (final bad in <String>[
      '',
      'abc',
      '${digestA}0',
      digestA.substring(1),
      'g${digestA.substring(1)}',
      ' $digestA',
    ]) {
      test('a bad digest "$bad" is an error', () {
        expect(
          () => checksumFile(<String, String>{'f': bad}),
          throwsA(isA<ReleaseError>()),
        );
      });
    }

    for (final name in <String>[
      '',
      'a b',
      'a\tb',
      'a\nb',
      'dir/file',
      r'dir\file'
    ]) {
      test('a bad name "${name.replaceAll('\n', r'\n')}" is an error', () {
        expect(
          () => checksumFile(<String, String>{name: digestA}),
          throwsA(isA<ReleaseError>()),
        );
      });
    }

    test('the file name is SHA256SUMS', () {
      expect(checksumsFileName, 'SHA256SUMS');
    });
  });

  group('assetNames', () {
    test('the five archives, in order', () {
      expect(assetNames('0.1.0'), <String>[
        'perch-0.1.0-macos-arm64.tar.gz',
        'perch-0.1.0-macos-x64.tar.gz',
        'perch-0.1.0-linux-x64.tar.gz',
        'perch-0.1.0-linux-arm64.tar.gz',
        'perch-0.1.0-windows-x64.zip',
      ]);
    });

    test('a prerelease version is part of every name', () {
      for (final name in assetNames('0.2.0-rc.1')) {
        expect(name, startsWith('perch-0.2.0-rc.1-'));
      }
      expect(assetNames('0.2.0-rc.1').first,
          'perch-0.2.0-rc.1-macos-arm64.tar.gz');
    });

    test('macOS and Linux are tar.gz, Windows is zip', () {
      final names = assetNames('1.0.0');
      expect(names.where((n) => n.endsWith('.tar.gz')), hasLength(4));
      expect(names.where((n) => n.endsWith('.zip')), <String>[
        'perch-1.0.0-windows-x64.zip',
      ]);
    });

    test('no duplicates, no spaces', () {
      final names = assetNames('1.0.0');
      expect(names.toSet(), hasLength(5));
      for (final name in names) {
        expect(name, isNot(contains(' ')));
      }
    });

    test('an empty version is an error', () {
      expect(() => assetNames(''), throwsA(isA<ArgumentError>()));
    });

    test('the names go straight into a checksum file', () {
      final text = checksumFile(<String, String>{
        for (final name in assetNames('0.1.0')) name: digestA,
      });
      for (final name in assetNames('0.1.0')) {
        expect(text, contains('  $name\n'));
      }
    });
  });
}
