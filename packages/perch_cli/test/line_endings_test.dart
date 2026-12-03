import 'dart:io';

import 'package:test/test.dart';

import 'support/platform.dart';

/// T-716: the files whose bytes matter must be checked out with LF.
///
/// The test fixtures, the shell and loader sources (which are embedded and
/// hashed) and the generated templates are compared byte for byte or hashed.
/// A CRLF checkout (`core.autocrlf=true`, the Windows default) changes their
/// hashes and breaks the tests with confusing diffs. This guard fails first,
/// with the files and the fix: a `.gitattributes` with `* text=auto eol=lf`,
/// or a checkout with `core.autocrlf=false`.
const List<String> binaryExtensions = <String>[
  'png',
  'webp',
  'jpg',
  'jpeg',
  'gif',
  'jar',
  'zip',
  'ico',
  'ttf',
  'otf',
];

bool isText(File file) {
  final name = file.uri.pathSegments.last;
  final dot = name.lastIndexOf('.');
  if (dot < 0) return true;
  return !binaryExtensions.contains(name.substring(dot + 1).toLowerCase());
}

List<File> filesUnder(String path, {bool Function(File file)? where}) {
  final dir = Directory(path);
  if (!dir.existsSync()) return <File>[];
  return dir
      .listSync(recursive: true, followLinks: false)
      .whereType<File>()
      .where((f) => isText(f) && (where == null || where(f)))
      .toList();
}

/// The files in [files] that contain a carriage return.
List<String> withCarriageReturn(Iterable<File> files) => <String>[
      for (final file in files)
        if (file.readAsBytesSync().contains(13)) file.path,
    ];

String advice(String what, List<String> offenders) =>
    '$what contain CR (CRLF line endings):\n  ${offenders.join('\n  ')}\n'
    'Check the repo out with LF: add `* text=auto eol=lf` to .gitattributes '
    'or set core.autocrlf=false, then check the files out again.';

void main() {
  const shell = '../../apps/perch_shell';

  final groups = <String, List<File>>{
    'the test fixtures': filesUnder('test/fixtures'),
    'the shell sources': <File>[
      File('$shell/pubspec.yaml'),
      File('$shell/analysis_options.yaml'),
      ...filesUnder('$shell/lib', where: (f) => f.path.endsWith('.dart')),
      ...filesUnder(
        '$shell/android/app/src/main/kotlin',
        where: (f) => f.path.endsWith('.kt'),
      ),
      ...filesUnder(
        '$shell/android/app/src/main/res',
        where: (f) => f.path.endsWith('.xml'),
      ),
    ],
    'the loader sources': filesUnder(
      '../../apps/perch_loader',
      where: (f) => f.path.endsWith('.java'),
    ),
    'the generated templates': <File>[
      File('lib/src/shell_template.g.dart'),
      File('lib/src/loader_template.g.dart'),
    ],
  };

  group('no CR in the files whose bytes matter', () {
    groups.forEach((what, files) {
      test(what, () {
        expect(files, isNotEmpty, reason: 'no files found for $what');
        for (final file in files) {
          expect(file.existsSync(), isTrue, reason: file.path);
        }
        final offenders = withCarriageReturn(files);
        expect(offenders, isEmpty, reason: advice(what, offenders));
      });
    });

    test('the groups cover what the embed tools read', () {
      expect(groups['the test fixtures']!.length, greaterThan(20));
      expect(
        groups['the shell sources']!.map((f) => posix(f.path)),
        containsAll(<String>[
          '$shell/pubspec.yaml',
          '$shell/analysis_options.yaml',
        ]),
      );
      expect(
        groups['the shell sources']!.any((f) => posix(f.path).endsWith('.kt')),
        isTrue,
      );
      expect(
        groups['the shell sources']!
            .any((f) => posix(f.path).endsWith('values/styles.xml')),
        isTrue,
      );
      expect(
        groups['the loader sources']!
            .any((f) => posix(f.path).endsWith('.java')),
        isTrue,
      );
    });
  });

  group('the guard itself', () {
    late Directory tmp;
    setUp(() => tmp = Directory.systemTemp.createTempSync('perch_eol_'));
    tearDown(() => tmp.deleteSync(recursive: true));

    test('finds a CR, in a text file of any extension', () {
      File('${tmp.path}/a.xml').writeAsStringSync('a\r\nb\n');
      File('${tmp.path}/b.tmpl').writeAsStringSync('a\nb\r\n');
      File('${tmp.path}/c.txt').writeAsStringSync('a\nb\n');
      expect(
        withCarriageReturn(filesUnder(tmp.path))
            .map((p) => p.split(RegExp(r'[/\\]')).last),
        unorderedEquals(<String>['a.xml', 'b.tmpl']),
      );
    });

    test('a lone CR counts', () {
      File('${tmp.path}/a.txt').writeAsStringSync('a\rb');
      expect(withCarriageReturn(filesUnder(tmp.path)), hasLength(1));
    });

    test('skips binary files, which hold CR bytes by chance', () {
      File('${tmp.path}/icon.png').writeAsBytesSync(<int>[137, 80, 13, 10, 26]);
      expect(filesUnder(tmp.path), isEmpty);
    });

    test('the advice names the files and the fix', () {
      final text = advice('the test fixtures', <String>['x/y.xml']);
      expect(text, contains('x/y.xml'));
      expect(text, contains('eol=lf'));
    });
  });
}
