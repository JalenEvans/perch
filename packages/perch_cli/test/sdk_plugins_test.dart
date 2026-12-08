import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/project_inputs.dart';
import 'package:test/test.dart';
import 'package:yaml/yaml.dart';

/// Native plugins that ship with an SDK (`integration_test`, which has Android
/// code and so is in `.flutter-plugins-dependencies`). Their lock entry has a
/// plain string `description` naming the SDK:
/// `{dependency: "direct dev", description: flutter, source: sdk, version: "0.0.0"}`.
///
/// Pinned:
/// - `LockedPackage.sdk` (String?): that name for an `sdk` entry, null for any
///   other source and for an `sdk` entry whose description is not a non-empty
///   string;
/// - `pinPlugins`: `flutter` gives `PinnedPlugin(source: 'sdk', version, sdk:
///   'flutter')` (`PinnedPlugin.sdk`, String?, null for other sources); any
///   other or missing SDK is a `PluginPinException` naming the plugin whose
///   message says `SDK` and names it;
/// - `generateShellPubspec`: `<name>:` then `  sdk: flutter`, inside the marked
///   block, sorted with the others;
/// - `pluginFingerprint`: the line `name@version|sdk|flutter` (the Flutter
///   revision is already part of the shell key).
///
/// The project shell renders no dependencies of its own: it only fingerprints
/// the plugins `readProjectPlugins` returns.
String lockOf(String entries) => 'packages:\n$entries';

const String integrationTestEntry = '''
  integration_test:
    dependency: "direct dev"
    description: flutter
    source: sdk
    version: "0.0.0"
''';

const String hostedEntry = '''
  shared_preferences_android:
    dependency: transitive
    description:
      name: shared_preferences_android
      sha256: "abc123"
      url: "https://pub.dev"
    source: hosted
    version: "2.4.0"
''';

String sdkEntry(String name, String? description) => '''
  $name:
    dependency: "direct main"
${description == null ? '' : '    description: $description\n'}    source: sdk
    version: "0.0.0"
''';

AndroidPlugin android(String name) => AndroidPlugin(
      name: name,
      path: '/somewhere/$name',
      dependencies: const <String>[],
      nativeBuild: true,
    );

const PinnedPlugin integrationTest = PinnedPlugin(
  name: 'integration_test',
  source: 'sdk',
  version: '0.0.0',
  sdk: 'flutter',
);

PinnedPlugin hosted(String name) => PinnedPlugin(
      name: name,
      source: 'hosted',
      version: '1.0.0',
      hostedUrl: 'https://pub.dev',
      sha256: 'abc',
    );

const String template = '''
name: perch_shell
environment:
  sdk: ">=3.0.0 <4.0.0"
dependencies:
  flutter:
    sdk: flutter
  cupertino_icons: ^1.0.0
dev_dependencies:
  flutter_test:
    sdk: flutter
''';

