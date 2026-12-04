import 'dart:async';

import 'package:perch_tool/perch_tool.dart';
import 'package:test/test.dart';

/// T-703: what a check run does, and in which order (the counterpart of
/// `tool/check.sh`).
///
/// `planChecks`, for each package in map order:
///   1. `flutter pub get` (the SDK's flutter, for every package);
///   2. only for `packages/perch_cli` (hard-coded, by that exact key), the two
///      embed checks: `dart run tool/embed_shell.dart --check`, then
///      `dart run tool/embed_loader.dart --check`;
///   3. `dart format --output=none --set-exit-if-changed .` (the SDK's dart,
///      for every package), only if `checkFormat`;
///   4. `flutter analyze --fatal-infos` (Flutter package) or
///      `dart analyze --fatal-infos`;
///   5. `flutter test` or `dart test`, only if `hasTests[package]` is true.
/// Each step has `package` = its map key, `workingDirectory` =
/// `<root>/<package>` (a trailing separator on `root` is dropped), and the
/// titles shown below.
///
/// `runChecks` runs the steps one at a time, logs a header (naming the
/// package and the title) before each, stops at the first non-zero exit code
/// and returns it (0 when everything passed).
const SdkPaths sdk = SdkPaths(
  sdkDir: '/sdk',
  flutter: '/sdk/bin/flutter',
  dart: '/sdk/bin/cache/dart-sdk/bin/dart',
);

const String protocol = 'packages/perch_protocol';
const String cli = 'packages/perch_cli';
const String shell = 'apps/perch_shell';

const Map<String, bool> repo = <String, bool>{
  protocol: false,
  cli: false,
  shell: true,
};

const Map<String, bool> allTests = <String, bool>{
  protocol: true,
  cli: true,
  shell: true,
};

List<CheckStep> plan({
  Map<String, bool> packages = repo,
  Map<String, bool> tests = allTests,
  bool format = true,
  String root = '/repo',
}) =>
    planChecks(
      root: root,
      sdk: sdk,
      checkFormat: format,
      isFlutterPackage: packages,
      hasTests: tests,
    );

List<CheckStep> of(List<CheckStep> steps, String package) =>
    steps.where((s) => s.package == package).toList();

List<String> titles(List<CheckStep> steps) =>
    steps.map((s) => s.title).toList();

CheckStep step(String title) => CheckStep(
      package: 'packages/x',
      title: title,
      executable: 'tool',
      arguments: <String>[title],
      workingDirectory: '/repo/packages/x',
    );

