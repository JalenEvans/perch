import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// `tool/release_assets.dart`: `notes <version> [--changelog <file>]` and
/// `checksums <version>` (reading `sha256sum` output from stdin). The parts of
/// it that are logic live in `perch_tool`; `main()` is wiring.
///
/// - `Map<String, String> parseSha256sumOutput(String text)` (exists): `<digest>
///   <name>` lines as `sha256sum` prints them (`<digest>  <name>`, or
///   `<digest> *<name>` in binary mode; a leading `./` on a name is dropped;
///   blank lines and CRLF are fine) as a map from name to digest. A line of any
///   other shape, or a name twice, is a `ReleaseError`.
/// - `ReleaseAssetsArgs parseReleaseAssetsArgs(List<String> args)`:
///   `ReleaseAssetsArgs` has `command` (`'notes'` or `'checksums'`), `version`
///   and `changelog` (default `CHANGELOG.md`; only `notes` takes
///   `--changelog <file>`, before or after the version). Bad usage throws
///   `VerifyUsageError` (exit code 64): no command, an unknown command (named),
///   a missing or second version, `--changelog` without a file, an unknown
///   option (named), `--changelog` on `checksums`.
/// - `String checksumsFromSha256sum(String sha256sumOutput, String version)`:
///   the `SHA256SUMS` text (as `checksumFile` writes it) for the five
///   `assetNames(version)`. The output must have exactly those five: a missing
///   archive is a `ReleaseError` naming it, and so is an unexpected file
///   (named): extras are NOT ignored, because a stray file in the release
///   directory should stop the release rather than be published unchecked.
///   A bad line or a duplicate is a `ReleaseError` too.
const String d1 =
    'a3f5c1e2b4d6978081726354a3f5c1e2b4d6978081726354a3f5c1e2b4d69780';
const String d2 =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

String sums(String version, {Iterable<String>? only, String digest = d1}) =>
    <String>[
      for (final name in only ?? assetNames(version)) '$digest  $name\n',
    ].join();

void usage(List<String> args, Matcher message) {
  expect(
    () => parseReleaseAssetsArgs(args),
    throwsA(
      isA<VerifyUsageError>()
          .having((e) => e.exitCode, 'exitCode', 64)
          .having((e) => e.message, 'message', message),
    ),
    reason: args.join(' '),
  );
}

