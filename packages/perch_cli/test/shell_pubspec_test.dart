import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// The real pubspec of the generic Perch shell (the template to extend).
String get shellPubspec => fixture('projects/perch_shell/pubspec.yaml');

Map<Object?, Object?> parse(String text) =>
    loadYaml(text) as Map<Object?, Object?>;

PinnedPlugin hosted(
  String name,
  String version, {
  String sha = 'abc123',
  String url = 'https://pub.dev',
}) =>
    PinnedPlugin(
      name: name,
      source: 'hosted',
      version: version,
      hostedUrl: url,
      sha256: sha,
    );

void main() {
  group('generateShellPubspec', () {
    test('no plugins: the template comes back unchanged', () {
      expect(
          generateShellPubspec(shellPubspec, <PinnedPlugin>[]), shellPubspec);
    });

    test('adds pinned hosted plugins next to flutter', () {
      final out = generateShellPubspec(shellPubspec, <PinnedPlugin>[
        hosted('shared_preferences_android', '2.5.5'),
        hosted('url_launcher_android', '6.3.35'),
      ]);
      final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
      expect(deps['flutter'], <Object?, Object?>{'sdk': 'flutter'});
      expect(deps['shared_preferences_android'], '2.5.5');
      expect(deps['url_launcher_android'], '6.3.35');
    });

    test('keeps everything else in the template', () {
      final out = generateShellPubspec(shellPubspec, <PinnedPlugin>[
        hosted('url_launcher_android', '6.3.35'),
      ]);
      final before = parse(shellPubspec);
      final after = parse(out);
      for (final key in <String>[
        'name',
        'description',
        'publish_to',
        'version',
        'environment',
        'dev_dependencies',
        'flutter',
      ]) {
        expect(after[key], before[key], reason: key);
      }
    });

    test('a hosted plugin on another server keeps its url', () {
      final out = generateShellPubspec(shellPubspec, <PinnedPlugin>[
        hosted('private_plugin', '1.0.0', url: 'https://pub.example.com'),
      ]);
      final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
      final dep = deps['private_plugin']! as Map<Object?, Object?>;
      expect(dep['version'], '1.0.0');
      final hostedMap = dep['hosted']! as Map<Object?, Object?>;
      expect(hostedMap['name'], 'private_plugin');
      expect(hostedMap['url'], 'https://pub.example.com');
    });

    test('a vcs plugin is pinned to its resolved ref', () {
      final out = generateShellPubspec(shellPubspec, <PinnedPlugin>[
        PinnedPlugin(
          name: 'vcs_plugin',
          source: 'g' 'it',
          version: '1.2.3',
          gitUrl: 'https://example.com/vcs_plugin.git',
          gitRef: '0123456789abcdef0123456789abcdef01234567',
        ),
      ]);
      final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
      final dep = deps['vcs_plugin']! as Map<Object?, Object?>;
      final vcs = dep['g' 'it']! as Map<Object?, Object?>;
      expect(vcs['url'], 'https://example.com/vcs_plugin.git');
      expect(vcs['ref'], '0123456789abcdef0123456789abcdef01234567');
    });

    test('a path plugin uses its absolute path', () {
      final out = generateShellPubspec(shellPubspec, <PinnedPlugin>[
        const PinnedPlugin(
          name: 'my_plugin',
          source: 'path',
          version: '0.1.0',
          path: '/work/plugins/my_plugin',
        ),
      ]);
      final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
      expect(
        deps['my_plugin'],
        <Object?, Object?>{'path': '/work/plugins/my_plugin'},
      );
    });

    test('is deterministic and independent of the plugin order', () {
      final a = hosted('a_android', '1.0.0');
      final b = hosted('b_android', '2.0.0');
      final c = hosted('c_android', '3.0.0');
      expect(
        generateShellPubspec(shellPubspec, <PinnedPlugin>[a, b, c]),
        generateShellPubspec(shellPubspec, <PinnedPlugin>[c, a, b]),
      );
      expect(
        generateShellPubspec(shellPubspec, <PinnedPlugin>[a, b]),
        generateShellPubspec(shellPubspec, <PinnedPlugin>[a, b]),
      );
    });

    test('plugins are listed sorted by name', () {
      final out = generateShellPubspec(shellPubspec, <PinnedPlugin>[
        hosted('z_android', '1.0.0'),
        hosted('a_android', '1.0.0'),
      ]);
      expect(out.indexOf('a_android'), lessThan(out.indexOf('z_android')));
    });

    test('is idempotent: extending an extended pubspec changes nothing', () {
      final plugins = <PinnedPlugin>[hosted('a_android', '1.0.0')];
      final once = generateShellPubspec(shellPubspec, plugins);
      expect(generateShellPubspec(once, plugins), once);
    });

    test('a template without a dependencies map throws FormatException', () {
      expect(
        () => generateShellPubspec('name: x\n', <PinnedPlugin>[
          hosted('a_android', '1.0.0'),
        ]),
        throwsFormatException,
      );
    });
  });

  group('absolutizePubspecPaths', () {
    const projectDir = '/work/app';

    test('a pubspec without path dependencies is returned unchanged', () {
      final text = fixture('projects/hello-3.50.0/pubspec.yaml');
      expect(absolutizePubspecPaths(text, projectDir: projectDir), text);
    });

    test('rewrites path dependencies against the project dir', () {
      final text = fixture('projects/perch_cli/pubspec.yaml');
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
      expect(
        deps['perch_protocol'],
        <Object?, Object?>{'path': '/work/perch_protocol'},
      );
    });

    test('changes only the path lines', () {
      final text = fixture('projects/perch_cli/pubspec.yaml');
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      final before = text.split('\n');
      final after = out.split('\n');
      expect(after.length, before.length);
      final changed = <int>[
        for (var i = 0; i < before.length; i++)
          if (before[i] != after[i]) i,
      ];
      expect(changed, hasLength(1));
      expect(before[changed.single].trim(), startsWith('path:'));
    });

    final cases = <String, String>{
      // input path text -> expected absolute path
      '../plugins/a': '/work/plugins/a',
      './local/a': '/work/app/local/a',
      'local/a': '/work/app/local/a',
      '.': '/work/app',
      '..': '/work',
      '../..': '/',
      'a/../b': '/work/app/b',
      '/already/absolute': '/already/absolute',
    };
    cases.forEach((input, expected) {
      test('path "$input" becomes "$expected"', () {
        final text = 'name: app\ndependencies:\n  dep:\n    path: $input\n';
        final out = absolutizePubspecPaths(text, projectDir: projectDir);
        final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
        expect(deps['dep'], <Object?, Object?>{'path': expected});
      });
    });

    test('handles quoted values and keeps the quote style', () {
      const text = 'dependencies:\n'
          '  a:\n    path: "../a"\n'
          "  b:\n    path: '../b'\n";
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      expect(out, contains('path: "/work/a"'));
      expect(out, contains("path: '/work/b'"));
    });

    test('handles dependencies, dev_dependencies and dependency_overrides', () {
      const text = 'dependencies:\n  a:\n    path: ../a\n'
          'dev_dependencies:\n  b:\n    path: ../b\n'
          'dependency_overrides:\n  c:\n    path: ../c\n';
      final map = parse(
        absolutizePubspecPaths(text, projectDir: projectDir),
      );
      for (final entry in <String, String>{
        'dependencies': 'a',
        'dev_dependencies': 'b',
        'dependency_overrides': 'c',
      }.entries) {
        final section = map[entry.key]! as Map<Object?, Object?>;
        final dep = section[entry.value]! as Map<Object?, Object?>;
        expect(dep['path'], '/work/${entry.value}', reason: entry.key);
      }
    });

    test('handles the flow style `a: {path: ../a}`', () {
      const text = 'dependencies:\n  a: {path: ../a}\n';
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      final deps = parse(out)['dependencies']! as Map<Object?, Object?>;
      expect(deps['a'], <Object?, Object?>{'path': '/work/a'});
    });

    test('does not touch a `path:` key outside the dependency sections', () {
      const text = 'name: app\nflutter:\n  fonts:\n    - family: X\n'
          '      fonts:\n        - asset: a.ttf\n'
          'x_custom:\n  path: ../not_a_dependency\n'
          'dependencies:\n  a:\n    path: ../a\n';
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      expect(out, contains('path: ../not_a_dependency'));
      expect(out, contains('path: /work/a'));
    });

    test('keeps comments and blank lines', () {
      const text = '# top comment\n\ndependencies:\n'
          '  a: # trailing\n    path: ../a # keep me\n';
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      expect(out, contains('# top comment'));
      expect(out, contains('# trailing'));
      expect(out, contains('# keep me'));
    });

    test('a pubspec_overrides.yaml works the same way', () {
      const text = 'dependency_overrides:\n  a:\n    path: ../../packages/a\n';
      final out = absolutizePubspecPaths(text, projectDir: projectDir);
      final map = parse(out)['dependency_overrides']! as Map<Object?, Object?>;
      expect(map['a'], <Object?, Object?>{'path': '/packages/a'});
    });

    test('is idempotent', () {
      final text = fixture('projects/perch_cli/pubspec.yaml');
      final once = absolutizePubspecPaths(text, projectDir: projectDir);
      expect(absolutizePubspecPaths(once, projectDir: projectDir), once);
    });

    test('invalid YAML throws FormatException', () {
      expect(
        () => absolutizePubspecPaths(': : :\n  - [', projectDir: projectDir),
        throwsFormatException,
      );
    });
  });

  group('absolutizeLockPaths', () {
    const projectDir = '/work/app';

    test('a lock without path packages is returned unchanged', () {
      final text = fixture('projects/hello-3.50.0/pubspec.lock');
      expect(absolutizeLockPaths(text, projectDir: projectDir), text);
    });

    test('rewrites a relative path package and clears relative', () {
      final text = fixture('projects/perch_cli/pubspec.lock');
      final out = absolutizeLockPaths(text, projectDir: projectDir);
      final packages = (parse(out)['packages']! as Map<Object?, Object?>);
      final protocol = packages['perch_protocol']! as Map<Object?, Object?>;
      final description = protocol['description']! as Map<Object?, Object?>;
      expect(description['path'], '/work/perch_protocol');
      expect(description['relative'], false);
      expect(protocol['source'], 'path');
      expect(protocol['version'], '0.1.0');
    });

    test('changes only the path and relative lines of that package', () {
      final text = fixture('projects/perch_cli/pubspec.lock');
      final out = absolutizeLockPaths(text, projectDir: projectDir);
      final before = text.split('\n');
      final after = out.split('\n');
      expect(after.length, before.length);
      final changed = <String>[
        for (var i = 0; i < before.length; i++)
          if (before[i] != after[i]) before[i].trim(),
      ];
      expect(changed, hasLength(2));
      expect(changed.first, startsWith('path:'));
      expect(changed.last, 'relative: true');
    });

    test('an absolute path package is unchanged', () {
      const text = 'packages:\n  p:\n    dependency: "direct main"\n'
          '    description:\n      path: "/abs/p"\n      relative: false\n'
          '    source: path\n    version: "0.0.1"\n';
      expect(absolutizeLockPaths(text, projectDir: projectDir), text);
    });

    test('hosted, vcs and sdk packages are untouched', () {
      final text = fixture('projects/hello-3.10.6/pubspec.lock');
      final out = absolutizeLockPaths(text, projectDir: projectDir);
      expect(out, text);
    });

    test('a vcs package whose description path is "." stays as is', () {
      final text = 'packages:\n  p:\n    dependency: "direct main"\n'
          '    description:\n      path: "."\n      ref: main\n'
          '      resolved-ref: "0123456789abcdef0123456789abcdef01234567"\n'
          '      url: "https://example.com/p.git"\n'
          '    source: ${'g' 'it'}\n    version: "1.0.0"\n';
      expect(absolutizeLockPaths(text, projectDir: projectDir), text);
    });

    test('the seeded lock stays a valid lock: same packages, same sdks', () {
      final text = fixture('projects/perch_cli/pubspec.lock');
      final out = absolutizeLockPaths(text, projectDir: projectDir);
      final before = parse(text);
      final after = parse(out);
      expect(
        (after['packages']! as Map<Object?, Object?>).keys.toList(),
        (before['packages']! as Map<Object?, Object?>).keys.toList(),
      );
      expect(after['sdks'], before['sdks']);
    });

    test('is idempotent', () {
      final text = fixture('projects/perch_cli/pubspec.lock');
      final once = absolutizeLockPaths(text, projectDir: projectDir);
      expect(absolutizeLockPaths(once, projectDir: projectDir), once);
    });

    test('invalid YAML throws FormatException', () {
      expect(
        () => absolutizeLockPaths(': : :\n  - [', projectDir: projectDir),
        throwsFormatException,
      );
    });
  });
}
