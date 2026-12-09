import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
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
        a.path: <String, Object?>{'flavor': 'dev'},
        b.path: <String, Object?>{'flavor': 'prod'},
      });
      await Setup(home).go(a.path);
      expect(savedJson(home)[a.path], <String, Object?>{'flavor': 'dev'});
      await Setup(home).go(a.path, <String>['--flavor', 'prod']);
      expect(savedJson(home)[a.path], <String, Object?>{'flavor': 'prod'});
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
      expect(savedJson(home)[project.path], <String, Object?>{'flavor': 'dev'});
    });
  });

  group('wifi install resolves the flavor', () {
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