void main() {
  group('parsePubspecLock', () {
    test('an sdk entry keeps its source and the SDK name', () {
      final p = parsePubspecLock(lockOf(integrationTestEntry)).single;
      expect(p.name, 'integration_test');
      expect(p.source, 'sdk');
      expect(p.version, '0.0.0');
      expect(p.sdk, 'flutter');
      expect(p.hostedUrl, isNull);
      expect(p.path, isNull);
    });

    test('another SDK name is recorded as it is', () {
      expect(
          parsePubspecLock(lockOf(sdkEntry('x', 'dart'))).single.sdk, 'dart');
    });

    test('no usable description is no SDK name', () {
      for (final description in <String?>[
        null,
        '""',
        '{name: x}',
        '[flutter]'
      ]) {
        final p = parsePubspecLock(lockOf(sdkEntry('x', description))).single;
        expect(p.source, 'sdk', reason: '$description');
        expect(p.sdk, isNull, reason: '$description');
      }
    });

    test('other sources have none', () {
      expect(parsePubspecLock(lockOf(hostedEntry)).single.sdk, isNull);
    });

    test('the real lock files read their flutter entries', () {
      for (final version in <String>['3.10.6', '3.50.0']) {
        final lock = parsePubspecLock(
          File('test/fixtures/projects/hello-$version/pubspec.lock')
              .readAsStringSync(),
        );
        expect(lock.singleWhere((p) => p.name == 'flutter').sdk, 'flutter',
            reason: version);
      }
    });
  });

  group('pinPlugins', () {
    List<PinnedPlugin> pin(String entries, String name) => pinPlugins(
          <AndroidPlugin>[android(name)],
          parsePubspecLock(lockOf(entries)),
          projectDir: '/proj',
        );

    test('a flutter SDK plugin is pinned to the SDK', () {
      final p = pin(integrationTestEntry, 'integration_test').single;
      expect(p.name, 'integration_test');
      expect(p.source, 'sdk');
      expect(p.version, '0.0.0');
      expect(p.sdk, 'flutter');
      expect(p.path, isNull, reason: 'not the path inside the Flutter SDK');
      expect(p.hostedUrl, isNull);
      expect(p.sha256, isNull);
    });

    test('sorted with the others, which have no SDK', () {
      final pinned = pinPlugins(
        <AndroidPlugin>[
          android('shared_preferences_android'),
          android('integration_test'),
        ],
        parsePubspecLock(lockOf('$integrationTestEntry$hostedEntry')),
        projectDir: '/proj',
      );
      expect(pinned.map((p) => p.name).toList(),
          <String>['integration_test', 'shared_preferences_android']);
      expect(pinned.last.sdk, isNull);
    });

    test('another SDK cannot be pinned, and the message names it', () {
      for (final sdk in <String>['dart', 'fuchsia']) {
        expect(
          () => pin(sdkEntry('x', sdk), 'x'),
          throwsA(
            isA<PluginPinException>().having((e) => e.name, 'name', 'x').having(
                (e) => e.message,
                'message',
                allOf(contains('SDK'), contains('"$sdk"'))),
          ),
        );
      }
    });

    test('a missing SDK name cannot be pinned', () {
      expect(
        () => pin(sdkEntry('x', null), 'x'),
        throwsA(
          isA<PluginPinException>().having((e) => e.name, 'name', 'x').having(
              (e) => e.message,
              'message',
              allOf(contains('SDK'), isNot(contains('null')))),
        ),
      );
    });
  });

  group('generateShellPubspec', () {
    test('renders sdk: flutter, sorted with the others in the marked block',
        () {
      final out = generateShellPubspec(
        template,
        <PinnedPlugin>[hosted('zeta'), integrationTest, hosted('alpha')],
      );
      final deps = (loadYaml(out) as Map)['dependencies'] as Map;
      expect(deps['integration_test'], <String, String>{'sdk': 'flutter'});
      expect(deps['alpha'], '1.0.0');
      expect(deps['cupertino_icons'], '^1.0.0');

      final lines = out.split('\n');
      final at = lines.indexOf('  integration_test:');
      expect(at, greaterThan(lines.indexOf('  alpha: "1.0.0"')));
      expect(at, lessThan(lines.indexOf('  zeta: "1.0.0"')));
      expect(lines[at + 1], '    sdk: flutter');
      // Inside the block: removing the plugins takes it out again.
      expect(generateShellPubspec(out, <PinnedPlugin>[]), template);
    });

    test('extending an extended pubspec changes nothing', () {
      final once =
          generateShellPubspec(template, <PinnedPlugin>[integrationTest]);
      expect(
        generateShellPubspec(once, <PinnedPlugin>[integrationTest]),
        once,
      );
    });
  });

  group('pluginFingerprint', () {
    // Vectors computed with an independent FNV-1a implementation over
    // `integration_test@0.0.0|sdk|flutter` (and the hosted `a` line).
    final a = hosted('a');

    test('the sdk line is name@version|sdk|flutter', () {
      expect(pluginFingerprint(<PinnedPlugin>[integrationTest]), 'fa9d76f1');
      expect(pluginFingerprint(<PinnedPlugin>[a, integrationTest]), '9e782f64');
    });

    test('adding it changes the fingerprint; the order does not matter', () {
      final without = pluginFingerprint(<PinnedPlugin>[a]);
      final with_ = pluginFingerprint(<PinnedPlugin>[a, integrationTest]);
      expect(with_, isNot(without));
      expect(pluginFingerprint(<PinnedPlugin>[integrationTest, a]), with_);
      expect(pluginFingerprint(<PinnedPlugin>[a, integrationTest]), with_);
    });
  });

  group('readProjectPlugins', () {
    Directory project(String lock) {
      final dir = Directory.systemTemp.createTempSync('perch_sdk_plugin_');
      addTearDown(() => dir.deleteSync(recursive: true));
      File('${dir.path}/.flutter-plugins-dependencies').writeAsStringSync(
        jsonEncode(<String, Object?>{
          'plugins': <String, Object?>{
            'android': <Object?>[
              <String, Object?>{
                'name': 'integration_test',
                'path': '/flutter/packages/integration_test/',
                'native_build': true,
                'dependencies': <String>[],
              },
              <String, Object?>{
                'name': 'shared_preferences_android',
                'path': '/pub-cache/shared_preferences_android-2.4.0/',
                'native_build': true,
                'dependencies': <String>[],
              },
            ],
          },
        }),
      );
      File('${dir.path}/pubspec.lock').writeAsStringSync(lock);
      return dir;
    }

    test('a hosted plugin and integration_test: both pinned, no error', () {
      final err = StringBuffer();
      final lock = lockOf('$integrationTestEntry$hostedEntry');
      final result = readProjectPlugins(project(lock).path, err);
      expect(err.toString(), isEmpty);
      expect(result, isNotNull);
      expect(result!.lock, lock);
      expect(
        result.pinned.map((p) => '${p.name}|${p.source}|${p.sdk}').toList(),
        <String>[
          'integration_test|sdk|flutter',
          'shared_preferences_android|hosted|null',
        ],
      );
    });

    test('a plugin of another SDK is reported by name', () {
      final err = StringBuffer();
      final result = readProjectPlugins(
        project(lockOf('${sdkEntry('integration_test', 'dart')}$hostedEntry'))
            .path,
        err,
      );
      expect(result, isNull);
      expect(err.toString(), contains('integration_test'));
      expect(err.toString(), contains('"dart"'));
    });
  });
}
