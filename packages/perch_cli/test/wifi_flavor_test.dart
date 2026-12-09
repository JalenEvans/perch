import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/project_settings.dart' show projectKey;
import 'package:test/test.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart' show noDirectories;
import 'support/wifi_rig.dart';
import 'wifi_project_test.dart' show fp, projectShell;

/// One `perch-wifi` device entry for every project (A6).
///
/// - `perch setup --wifi` registers it without `--shell`/`--flavor`;
/// - `--flavor f` there, run inside a project, saves
///   `{"<absolute project dir>": {"flavor": "f"}}` into
///   `<HOME>/.perch/projects.json` (other projects kept); without `--flavor`
///   the file is left alone; `--print` saves nothing; outside a project (no
///   pubspec.yaml) `--flavor` is an error; a broken file is replaced;
/// - `perch wifi install` takes the flavor from: `--flavor` (old entries) >
///   the saved one > pubspec `flutter: default-flavor` > the only flavor of
///   the app's Gradle file; several and none chosen: exit 1 listing them and
///   `perch setup --wifi --flavor`; the shell is chosen per project.
class Setup {
  Setup(this.home);
  final String home;
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();
  final List<String> added = <String>[];

  Future<int> go(String project, [List<String> args = const <String>[]]) => run(
        <String>['setup', '--wifi', ...args],
        runner: (e, a) async {
          if (a.contains('add')) added.add(a.last);
          if (a.contains('delete')) {
            return ProcessResult(
                0, 1, '', 'Couldn\'t find device with id "x" in config');
          }
          return ProcessResult(0, 0, '', '');
        },
        out: out,
        err: err,
        operatingSystem: 'macos',
        listDir: noDirectories,
        environment: <String, String>{'HOME': home},
        projectDir: project,
        resolvedExecutable: '/usr/lib/dart/bin/dart',
      );
}

File saved(String home) => File('$home/.perch/projects.json');

Map<String, Object?> savedJson(String home) =>
    jsonDecode(saved(home).readAsStringSync()) as Map<String, Object?>;

const String oneFlavorGradle = '''
android {
    namespace = "com.example.app"
    defaultConfig { applicationId = "com.example.app" }
    flavorDimensions += "env"
    productFlavors {
        create("only") { dimension = "env" }
    }
}
''';

Directory flavored([Map<String, String> extra = const <String, String>{}]) =>
    makeProject(ProjectSpec(helper: true, flavors: true, extraFiles: extra));

/// Pairs a phone with [project]'s [flavor] build, installs, and returns the
/// published flavor.
Future<String?> published(
  WifiRig rig,
  Directory project,
  String? flavor, [
  List<String> options = const <String>[],
]) async {
  final token = await rig.pair(
      shellVersionName: projectShell(rig, fp(project, rig, flavor: flavor)));
  final code = await rig.go(
    <String>['wifi', ...options, 'install', rig.bundle],
    projectDirOverride: project.path,
  );
  expect(code, 0, reason: rig.errText);
  return (await rig.serve.manifest(token)).flavor;
}

const String defaultFlavorPubspec = 'flutter:\n  default-flavor: prod\n';

Directory withDefaultFlavor() {
  final dir = flavored();
  File('${dir.path}/pubspec.yaml').writeAsStringSync(
      'name: app\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n$defaultFlavorPubspec');
  return dir;
}