void main() {
  group('parseSha256sumOutput', () {
    test('two spaces, as sha256sum prints it', () {
      expect(
        parseSha256sumOutput('$d1  a.tar.gz\n$d2  b.zip\n'),
        <String, String>{'a.tar.gz': d1, 'b.zip': d2},
      );
    });

    test('binary mode: a star before the name', () {
      expect(
          parseSha256sumOutput('$d1 *a.zip\n'), <String, String>{'a.zip': d1});
    });

    test('a leading ./ is dropped', () {
      expect(
        parseSha256sumOutput('$d1  ./a.tar.gz\n'),
        <String, String>{'a.tar.gz': d1},
      );
    });

    test('CRLF and blank lines', () {
      expect(
        parseSha256sumOutput('\r\n$d1  a\r\n\r\n$d2  b\r\n\r\n'),
        <String, String>{'a': d1, 'b': d2},
      );
    });

    test('no trailing newline, trailing spaces', () {
      expect(parseSha256sumOutput('$d1  a'), <String, String>{'a': d1});
      expect(parseSha256sumOutput('$d1  a   \n'), <String, String>{'a': d1});
    });

    test('an uppercase digest is accepted', () {
      final map = parseSha256sumOutput('${d1.toUpperCase()}  a\n');
      expect(map['a']!.toLowerCase(), d1);
    });

    test('empty output: nothing', () {
      expect(parseSha256sumOutput(''), isEmpty);
      expect(parseSha256sumOutput('\n\n'), isEmpty);
    });

    test('the names keep their order of appearance', () {
      expect(
        parseSha256sumOutput('$d1  z\n$d2  a\n').keys.toList(),
        <String>['z', 'a'],
      );
    });

    for (final bad in <String>[
      'hello',
      d1,
      '$d1 ',
      '$d1  ',
      '${d1.substring(1)}  a',
      '${d1}0  a',
      'g${d1.substring(1)}  a',
      '$d1 a',
      '$d1\ta',
      '$d1  a b',
      '$d1   a',
      '  $d1  a',
    ]) {
      test('a bad line "$bad" is an error naming it', () {
        expect(
          () => parseSha256sumOutput('$bad\n'),
          throwsA(
            isA<ReleaseError>().having(
              (e) => e.message,
              'message',
              contains(bad.trimRight()),
            ),
          ),
        );
      });
    }

    test('a good line does not hide a bad one', () {
      expect(
        () => parseSha256sumOutput('$d1  a\nnonsense\n'),
        throwsA(isA<ReleaseError>()),
      );
    });

    test('a name twice is an error naming it', () {
      expect(
        () => parseSha256sumOutput('$d1  a\n$d2  a\n'),
        throwsA(
          isA<ReleaseError>()
              .having((e) => e.message, 'message', contains('a')),
        ),
      );
    });

    test('./a and a are the same name', () {
      expect(
        () => parseSha256sumOutput('$d1  ./a\n$d2  a\n'),
        throwsA(isA<ReleaseError>()),
      );
    });
  });

  group('parseReleaseAssetsArgs', () {
    test('notes <version>', () {
      final args = parseReleaseAssetsArgs(<String>['notes', '0.1.0']);
      expect(args.command, 'notes');
      expect(args.version, '0.1.0');
      expect(args.changelog, 'CHANGELOG.md');
    });

    test('notes <version> --changelog <file>', () {
      final args = parseReleaseAssetsArgs(
        <String>['notes', '0.1.0', '--changelog', 'docs/CHANGES.md'],
      );
      expect(args.version, '0.1.0');
      expect(args.changelog, 'docs/CHANGES.md');
    });

    test('--changelog before the version', () {
      final args = parseReleaseAssetsArgs(
        <String>['notes', '--changelog', 'x.md', '0.1.0'],
      );
      expect(args.version, '0.1.0');
      expect(args.changelog, 'x.md');
    });

    test('a prerelease version', () {
      expect(
        parseReleaseAssetsArgs(<String>['notes', '0.2.0-rc.1']).version,
        '0.2.0-rc.1',
      );
    });

    test('a file with spaces is one argument', () {
      expect(
        parseReleaseAssetsArgs(
          <String>['notes', '1.0.0', '--changelog', 'my dir/C H.md'],
        ).changelog,
        'my dir/C H.md',
      );
    });

    test('checksums <version>', () {
      final args = parseReleaseAssetsArgs(<String>['checksums', '0.1.0']);
      expect(args.command, 'checksums');
      expect(args.version, '0.1.0');
      expect(args.changelog, 'CHANGELOG.md');
    });

    test('no command', () {
      usage(const <String>[], contains('command'));
    });

    test('an unknown command is named', () {
      usage(<String>['frobnicate', '1.0.0'], contains('frobnicate'));
      usage(<String>['--help'], contains('--help'));
    });

    test('notes without a version', () {
      usage(<String>['notes'], contains('version'));
      usage(<String>['notes', '--changelog', 'x.md'], contains('version'));
    });

    test('notes with two versions', () {
      usage(<String>['notes', '1.0.0', '2.0.0'], contains('2.0.0'));
    });

    test('--changelog without a file', () {
      usage(<String>['notes', '1.0.0', '--changelog'], contains('--changelog'));
    });

    test('an unknown option is named', () {
      usage(<String>['notes', '--bogus', '1.0.0'], contains('--bogus'));
      usage(<String>['checksums', '-x', '1.0.0'], contains('-x'));
    });

    test('a version that looks like an option is an option', () {
      usage(<String>['notes', '-1.0.0'], contains('-1.0.0'));
    });

    test('checksums without a version, or with two', () {
      usage(<String>['checksums'], contains('version'));
      usage(<String>['checksums', '1.0.0', '2.0.0'], contains('2.0.0'));
    });

    test('--changelog belongs to notes only', () {
      usage(
        <String>['checksums', '1.0.0', '--changelog', 'x.md'],
        contains('--changelog'),
      );
    });

    test('the error is an Exception', () {
      try {
        parseReleaseAssetsArgs(const <String>[]);
        fail('should have thrown');
      } on VerifyUsageError catch (e) {
        expect(e, isA<Exception>());
      }
    });
  });

  group('checksumsFromSha256sum', () {
    const version = '0.1.0';

    test('exactly the five archives: the SHA256SUMS text', () {
      final text = checksumsFromSha256sum(sums(version), version);
      expect(
          text,
          checksumFile(<String, String>{
            for (final name in assetNames(version)) name: d1,
          }));
      expect(text.trimRight().split('\n'), hasLength(5));
      expect(text.endsWith('\n'), isTrue);
    });

    test('sorted by name, whatever the order of the input', () {
      final reversed = sums(version, only: assetNames(version).reversed);
      expect(
        checksumsFromSha256sum(reversed, version),
        checksumsFromSha256sum(sums(version), version),
      );
    });

    test('./ names, binary-mode stars, CRLF and blank lines are fine', () {
      final messy = <String>[
        for (final name in assetNames(version)) '$d1 *./$name\r\n\r\n',
      ].join();
      expect(
        checksumsFromSha256sum(messy, version),
        checksumsFromSha256sum(sums(version), version),
      );
    });

    test('digests keep their own value, lowercased', () {
      final text = checksumsFromSha256sum(
        sums(version, digest: d2.toUpperCase()),
        version,
      );
      expect(text, contains('$d2  perch-$version-linux-x64.tar.gz\n'));
    });

    test('a prerelease version', () {
      const rc = '0.2.0-rc.1';
      expect(
        checksumsFromSha256sum(sums(rc), rc).trimRight().split('\n'),
        hasLength(5),
      );
    });

    test('a missing archive is named', () {
      final missing = assetNames(version)[2];
      final only = assetNames(version).where((n) => n != missing);
      expect(
        () => checksumsFromSha256sum(sums(version, only: only), version),
        throwsA(
          isA<ReleaseError>()
              .having((e) => e.message, 'message', contains(missing)),
        ),
      );
    });

    test('several missing archives are all named', () {
      final names = assetNames(version);
      final only = names.skip(2);
      expect(
        () => checksumsFromSha256sum(sums(version, only: only), version),
        throwsA(
          isA<ReleaseError>().having(
            (e) => e.message,
            'message',
            allOf(contains(names[0]), contains(names[1])),
          ),
        ),
      );
    });

    test('empty input: every archive is missing', () {
      expect(
        () => checksumsFromSha256sum('', version),
        throwsA(
          isA<ReleaseError>().having(
            (e) => e.message,
            'message',
            contains(assetNames(version).first),
          ),
        ),
      );
    });

    test('an unexpected file is an error naming it (extras are not ignored)',
        () {
      final text = '${sums(version)}$d2  notes.md\n';
      expect(
        () => checksumsFromSha256sum(text, version),
        throwsA(
          isA<ReleaseError>()
              .having((e) => e.message, 'message', contains('notes.md')),
        ),
      );
    });

    test('the archives of another version are unexpected', () {
      expect(
        () => checksumsFromSha256sum(sums('0.2.0'), version),
        throwsA(isA<ReleaseError>()),
      );
    });

    test('missing and unexpected together are both named', () {
      final names = assetNames(version);
      final text = '${sums(version, only: names.skip(1))}$d2  stray.txt\n';
      expect(
        () => checksumsFromSha256sum(text, version),
        throwsA(
          isA<ReleaseError>().having(
            (e) => e.message,
            'message',
            allOf(contains(names.first), contains('stray.txt')),
          ),
        ),
      );
    });

    test('a bad line is an error', () {
      expect(
        () => checksumsFromSha256sum('${sums(version)}garbage\n', version),
        throwsA(isA<ReleaseError>()),
      );
    });

    test('a duplicate is an error', () {
      final first = assetNames(version).first;
      expect(
        () => checksumsFromSha256sum('${sums(version)}$d2  $first\n', version),
        throwsA(isA<ReleaseError>()),
      );
    });

    test('an empty version is an error', () {
      expect(
        () => checksumsFromSha256sum(sums(version), ''),
        throwsA(anyOf(isA<ReleaseError>(), isA<ArgumentError>())),
      );
    });
  });
}
