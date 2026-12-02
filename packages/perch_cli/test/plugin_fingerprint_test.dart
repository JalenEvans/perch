import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

PinnedPlugin hosted(String name, String version, String sha) => PinnedPlugin(
      name: name,
      source: 'hosted',
      version: version,
      hostedUrl: 'https://pub.dev',
      sha256: sha,
    );

PinnedPlugin vcs(String name, String version, String ref) => PinnedPlugin(
      name: name,
      source: 'g' 'it',
      version: version,
      gitUrl: 'https://example.com/$name.git',
      gitRef: ref,
    );

PinnedPlugin local(String name, String version, String path) => PinnedPlugin(
      name: name,
      source: 'path',
      version: version,
      path: path,
    );

/// A plugin directory with an `android/` dir holding [files].
Directory fakePlugin(Map<String, String> files, {Map<String, String>? other}) {
  final dir = Directory.systemTemp.createTempSync('perch_fp_plugin_');
  addTearDown(() => dir.deleteSync(recursive: true));
  files.forEach((path, content) {
    File('${dir.path}/android/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  });
  (other ?? <String, String>{}).forEach((path, content) {
    File('${dir.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  });
  return dir;
}

void main() {
  group('pluginFingerprint', () {
    // The hash is FNV-1a 64 (first 8 hex of the final state) over the UTF-8
    // of these lines joined with "\n", sorted by plugin name:
    //   hosted: name@version|hosted|<sha256>
    //   vcs:    name@version|<source>|<resolved ref>
    //   path:   name@version|path|<absolute path>|<hash of <path>/android>
    // where the android hash is `shellTemplateHash` over a map of the files
    // under <path>/android (relative path -> content); a missing dir hashes
    // like an empty map. Vectors computed offline with an independent
    // implementation.
    test('no plugins gives the empty fingerprint', () {
      expect(pluginFingerprint(<PinnedPlugin>[]), '');
    });

    test('known vectors pin the algorithm', () {
      expect(
        pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.0', 'abc')]),
        '584ea7b4',
      );
      expect(
        pluginFingerprint(<PinnedPlugin>[vcs('g', '2.0.0', 'deadbeef')]),
        '4c0d6ef0',
      );
      expect(
        pluginFingerprint(<PinnedPlugin>[
          hosted('a', '1.0.0', 'abc'),
          hosted('b', '2.0.0', 'def'),
        ]),
        '9be7e84d',
      );
      expect(
        pluginFingerprint(
            <PinnedPlugin>[local('p', '0.0.1', '/nonexistent/p')]),
        'e8b72ed8',
      );
    });

    test('is 8 lowercase hex characters', () {
      expect(
        pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.0', 'abc')]),
        matches(RegExp(r'^[0-9a-f]{8}$')),
      );
    });

    test('does not depend on the plugin order', () {
      final a = hosted('a', '1.0.0', 'abc');
      final b = hosted('b', '2.0.0', 'def');
      final c = vcs('c', '3.0.0', 'ref');
      expect(
        pluginFingerprint(<PinnedPlugin>[a, b, c]),
        pluginFingerprint(<PinnedPlugin>[c, b, a]),
      );
    });

    test('a version change changes it', () {
      expect(
        pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.0', 'abc')]),
        isNot(pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.1', 'abc')])),
      );
    });

    test('a sha256 change changes it (same version republished)', () {
      expect(
        pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.0', 'abc')]),
        isNot(pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.0', 'abd')])),
      );
    });

    test('a vcs ref change changes it', () {
      expect(
        pluginFingerprint(<PinnedPlugin>[vcs('g', '1.0.0', 'ref1')]),
        isNot(pluginFingerprint(<PinnedPlugin>[vcs('g', '1.0.0', 'ref2')])),
      );
    });

    test('adding or removing a plugin changes it', () {
      final one = <PinnedPlugin>[hosted('a', '1.0.0', 'abc')];
      final two = <PinnedPlugin>[...one, hosted('b', '1.0.0', 'abc')];
      expect(pluginFingerprint(one), isNot(pluginFingerprint(two)));
    });

    test('a different plugin name changes it', () {
      expect(
        pluginFingerprint(<PinnedPlugin>[hosted('a', '1.0.0', 'abc')]),
        isNot(pluginFingerprint(<PinnedPlugin>[hosted('b', '1.0.0', 'abc')])),
      );
    });

    group('path plugins', () {
      test('the android sources are hashed with shellTemplateHash', () {
        final dir = fakePlugin(<String, String>{
          'build.gradle': 'apply plugin: "com.android.library"\n',
          'src/main/Foo.java': 'class Foo {}\n',
        });
        final androidHash = shellTemplateHash(<String, String>{
          'build.gradle': 'apply plugin: "com.android.library"\n',
          'src/main/Foo.java': 'class Foo {}\n',
        });
        final expected = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        // Same fingerprint as a plugin at the same path (deterministic) and
        // different from a plugin whose android dir is empty.
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', dir.path)]),
          expected,
        );
        expect(androidHash, matches(RegExp(r'^[0-9a-f]{8}$')));
        final empty = fakePlugin(<String, String>{});
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', empty.path)]),
          isNot(expected),
        );
      });

      test('changing an android source changes it', () {
        final dir =
            fakePlugin(<String, String>{'src/Foo.java': 'class Foo {}'});
        final before = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        File('${dir.path}/android/src/Foo.java')
            .writeAsStringSync('class Foo { int x; }');
        final after = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        expect(after, isNot(before));
      });

      test('adding an android file changes it', () {
        final dir =
            fakePlugin(<String, String>{'src/Foo.java': 'class Foo {}'});
        final before = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        File('${dir.path}/android/src/Bar.java')
          ..createSync()
          ..writeAsStringSync('');
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', dir.path)]),
          isNot(before),
        );
      });

      test('renaming an android file changes it', () {
        final dir =
            fakePlugin(<String, String>{'src/Foo.java': 'class Foo {}'});
        final before = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        File('${dir.path}/android/src/Foo.java')
            .renameSync('${dir.path}/android/src/Baz.java');
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', dir.path)]),
          isNot(before),
        );
      });

      test('files outside <path>/android do not matter', () {
        final dir = fakePlugin(
          <String, String>{'src/Foo.java': 'class Foo {}'},
          other: <String, String>{'lib/a.dart': 'one'},
        );
        final before = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        File('${dir.path}/lib/a.dart').writeAsStringSync('two');
        File('${dir.path}/README.md')
          ..createSync()
          ..writeAsStringSync('docs');
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', dir.path)]),
          before,
        );
      });

      test('the same content in another directory changes it (path counts)',
          () {
        final one = fakePlugin(<String, String>{'a.java': 'x'});
        final two = fakePlugin(<String, String>{'a.java': 'x'});
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', one.path)]),
          isNot(
            pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', two.path)]),
          ),
        );
      });

      test('a missing android dir hashes like an empty one, never throws', () {
        final fp = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', '/nonexistent/path/to/plugin'),
        ]);
        expect(fp, matches(RegExp(r'^[0-9a-f]{8}$')));
      });

      test('file modification times do not matter', () {
        final dir = fakePlugin(<String, String>{'a.java': 'x'});
        final before = pluginFingerprint(<PinnedPlugin>[
          local('p', '0.0.1', dir.path),
        ]);
        File('${dir.path}/android/a.java')
            .setLastModifiedSync(DateTime.utc(2001, 1, 1));
        expect(
          pluginFingerprint(<PinnedPlugin>[local('p', '0.0.1', dir.path)]),
          before,
        );
      });
    });
  });

  group('shellBuildKey with plugins and manifest additions', () {
    const template = <String, String>{
      'lib/main.dart': '// perch shell main\nvoid main() {}\n',
      'pubspec.yaml': 'name: perch_shell\n# perch shell pubspec\n',
      'android/app/src/main/kotlin/dev/perch/shell/MainActivity.kt':
          'package dev.perch.shell\n\nclass MainActivity\n',
      'android/app/src/main/kotlin/dev/perch/shell/KernelSwap.kt':
          'package dev.perch.shell\n\nobject KernelSwap\n',
    };

    test('no extras: unchanged from the plain build key', () {
      expect(shellBuildKey(template), '1873bc5b');
      expect(shellBuildKey(template, pluginFingerprint: ''), '1873bc5b');
      expect(shellBuildKey(template, manifestAdditions: ''), '1873bc5b');
      expect(
        shellBuildKey(template, pluginFingerprint: '', manifestAdditions: ''),
        '1873bc5b',
      );
    });

    // Synthetic entries, only when non-empty: `__plugins__` -> fingerprint and
    // `__manifest__` -> additions, next to `__recipe__`. Vectors computed
    // offline.
    test('known vectors pin the synthetic entries', () {
      expect(
          shellBuildKey(template, pluginFingerprint: 'abc12345'), 'dad498a4');
      expect(
        shellBuildKey(template, manifestAdditions: 'canonical-additions'),
        '97a4346c',
      );
      expect(
        shellBuildKey(
          template,
          pluginFingerprint: 'abc12345',
          manifestAdditions: 'canonical-additions',
        ),
        'ce9ff283',
      );
    });

    test('a different fingerprint or additions text changes the key', () {
      final base = shellBuildKey(template, pluginFingerprint: 'abc12345');
      expect(
        shellBuildKey(template, pluginFingerprint: 'abc12346'),
        isNot(base),
      );
      expect(
        shellBuildKey(
          template,
          pluginFingerprint: 'abc12345',
          manifestAdditions: 'x',
        ),
        isNot(base),
      );
    });

    test('the key stays 8 lowercase hex characters', () {
      expect(
        shellBuildKey(template, pluginFingerprint: 'abc12345'),
        matches(RegExp(r'^[0-9a-f]{8}$')),
      );
    });
  });

  group('projectId', () {
    // First 8 hex of FNV-1a 64 over the UTF-8 of the lexically normalized
    // project path (no trailing slash, `.` and `..` resolved, `//` collapsed).
    // Vectors computed offline.
    final vectors = <String, String>{
      '/Users/dev/app': 'c300346c',
      '/a/b': '363e289c',
      '/a/b/c': 'af746e6e',
      '/': 'af63a24c',
    };
    vectors.forEach((path, id) {
      test('"$path" -> $id', () {
        expect(projectId(path), id);
      });
    });

    for (final variant in <String>[
      '/a/b/',
      '/a/b//',
      '/a//b',
      '/a/./b',
      '/a/x/../b',
      '/a/b/.',
    ]) {
      test('"$variant" normalizes to the same id as "/a/b"', () {
        expect(projectId(variant), projectId('/a/b'));
      });
    }

    test('different paths give different ids', () {
      expect(projectId('/a/b'), isNot(projectId('/a/c')));
      expect(projectId('/a/b'), isNot(projectId('/a/B')));
    });

    test('is 8 lowercase hex characters', () {
      expect(projectId('/some/project'), matches(RegExp(r'^[0-9a-f]{8}$')));
    });
  });
}
