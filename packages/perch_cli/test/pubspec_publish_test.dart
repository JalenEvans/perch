import 'dart:io';

import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// P1: what `dart pub publish --dry-run` (which CI runs) needs of perch_cli,
/// and the things it cannot see.
///
/// perch_cli is the one published package: no `path:` or `git:` dependency
/// (a path dependency on `perch_protocol` was an unused leftover and is
/// gone), no `dependency_overrides`, no `publish_to: none`. `perch_protocol`
/// stays in the repo, and stays unpublished (`publish_to: none`).
///
/// The package directory is what gets published, so it holds its own
/// `LICENSE` (identical to the root one), `README.md` and `CHANGELOG.md`. A
/// `.pubignore` leaves `test/` out: the fixtures need not ship. (A
/// `.pubignore` replaces `.gitignore` for the directory it is in, so it also
/// lists what `.gitignore` kept out.)
YamlMap pubspec([String path = 'pubspec.yaml']) =>
    loadYaml(File(path).readAsStringSync()) as YamlMap;

String lf(String text) => text.replaceAll('\r\n', '\n');

/// A dependency section with its entries.
Map<String, Object?> deps(YamlMap pubspec, String section) {
  final value = pubspec[section];
  if (value == null) return <String, Object?>{};
  return <String, Object?>{
    for (final e in (value as YamlMap).entries) '${e.key}': e.value,
  };
}

bool isHosted(Object? spec) => spec == null || spec is String;

void main() {
  final spec = pubspec();

  group('dependencies', () {
    for (final section in <String>['dependencies', 'dev_dependencies']) {
      test('$section: hosted packages only, no path: or git:', () {
        deps(spec, section).forEach((name, value) {
          expect(isHosted(value), isTrue,
              reason: '$name is a $section entry that is not hosted: $value');
        });
      });
    }

    test('no dependency_overrides', () {
      expect(spec.containsKey('dependency_overrides'), isFalse);
    });

    test('no dependency on perch_protocol', () {
      for (final section in <String>[
        'dependencies',
        'dev_dependencies',
        'dependency_overrides',
      ]) {
        expect(deps(spec, section).keys, isNot(contains('perch_protocol')));
      }
    });

    test('and nothing in lib or bin imports it', () {
      for (final dir in <String>['lib', 'bin']) {
        for (final file in Directory(dir)
            .listSync(recursive: true)
            .whereType<File>()
            .where((f) => f.path.endsWith('.dart'))) {
          expect(file.readAsStringSync(), isNot(contains('perch_protocol')),
              reason: file.path);
        }
      }
    });

    test('the packages it still needs are there', () {
      expect(deps(spec, 'dependencies').keys,
          containsAll(<String>['args', 'xml', 'yaml']));
    });
  });

  group('what pub needs to publish', () {
    test('no publish_to: none', () {
      expect(spec['publish_to'], isNot('none'));
    });

    test('the executable `perch` is bin/perch.dart, which exists', () {
      final executables = spec['executables'] as YamlMap;
      expect(executables['perch'], 'perch');
      expect(File('bin/perch.dart').existsSync(), isTrue);
    });

    test('repository and issue_tracker are set, as https URLs', () {
      expect('${spec['repository']}', startsWith('https://'));
      expect('${spec['issue_tracker']}', startsWith('https://'));
    });

    test('the description is 60 to 180 characters', () {
      final description = '${spec['description']}';
      expect(description.length, inInclusiveRange(60, 180));
    });

    test('a version and an SDK constraint', () {
      expect('${spec['version']}', isNotEmpty);
      final sdk = '${(spec['environment'] as YamlMap)['sdk']}';
      expect(sdk, contains('>=3.0.0'));
    });

    test('the name is perch_cli', () {
      expect(spec['name'], 'perch_cli');
    });
  });

  group('the files pub publishes', () {
    for (final name in <String>['LICENSE', 'README.md', 'CHANGELOG.md']) {
      test('$name is in the package, not empty', () {
        final file = File(name);
        expect(file.existsSync(), isTrue, reason: 'packages/perch_cli/$name');
        expect(file.readAsStringSync().trim(), isNotEmpty);
      });
    }

    test('LICENSE is the repo-root one', () {
      expect(
        lf(File('LICENSE').readAsStringSync()),
        lf(File('../../LICENSE').readAsStringSync()),
      );
    });

    test('the README says what perch is and how to install it', () {
      final readme = File('README.md').readAsStringSync().toLowerCase();
      expect(readme, contains('perch'));
      expect(readme, contains('dart pub global activate'));
    });
  });

  group('.pubignore', () {
    late List<String> lines;
    setUp(() {
      final file = File('.pubignore');
      expect(file.existsSync(), isTrue, reason: 'no .pubignore');
      lines = lf(file.readAsStringSync())
          .split('\n')
          .map((l) => l.trim())
          .where((l) => l.isNotEmpty && !l.startsWith('#'))
          .toList();
    });

    test('leaves test/ out', () {
      expect(lines.any((l) => l == 'test/' || l == '/test/' || l == 'test'),
          isTrue,
          reason: 'lines: $lines');
    });

    test('and what .gitignore kept out, since it replaces it', () {
      expect(lines, contains('.dart_tool/'));
    });

    test('does not leave out what the package needs', () {
      for (final needed in <String>[
        'lib',
        'lib/',
        'bin',
        'bin/',
        'pubspec.yaml',
        'LICENSE',
        'README.md',
        'CHANGELOG.md',
        '*.dart',
        '*.md',
      ]) {
        expect(lines, isNot(contains(needed)), reason: needed);
      }
    });
  });

  group('perch_protocol stays in the repo, unpublished', () {
    test('publish_to: none', () {
      expect(pubspec('../perch_protocol/pubspec.yaml')['publish_to'], 'none');
    });

    test('and is not a dependency of anything published', () {
      expect(
          deps(spec, 'dependencies').keys, isNot(contains('perch_protocol')));
    });
  });
}