void main() {
  group('the steps of a Dart package', () {
    test('pub get, format, analyze, test, in that order', () {
      expect(titles(of(plan(), protocol)), <String>[
        'flutter pub get',
        'dart format',
        'dart analyze',
        'dart test',
      ]);
    });

    test('with the commands of check.sh', () {
      final steps = of(plan(), protocol);
      expect(steps[0].executable, sdk.flutter);
      expect(steps[0].arguments, <String>['pub', 'get']);
      expect(steps[1].executable, sdk.dart);
      expect(steps[1].arguments, <String>[
        'format',
        '--output=none',
        '--set-exit-if-changed',
        '.',
      ]);
      expect(steps[2].executable, sdk.dart);
      expect(steps[2].arguments, <String>['analyze', '--fatal-infos']);
      expect(steps[3].executable, sdk.dart);
      expect(steps[3].arguments, <String>['test']);
    });
  });

  group('the steps of a Flutter package', () {
    test('flutter analyze and flutter test, dart format', () {
      final steps = of(plan(), shell);
      expect(titles(steps), <String>[
        'flutter pub get',
        'dart format',
        'flutter analyze',
        'flutter test',
      ]);
      expect(steps[0].executable, sdk.flutter);
      expect(steps[1].executable, sdk.dart,
          reason: 'format always uses the SDK\'s dart');
      expect(steps[2].executable, sdk.flutter);
      expect(steps[2].arguments, <String>['analyze', '--fatal-infos']);
      expect(steps[3].executable, sdk.flutter);
      expect(steps[3].arguments, <String>['test']);
    });

    test('a Flutter package never runs `dart analyze` or `dart test`', () {
      final steps = of(plan(), shell);
      expect(
        steps
            .where((s) => s.executable == sdk.dart && s.title != 'dart format'),
        isEmpty,
      );
    });

    test('a Dart package never runs `flutter analyze` or `flutter test`', () {
      final steps = of(plan(), protocol);
      expect(
        steps.where(
            (s) => s.title == 'flutter analyze' || s.title == 'flutter test'),
        isEmpty,
      );
    });
  });

  group('perch_cli has the embed checks, right after pub get', () {
    test('order', () {
      expect(titles(of(plan(), cli)), <String>[
        'flutter pub get',
        'embedded shell template is up to date',
        'embedded loader template is up to date',
        'dart format',
        'dart analyze',
        'dart test',
      ]);
    });

    test('the commands', () {
      final steps = of(plan(), cli);
      expect(steps[1].executable, sdk.dart);
      expect(steps[1].arguments, <String>[
        'run',
        'tool/embed_shell.dart',
        '--check',
      ]);
      expect(steps[2].executable, sdk.dart);
      expect(steps[2].arguments, <String>[
        'run',
        'tool/embed_loader.dart',
        '--check',
      ]);
    });

    test('they run in the package, like every other step', () {
      for (final s in of(plan(), cli)) {
        expect(s.workingDirectory, '/repo/packages/perch_cli', reason: s.title);
      }
    });

    test('they run even without the format check or tests', () {
      final steps = of(
        plan(format: false, tests: const <String, bool>{}),
        cli,
      );
      expect(titles(steps), <String>[
        'flutter pub get',
        'embedded shell template is up to date',
        'embedded loader template is up to date',
        'dart analyze',
      ]);
    });

    test('no other package has them', () {
      for (final package in <String>[protocol, shell]) {
        expect(
          titles(of(plan(), package)).where((t) => t.startsWith('embedded')),
          isEmpty,
          reason: package,
        );
      }
    });

    test('a package that is only named like it does not get them', () {
      final steps = plan(
        packages: const <String, bool>{'packages/perch_cli_extras': false},
        tests: const <String, bool>{},
      );
      expect(titles(steps).where((t) => t.startsWith('embedded')), isEmpty);
    });
  });

  group('format only when checkFormat', () {
    test('off: no format step in any package', () {
      final steps = plan(format: false);
      expect(titles(steps).where((t) => t.contains('format')), isEmpty);
      expect(titles(of(steps, protocol)), <String>[
        'flutter pub get',
        'dart analyze',
        'dart test',
      ]);
      expect(titles(of(steps, shell)), <String>[
        'flutter pub get',
        'flutter analyze',
        'flutter test',
      ]);
    });

    test('on: one format step per package', () {
      final steps = plan();
      expect(
        steps.where((s) => s.title == 'dart format'),
        hasLength(repo.length),
      );
    });
  });

  group('tests only when the package has some', () {
    test('false and missing keys plan no test step', () {
      final steps = plan(
        tests: const <String, bool>{protocol: false, shell: true},
      );
      expect(titles(of(steps, protocol)), isNot(contains('dart test')));
      expect(titles(of(steps, cli)), isNot(contains('dart test')),
          reason: 'a missing key means no tests');
      expect(titles(of(steps, shell)), contains('flutter test'));
    });

    test('the analyze step is still planned', () {
      final steps = plan(tests: const <String, bool>{});
      expect(titles(of(steps, protocol)), contains('dart analyze'));
      expect(titles(of(steps, shell)), contains('flutter analyze'));
    });

    test('no hasTests at all means no tests anywhere', () {
      final steps = planChecks(
        root: '/repo',
        sdk: sdk,
        checkFormat: true,
        isFlutterPackage: repo,
      );
      expect(
        titles(steps).where((t) => t.endsWith(' test')),
        isEmpty,
      );
    });
  });

  group('where and in which order', () {
    test('the working directory is <root>/<package>', () {
      final steps = plan();
      for (final package in repo.keys) {
        for (final s in of(steps, package)) {
          expect(s.workingDirectory, '/repo/$package', reason: s.title);
        }
      }
    });

    test('a trailing separator on the root is dropped', () {
      for (final s in plan(root: '/repo/')) {
        expect(s.workingDirectory, isNot(contains('//')));
        expect(s.workingDirectory, startsWith('/repo/'));
      }
    });

    test('a Windows root keeps its own separators', () {
      final steps = plan(root: r'C:\work\perch');
      expect(
        steps.first.workingDirectory,
        startsWith(r'C:\work\perch'),
      );
      expect(steps.first.workingDirectory, endsWith('packages/perch_protocol'));
    });

    test('the package of a step is its key', () {
      final steps = plan();
      expect(steps.map((s) => s.package).toSet(), repo.keys.toSet());
    });

    test('packages run in map order, each one complete before the next', () {
      final steps = plan();
      expect(steps.map((s) => s.package).toSet().toList(), <String>[
        protocol,
        cli,
        shell,
      ]);
      var last = '';
      final seen = <String>[];
      for (final s in steps) {
        if (s.package != last) {
          expect(seen, isNot(contains(s.package)), reason: 'not interleaved');
          seen.add(s.package);
          last = s.package;
        }
      }
    });

    test('a different map order gives a different plan order', () {
      final steps = plan(
        packages: const <String, bool>{shell: true, protocol: false},
      );
      expect(steps.first.package, shell);
      expect(steps.last.package, protocol);
    });

    test('an empty map plans nothing', () {
      expect(plan(packages: const <String, bool>{}), isEmpty);
    });

    test('the same input gives the same plan', () {
      final a = plan();
      final b = plan();
      expect(a.length, b.length);
      for (var i = 0; i < a.length; i++) {
        expect(a[i].title, b[i].title);
        expect(a[i].arguments, b[i].arguments);
      }
    });
  });

  group('runChecks', () {
    test('runs every step in order and returns 0', () async {
      final ran = <String>[];
      final code = await runChecks(
        steps: <CheckStep>[step('a'), step('b'), step('c')],
        runner: (s) async {
          ran.add(s.title);
          return 0;
        },
      );
      expect(code, 0);
      expect(ran, <String>['a', 'b', 'c']);
    });

    test('logs a header naming the package and the title, before each step',
        () async {
      final events = <String>[];
      await runChecks(
        steps: <CheckStep>[step('first'), step('second')],
        runner: (s) async {
          events.add('run ${s.title}');
          return 0;
        },
        log: (message) => events.add('log $message'),
      );
      expect(events, hasLength(4));
      expect(events[0],
          allOf(startsWith('log '), contains('packages/x'), contains('first')));
      expect(events[1], 'run first');
      expect(
          events[2],
          allOf(
              startsWith('log '), contains('packages/x'), contains('second')));
      expect(events[3], 'run second');
    });

    test('stops at the first failure and returns its code', () async {
      final ran = <String>[];
      final logged = <String>[];
      final code = await runChecks(
        steps: <CheckStep>[
          step('alpha'),
          step('bravo'),
          step('charlie'),
          step('delta'),
        ],
        runner: (s) async {
          ran.add(s.title);
          return s.title == 'bravo' ? 3 : 0;
        },
        log: logged.add,
      );
      expect(code, 3);
      expect(ran, <String>['alpha', 'bravo']);
      expect(logged.any((m) => m.contains('bravo')), isTrue);
      expect(logged.any((m) => m.contains('charlie')), isFalse,
          reason: 'no header for a step that never ran');
      expect(logged.any((m) => m.contains('delta')), isFalse);
    });

    for (final failure in <int>[1, 2, 64, 70, 127, 255, -1]) {
      test('propagates exit code $failure', () async {
        final code = await runChecks(
          steps: <CheckStep>[step('a'), step('b')],
          runner: (s) async => s.title == 'a' ? failure : 0,
        );
        expect(code, failure);
      });
    }

    test('the first step failing runs nothing else', () async {
      var calls = 0;
      final code = await runChecks(
        steps: <CheckStep>[step('a'), step('b')],
        runner: (s) async {
          calls++;
          return 9;
        },
      );
      expect(code, 9);
      expect(calls, 1);
    });

    test('the last step failing is still reported', () async {
      final code = await runChecks(
        steps: <CheckStep>[step('a'), step('b')],
        runner: (s) async => s.title == 'b' ? 4 : 0,
      );
      expect(code, 4);
    });

    test('no steps: 0, nothing run, nothing logged', () async {
      final logged = <String>[];
      final code = await runChecks(
        steps: const <CheckStep>[],
        runner: (s) async => fail('no step to run'),
        log: logged.add,
      );
      expect(code, 0);
      expect(logged, isEmpty);
    });

    test('the log is optional', () async {
      expect(
        await runChecks(steps: <CheckStep>[step('a')], runner: (s) async => 0),
        0,
      );
    });

    test('steps run one at a time', () async {
      var running = 0;
      var most = 0;
      await runChecks(
        steps: <CheckStep>[step('a'), step('b'), step('c')],
        runner: (s) async {
          running++;
          most = running > most ? running : most;
          await Future<void>.delayed(const Duration(milliseconds: 5));
          running--;
          return 0;
        },
      );
      expect(most, 1);
    });

    test('the runner gets the step itself', () async {
      final given = <CheckStep>[];
      final steps = <CheckStep>[step('a'), step('b')];
      await runChecks(
        steps: steps,
        runner: (s) async {
          given.add(s);
          return 0;
        },
      );
      expect(given[0], same(steps[0]));
      expect(given[1], same(steps[1]));
    });

    test('a planned run of the whole repo fails at the embed check', () async {
      final ran = <String>[];
      final code = await runChecks(
        steps: plan(),
        runner: (s) async {
          ran.add('${s.package}: ${s.title}');
          return s.title == 'embedded shell template is up to date' ? 1 : 0;
        },
      );
      expect(code, 1);
      expect(ran.last,
          'packages/perch_cli: embedded shell template is up to date');
      expect(
          ran,
          hasLength(
            of(plan(), protocol).length + 2,
          ));
    });
  });

  group('Kotlin unit tests (kotlinTests)', () {
    List<CheckStep> kotlin({bool windows = false, bool on = true}) =>
        planChecks(
          root: '/repo',
          sdk: sdk,
          checkFormat: true,
          isFlutterPackage: repo,
          hasTests: allTests,
          kotlinTests: on,
          windows: windows,
        );

    test('off by default: the plan is unchanged', () {
      final plain = plan();
      for (final steps in <List<CheckStep>>[
        kotlin(on: false),
        kotlin(on: false, windows: true),
      ]) {
        expect(titles(steps), titles(plain));
        expect(steps.map((s) => s.arguments).toList(),
            plain.map((s) => s.arguments).toList());
      }
      expect(titles(plain).where((t) => t.toLowerCase().contains('kotlin')),
          isEmpty);
      expect(
          plain.where((s) => s.arguments.contains('assembleDebug')), isEmpty);
    });

    test('two steps are added, after the shell\'s own, and only there', () {
      final withKotlin = kotlin();
      final plain = plan();
      expect(withKotlin.length, plain.length + 2);
      expect(titles(of(withKotlin, protocol)), titles(of(plain, protocol)));
      expect(titles(of(withKotlin, cli)), titles(of(plain, cli)));
      final shellSteps = of(withKotlin, shell);
      expect(titles(shellSteps).take(titles(of(plain, shell)).length).toList(),
          titles(of(plain, shell)));
      expect(withKotlin.last.package, shell);
      expect(shellSteps.length, of(plain, shell).length + 2);
    });

    test('flutter build apk --debug --config-only, then the Gradle test', () {
      final steps = of(kotlin(), shell);
      final build = steps[steps.length - 2];
      final gradle = steps.last;
      expect(build.executable, sdk.flutter);
      expect(build.arguments,
          <String>['build', 'apk', '--debug', '--config-only']);
      expect(build.workingDirectory, '/repo/$shell');
      expect(gradle.arguments, <String>[':app:testDebugUnitTest']);
      expect(gradle.workingDirectory, '/repo/$shell/android');
      expect(gradle.executable, endsWith('gradlew'));
    });

    test('the wrapper is gradlew.bat on Windows', () {
      final gradle = of(kotlin(windows: true), shell).last;
      expect(gradle.executable, endsWith('gradlew.bat'));
      expect(gradle.arguments, <String>[':app:testDebugUnitTest']);
      expect(gradle.workingDirectory, '/repo/$shell/android');
      final build = of(kotlin(windows: true), shell).reversed.elementAt(1);
      expect(build.executable, sdk.flutter);
    });

    test('windows alone changes nothing without kotlinTests', () {
      expect(
        titles(kotlin(on: false, windows: true)),
        titles(plan()),
      );
    });

    test('a trailing separator on root is still dropped', () {
      final steps = planChecks(
        root: '/repo/',
        sdk: sdk,
        checkFormat: false,
        isFlutterPackage: repo,
        hasTests: allTests,
        kotlinTests: true,
      );
      expect(steps.last.workingDirectory, '/repo/$shell/android');
    });

    test('no shell in the map: nothing is added', () {
      final steps = planChecks(
        root: '/repo',
        sdk: sdk,
        checkFormat: true,
        isFlutterPackage: const <String, bool>{protocol: false, cli: false},
        hasTests: allTests,
        kotlinTests: true,
      );
      expect(titles(steps).where((t) => t.toLowerCase().contains('kotlin')),
          isEmpty);
      expect(steps.length,
          plan(packages: const {protocol: false, cli: false}).length);
    });

    test('runChecks stops at a failing Gradle step and runs nothing after',
        () async {
      final ran = <String>[];
      final code = await runChecks(
        steps: kotlin(),
        runner: (s) async {
          ran.add(s.title);
          return s.arguments.contains(':app:testDebugUnitTest') ? 3 : 0;
        },
      );
      expect(code, 3);
      expect(ran.last, kotlin().last.title);
    });
  });
}