void main() {
  group('setup --wifi', () {
    test('the registered device has no --shell or --flavor', () async {
      final project = flavored();
      final setup = Setup('${project.path}/home');
      expect(await setup.go(project.path, <String>['--flavor', 'dev']), 0,
          reason: setup.err.toString());
      expect(setup.added, hasLength(1));
      expect(setup.added.single, isNot(contains('--flavor')));
      expect(setup.added.single, isNot(contains('--shell')));
    });

    test('saves the flavor of this project, keeping the others', () async {
      final a = flavored();
      final b = flavored();
      final home = '${a.path}/home';
      await Setup(home).go(a.path, <String>['--flavor', 'dev']);
      await Setup(home).go(b.path, <String>['--flavor', 'prod']);
      expect(savedJson(home), <String, Object?>{
        projectKey(a.path): <String, Object?>{'flavor': 'dev'},
        projectKey(b.path): <String, Object?>{'flavor': 'prod'},
      });
      await Setup(home).go(a.path);
      expect(savedJson(home)[projectKey(a.path)],
          <String, Object?>{'flavor': 'dev'});
      await Setup(home).go(a.path, <String>['--flavor', 'prod']);
      expect(savedJson(home)[projectKey(a.path)],
          <String, Object?>{'flavor': 'prod'});
    });

    test('--print saves nothing', () async {
      final project = flavored();
      final home = '${project.path}/home';
      await Setup(home)
          .go(project.path, <String>['--print', '--flavor', 'dev']);
      expect(saved(home).existsSync(), isFalse);
    });

    test('--flavor outside a project is an error', () async {
      final dir = Directory.systemTemp.createTempSync('perch_no_project_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final setup = Setup('${dir.path}/home');
      expect(await setup.go(dir.path, <String>['--flavor', 'dev']), 1);
      expect(setup.err.toString(), contains('pubspec.yaml'));
      expect(saved('${dir.path}/home').existsSync(), isFalse);
    });

    test('a broken projects.json is replaced', () async {
      final project = flavored();
      final home = '${project.path}/home';
      saved(home)
        ..createSync(recursive: true)
        ..writeAsStringSync('not json');
      expect(
          await Setup(home).go(project.path, <String>['--flavor', 'dev']), 0);
      expect(savedJson(home)[projectKey(project.path)],
          <String, Object?>{'flavor': 'dev'});
    });
  });

  group('wifi install resolves the flavor', () {
    // Keys are the production projectKey (forward slashes). A hand-written
    // file may use backslashes (a Windows path as typed): found all the same.
    test('a hand-written key with backslashes is still found', () async {
      final rig = await WifiRig.start();
      final dir = flavored();
      final key = projectKey(dir.path);
      expect(projectKey(key.replaceAll('/', r'\')), key);
      saved(rig.home)
        ..createSync(recursive: true)
        ..writeAsStringSync(jsonEncode(<String, Object?>{
          key.replaceAll('/', r'\'): <String, Object?>{'flavor': 'prod'},
        }));
      expect(await published(rig, dir, 'prod'), 'prod');
    });

    test('two projects, two flavors, one device entry', () async {
      final rig = await WifiRig.start();
      final a = flavored();
      final b = flavored();
      await Setup(rig.home).go(a.path, <String>['--flavor', 'dev']);
      await Setup(rig.home).go(b.path, <String>['--flavor', 'prod']);
      expect(await published(rig, a, 'dev'), 'dev');
      expect(await published(rig, b, 'prod'), 'prod');
    });

    test('--flavor beats the saved one', () async {
      final rig = await WifiRig.start();
      final dir = flavored();
      await Setup(rig.home).go(dir.path, <String>['--flavor', 'dev']);
      expect(await published(rig, dir, 'prod', <String>['--flavor', 'prod']),
          'prod');
    });

    test('the saved one beats default-flavor', () async {
      final rig = await WifiRig.start();
      final dir = withDefaultFlavor();
      await Setup(rig.home).go(dir.path, <String>['--flavor', 'dev']);
      expect(await published(rig, dir, 'dev'), 'dev');
    });

    test('default-flavor of the pubspec', () async {
      final rig = await WifiRig.start();
      expect(await published(rig, withDefaultFlavor(), 'prod'), 'prod');
    });

    test('the only flavor there is', () async {
      final rig = await WifiRig.start();
      final dir = makeProject(const ProjectSpec(
        helper: true,
        extraFiles: <String, String>{
          'android/app/build.gradle.kts': oneFlavorGradle,
        },
      ));
      expect(await published(rig, dir, 'only'), 'only');
    });

    test('several and none chosen: they are listed', () async {
      final rig = await WifiRig.start();
      await rig.pair();
      final dir = flavored();
      expect(
        await rig.go(<String>['wifi', 'install', rig.bundle],
            projectDirOverride: dir.path),
        1,
      );
      expect(rig.errText, contains('dev'));
      expect(rig.errText, contains('prod'));
      expect(rig.errText, contains('perch setup --wifi --flavor'));
      expect(rig.serve.server.rev, 0);
    });
  });

  // Flavors are not always in the app's own build file: an `apply from:` file,
  // as the kotlin_app fixture has. Every `*.gradle` and `*.gradle.kts` file
  // directly in android/app/ and in android/ is read, their flavors joined.
  const appliedBuild = '''
android {
    namespace = "com.example.app"
    defaultConfig { applicationId = "com.example.app" }
}
apply(from = "flavors.gradle")
''';
  const groovyFlavors = '''
android {
    flavorDimensions "env"
    productFlavors {
        dev { dimension "env" }
        prod { dimension "env" }
    }
}
''';
  const ktsFlavors = '''
android {
    productFlavors {
        create("dev") { dimension = "env" }
        create("prod") { dimension = "env" }
    }
}
''';

  Future<(int, String, WifiRig)> installIn(
    Directory dir, {
    List<String> options = const <String>[],
    void Function(WifiRig rig)? before,
  }) async {
    final rig = await WifiRig.start();
    await rig.pair();
    before?.call(rig);
    final code = await rig.go(
      <String>['wifi', ...options, 'install', rig.bundle],
      projectDirOverride: dir.path,
    );
    return (code, rig.errText, rig);
  }

  group('flavors that are not in the app build file', () {
    for (final (where, file, text) in <(String, String, String)>[
      ('android/app', 'android/app/flavors.gradle', groovyFlavors),
      (
        'android/app (Kotlin DSL)',
        'android/app/flavors.gradle.kts',
        ktsFlavors
      ),
      ('android', 'android/flavors.gradle', groovyFlavors),
      ('android (Kotlin DSL)', 'android/flavors.gradle.kts', ktsFlavors),
    ]) {
      test('found in $where: several, none chosen', () async {
        final dir = makeProject(ProjectSpec(
          helper: true,
          extraFiles: <String, String>{
            'android/app/build.gradle.kts': appliedBuild,
            file: text,
          },
        ));
        final (code, err, rig) = await installIn(dir);
        expect(code, 1);
        expect(err, contains('dev'));
        expect(err, contains('prod'));
        expect(err, contains('perch setup --wifi --flavor'));
        expect(rig.serve.server.rev, 0);
      });
    }

    test('flavors of both files are joined', () async {
      final dir = makeProject(const ProjectSpec(
        helper: true,
        extraFiles: <String, String>{
          'android/app/build.gradle.kts': '''
android {
    productFlavors { create("dev") { dimension = "env" } }
}
''',
          'android/app/flavors.gradle': '''
android {
    productFlavors { prod { dimension = "env" } }
}
''',
        },
      ));
      final (code, err, _) = await installIn(dir);
      expect(code, 1);
      expect(err, contains('dev'));
      expect(err, contains('prod'));
    });

    test('a flavor named only in a comment is not one', () async {
      final dir = makeProject(const ProjectSpec(
        helper: true,
        extraFiles: <String, String>{
          'android/app/flavors.gradle': '''
// android { productFlavors { ghost { } } }
''',
        },
      ));
      final (code, err, _) = await installIn(dir);
      expect(err, isNot(contains('ghost')));
      expect(err, isNot(contains('perch setup --wifi --flavor')));
      expect(code, anyOf(0, 1));
    });

    test('none anywhere: no flavor, as before', () async {
      final rig = await WifiRig.start();
      final dir = makeProject(const ProjectSpec(helper: true));
      expect(await published(rig, dir, null), isNull);
    });
  });

  group('a flavor that is not one of the app\'s', () {
    Directory twoFlavors() => flavored();

    test('a saved one: named, with the current flavors and the command',
        () async {
      final dir = twoFlavors();
      final (code, err, rig) = await installIn(
        dir,
        before: (rig) {
          saved(rig.home)
            ..createSync(recursive: true)
            ..writeAsStringSync(jsonEncode(<String, Object?>{
              projectKey(dir.path): <String, Object?>{'flavor': 'staging'},
            }));
        },
      );
      expect(code, 1);
      expect(err, contains('staging'));
      expect(err, contains('perch setup --wifi --flavor <dev|prod>'));
      expect(rig.serve.server.rev, 0);
    });

    test('a default-flavor too', () async {
      final dir = flavored();
      File('${dir.path}/pubspec.yaml').writeAsStringSync(
          'name: app\nenvironment:\n  sdk: ">=3.0.0 <4.0.0"\n'
          'flutter:\n  default-flavor: staging\n');
      final (code, err, rig) = await installIn(dir);
      expect(code, 1);
      expect(err, contains('staging'));
      expect(err, contains('perch setup --wifi --flavor <dev|prod>'));
      expect(rig.serve.server.rev, 0);
    });

    test('an explicit --flavor is not second-guessed', () async {
      final dir = twoFlavors();
      final (code, err, _) =
          await installIn(dir, options: <String>['--flavor', 'staging']);
      expect(code, 1);
      expect(err, isNot(contains('perch setup --wifi --flavor <')));
    });

    test('with no flavors found there is nothing to compare with', () async {
      final dir = makeProject(const ProjectSpec(helper: true));
      final (_, err, _) = await installIn(
        dir,
        before: (rig) {
          saved(rig.home)
            ..createSync(recursive: true)
            ..writeAsStringSync(jsonEncode(<String, Object?>{
              projectKey(dir.path): <String, Object?>{'flavor': 'staging'},
            }));
        },
      );
      expect(err, isNot(contains('perch setup --wifi --flavor <')));
    });

    test('one of the app\'s flavors passes', () async {
      final rig = await WifiRig.start();
      final dir = twoFlavors();
      await Setup(rig.home).go(dir.path, <String>['--flavor', 'prod']);
      expect(await published(rig, dir, 'prod'), 'prod');
    });
  });

  // With several flavor dimensions Gradle names a build by combining one
  // flavor of each (devFree): the names perch finds are the parts, so the
  // check against them is skipped whenever more than one dimension is
  // declared (any saved or default flavor goes on to the application-id step).
  group('several flavor dimensions', () {
    const twoDimensions = <String, String>{
      'kts list': 'flavorDimensions += listOf("env", "tier")',
      'kts twice': 'flavorDimensions += "env"\nflavorDimensions += "tier"',
      'groovy': 'flavorDimensions "env", "tier"',
      'call': 'flavorDimensions("env", "tier")',
    };

    Directory project(String dimensions, {Map<String, String>? extra}) =>
        makeProject(ProjectSpec(
          helper: true,
          extraFiles: <String, String>{
            'android/app/build.gradle.kts': '''
android {
    namespace = "com.example.app"
    defaultConfig { applicationId = "com.example.app" }
    $dimensions
    productFlavors {
        create("dev") { dimension = "env" }
        create("prod") { dimension = "env" }
        create("free") { dimension = "tier" }
        create("paid") { dimension = "tier" }
    }
}
''',
            ...?extra,
          },
        ));

    Future<String> savedThenInstall(Directory dir, String flavor) async {
      final (_, err, _) = await installIn(dir, before: (rig) {
        saved(rig.home)
          ..createSync(recursive: true)
          ..writeAsStringSync(jsonEncode(<String, Object?>{
            projectKey(dir.path): <String, Object?>{'flavor': flavor},
          }));
      });
      return err;
    }

    twoDimensions.forEach((name, line) {
      test('a combination such as devFree is accepted ($name)', () async {
        final err = await savedThenInstall(project(line), 'devFree');
        expect(err, isNot(contains('perch setup --wifi --flavor <')));
        expect(err, isNot(contains('is not a flavor')));
      });
    });

    test('dimensions declared in an applied file count', () async {
      final dir =
          project('apply(from = "dims.gradle")', extra: <String, String>{
        'android/app/dims.gradle': 'android { flavorDimensions "env", "tier" }',
      });
      final err = await savedThenInstall(dir, 'devFree');
      expect(err, isNot(contains('perch setup --wifi --flavor <')));
    });

    test('with one dimension the check still holds', () async {
      final err = await savedThenInstall(
          project('flavorDimensions += "env"'), 'devFree');
      expect(err, contains('perch setup --wifi --flavor <'));
    });
  });

  group('a .gradle file that cannot be read as text', () {
    test('is skipped, like an unreadable one: no crash, the rest is used',
        () async {
      final dir = flavored();
      File('${dir.path}/android/app/broken.gradle')
          .writeAsBytesSync(<int>[0x61, 0xff, 0xfe, 0x80, 0xc3, 0x28]);
      File('${dir.path}/android/other.gradle.kts')
          .writeAsBytesSync(<int>[0xff, 0xff]);
      final (code, err, rig) = await installIn(dir);
      expect(code, 1);
      expect(err, contains('dev'));
      expect(err, contains('prod'));
      expect(err, contains('perch setup --wifi --flavor'));
      expect(rig.serve.server.rev, 0);
    });

    test('alone: no flavors, as before', () async {
      final rig = await WifiRig.start();
      final dir = makeProject(const ProjectSpec(helper: true));
      File('${dir.path}/android/app/broken.gradle')
          .writeAsBytesSync(<int>[0xff, 0xfe]);
      expect(await published(rig, dir, null), isNull);
    });
  });

  group('the project dev menu header (Android glue, checked as text)', () {
    test("the app's label comes before the project name", () {
      final source = File(
        '../../apps/perch_loader/java/dev/perch/loader/PerchProjectWifi.kt',
      ).readAsStringSync();
      final menu = source.substring(source.indexOf('fun showDevMenu'));
      final label = menu.indexOf('loadLabel(');
      final name = menu.indexOf('?.projectName');
      expect(label, greaterThan(-1));
      expect(name, greaterThan(-1));
      expect(label, lessThan(name));
    });
  });
}
