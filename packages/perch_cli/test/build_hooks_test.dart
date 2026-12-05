import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'doctor_test.dart' show Report, doctor, perchCommand;
import 'support/shell_rig.dart'
    show
        TestSdk,
        makeSdkRoot,
        noDirectories,
        sdk3106,
        sdk3293,
        sdk3441,
        sdk3500;
import 'support/wifi_rig.dart';

/// Build hooks (a dependency with `hook/build.dart`: jni, patrol, ...) and
/// Flutter 3.38 to 3.49 (flutter/flutter#187980): `flutter run` on a Linux
/// custom device fails in `dart_build`, which expects
/// `build/flutter_assets/linux/<arch>/<mode>/CMakeCache.txt`. Fixed in 3.50.0
/// (PR #188384). Perch cannot fix it; it warns.
///
/// `lib/src/build_hooks.dart` (exported by `perch_cli.dart`):
/// - `bool flutterBreaksBuildHooks(String flutterVersion)`: the version is at
///   least 3.38.0 and below 3.50.0 (semver order: `3.38.0-0.0.pre` is below
///   3.38.0, `3.49.0-0.1.pre` and `3.38.1+hotfix.2` are inside, `3.50.0-1.0.pre`
///   is below 3.50.0 and so inside); text that is no version is false;
/// - `List<String> packagesWithBuildHooks({required String packageConfigJson,
///   required String projectDir, required bool Function(String path)
///   fileExists})`: the names, sorted and without repeats, of the packages of a
///   `.dart_tool/package_config.json` whose root has `hook/build.dart` (`<root
///   path>/hook/build.dart`, asked through [fileExists]; a relative `rootUri`
///   is relative to `<projectDir>/.dart_tool/`, a `file:` one is absolute; the
///   project's own package counts); a `hook/link.dart` alone does not; text
///   that is not a package config gives an empty list, never an exception;
/// - `String buildHooksSummary(List<String> packages)`: `<a>, <b> need Flutter
///   3.50 or newer with Perch (flutter/flutter#187980)`;
/// - `const String buildHooksHint`: tells to upgrade Flutter (`Upgrade Flutter
///   to 3.50.0 or newer ...`).
///
/// `perch doctor` (only when the project's Flutter satisfies
/// `flutterBreaksBuildHooks` AND `packagesWithBuildHooks` is not empty, the
/// package config read through the `readFile` seam, the hook files through
/// `fileExists`, the version the one the Flutter SDK check reports) adds, after
/// the seven checks, `WARN  Build hooks: <summary>` with `      Fix: <hint>`; it
/// never fails the doctor. `perch setup` (and `setup --wifi`) writes
/// `Note: Build hooks: <summary>` to stderr after registering the device (exit
/// code unchanged), found through the Flutter SDK of `FLUTTER_ROOT`/`flutter`
/// and the project in `projectDir`; `setup --print` prints nothing extra.
/// Installing (`android install`, `wifi install`) is never blocked.
String pkgConfig(Map<String, String> roots) => jsonEncode(<String, Object?>{
      'configVersion': 2,
      'packages': <Object?>[
        for (final e in roots.entries)
          <String, Object?>{
            'name': e.key,
            'rootUri': e.value,
            'packageUri': 'lib/',
            'languageVersion': '3.0',
          },
      ],
    });

void main() {
  group('flutterBreaksBuildHooks', () {
    test('3.38.0 up to 3.49.x', () {
      for (final v in <String>[
        '3.38.0',
        '3.38.1',
        '3.38.1+hotfix.2',
        '3.41.5',
        '3.44.1',
        '3.49.0',
        '3.49.9',
        '3.49.0-0.1.pre',
        '3.50.0-1.0.pre',
        '3.38.0+1',
      ]) {
        expect(flutterBreaksBuildHooks(v), isTrue, reason: v);
      }
    });

    test('older and newer', () {
      for (final v in <String>[
        '3.10.6',
        '3.29.3',
        '3.37.9',
        '3.37.0',
        '3.38.0-0.0.pre',
        '3.38.0-9.9.pre',
        '3.50.0',
        '3.50.1',
        '3.51.0',
        '4.0.0',
        '2.10.5',
        '10.0.0',
      ]) {
        expect(flutterBreaksBuildHooks(v), isFalse, reason: v);
      }
    });

    test('what is no version', () {
      for (final v in <String>['', 'x', '3', '3.44', 'master', 'v3.44.1']) {
        expect(flutterBreaksBuildHooks(v), isFalse, reason: '"$v"');
      }
    });
  });

  group('packagesWithBuildHooks', () {
    const project = '/work/app';

    List<String> found(String json, Set<String> files) =>
        packagesWithBuildHooks(
          packageConfigJson: json,
          projectDir: project,
          fileExists: files.contains,
        );

    test('a package whose root has hook/build.dart', () {
      expect(
        found(
          pkgConfig(<String, String>{
            'jni': 'file:///home/dev/.pub-cache/hosted/pub.dev/jni-1.0.1',
            'http': 'file:///home/dev/.pub-cache/hosted/pub.dev/http-1.0.0',
          }),
          <String>{
            '/home/dev/.pub-cache/hosted/pub.dev/jni-1.0.1/hook/build.dart'
          },
        ),
        <String>['jni'],
      );
    });

    test('a relative root is relative to .dart_tool', () {
      expect(
        found(
          pkgConfig(<String, String>{
            'local': '../packages/local',
            'other': '../../other'
          }),
          <String>{
            '/work/app/packages/local/hook/build.dart',
            '/work/other/hook/build.dart'
          },
        ),
        <String>['local', 'other'],
      );
    });

    test('a root with a trailing slash, or without', () {
      expect(
        found(
          pkgConfig(<String, String>{
            'a': 'file:///pkgs/a/',
            'b': 'file:///pkgs/b',
          }),
          <String>{'/pkgs/a/hook/build.dart', '/pkgs/b/hook/build.dart'},
        ),
        <String>['a', 'b'],
      );
    });

    test('the names are sorted and not repeated', () {
      expect(
        found(
          pkgConfig(<String, String>{
            'zeta': 'file:///p/zeta',
            'alpha': 'file:///p/alpha',
            'patrol': 'file:///p/patrol',
          }),
          <String>{
            '/p/zeta/hook/build.dart',
            '/p/alpha/hook/build.dart',
            '/p/patrol/hook/build.dart',
          },
        ),
        <String>['alpha', 'patrol', 'zeta'],
      );
      final twice = jsonEncode(<String, Object?>{
        'packages': <Object?>[
          <String, Object?>{'name': 'jni', 'rootUri': 'file:///p/jni'},
          <String, Object?>{'name': 'jni', 'rootUri': 'file:///p/jni'},
        ],
      });
      expect(found(twice, <String>{'/p/jni/hook/build.dart'}), <String>['jni']);
    });

    test('hook/link.dart alone is not a build hook', () {
      expect(
        found(
          pkgConfig(<String, String>{'linker': 'file:///p/linker'}),
          <String>{'/p/linker/hook/link.dart'},
        ),
        isEmpty,
      );
    });

    test("the project's own package counts", () {
      expect(
        found(
          pkgConfig(<String, String>{'my_app': '../'}),
          <String>{'/work/app/hook/build.dart'},
        ),
        <String>['my_app'],
      );
    });

    test('no package has one', () {
      expect(
        found(
          pkgConfig(<String, String>{
            'http': 'file:///p/http',
            'path': 'file:///p/path'
          }),
          <String>{},
        ),
        isEmpty,
      );
    });

    test('text that is not a package config is an empty list', () {
      for (final text in <String>[
        '',
        'not json',
        '[]',
        '{}',
        '{"packages": 5}',
        '{"packages": [1, "x", {}]}',
        '{"packages": [{"name": 3, "rootUri": "file:///p"}]}',
        '{"packages": [{"name": "a"}]}',
        '{"packages": [{"name": "a", "rootUri": 7}]}',
      ]) {
        expect(found(text, <String>{'/p/hook/build.dart'}), isEmpty,
            reason: text);
      }
    });

    test('a bad entry does not hide the good ones', () {
      final json = jsonEncode(<String, Object?>{
        'packages': <Object?>[
          'junk',
          <String, Object?>{'name': 'jni', 'rootUri': 'file:///p/jni'},
          <String, Object?>{'name': 9},
        ],
      });
      expect(found(json, <String>{'/p/jni/hook/build.dart'}), <String>['jni']);
    });

    test('a Windows drive root keeps its drive: no leading slash', () {
      const root =
          'C:/Users/x/AppData/Local/Pub/Cache/hosted/pub.dev/jni-1.0.1';
      expect(
        found(
          pkgConfig(<String, String>{'jni': 'file:///$root'}),
          <String>{'$root/hook/build.dart'},
        ),
        <String>['jni'],
      );
      expect(
        found(
          pkgConfig(<String, String>{'jni': 'file:///$root'}),
          <String>{'/$root/hook/build.dart'},
        ),
        isEmpty,
        reason: 'not /C:/...',
      );
    });

    test('a lower-case drive letter too, with or without a trailing slash', () {
      expect(
        found(
          pkgConfig(<String, String>{
            'a': 'file:///c:/pkgs/a',
            'b': 'file:///c:/pkgs/b/',
          }),
          <String>{'c:/pkgs/a/hook/build.dart', 'c:/pkgs/b/hook/build.dart'},
        ),
        <String>['a', 'b'],
      );
    });

    test('a percent-encoded drive path is decoded', () {
      expect(
        found(
          pkgConfig(<String, String>{'a': 'file:///D:/My%20Pkgs/a'}),
          <String>{'D:/My Pkgs/a/hook/build.dart'},
        ),
        <String>['a'],
      );
    });

    test('a root with an authority (file://server/share/pkg) is skipped', () {
      late List<String> result;
      expect(
        () => result = found(
          pkgConfig(<String, String>{
            'unc': 'file://server/share/pkg',
            'good': 'file:///p/good',
          }),
          <String>{'/p/good/hook/build.dart', '/share/pkg/hook/build.dart'},
        ),
        returnsNormally,
      );
      expect(result, <String>['good']);
    });

    test('a percent-encoded root is decoded', () {
      expect(
        found(
          pkgConfig(<String, String>{'a': 'file:///my%20pkgs/a'}),
          <String>{'/my pkgs/a/hook/build.dart'},
        ),
        <String>['a'],
      );
    });
  });

  group('the texts', () {
    test('the summary', () {
      expect(
        buildHooksSummary(<String>['jni', 'patrol']),
        'jni, patrol need Flutter 3.50 or newer with Perch (flutter/flutter#187980)',
      );
      expect(
        buildHooksSummary(<String>['jni']),
        'jni need Flutter 3.50 or newer with Perch (flutter/flutter#187980)',
      );
    });

    test('the hint says to upgrade Flutter', () {
      expect(buildHooksHint, contains('Upgrade Flutter'));
      expect(buildHooksHint, contains('3.50'));
    });
  });

  group('perch doctor', () {
    const jni = 'jni';
    final hooked = <String, String>{
      '.dart_tool/package_config.json': pkgConfig(
          <String, String>{jni: '../packages/jni', 'http': '../packages/http'}),
      'packages/jni/hook/build.dart': 'void main() {}\n',
      'packages/http/lib/http.dart': '',
    };

    String? line(Report report) => report.line('Build hooks');

    test('warns on 3.44.1 with a package that has build hooks', () async {
      final report = await doctor(sdk: sdk3441, projectFiles: hooked);
      final hooksLine = line(report);
      expect(hooksLine, isNotNull, reason: report.out);
      expect(hooksLine!.substring(0, 4), 'WARN');
      expect(hooksLine,
          contains('Build hooks: ${buildHooksSummary(<String>[jni])}'));
      expect(report.hint('Build hooks'), buildHooksHint);
    });

    test('it comes after the seven checks', () async {
      final report = await doctor(sdk: sdk3441, projectFiles: hooked);
      final lines = report.lines;
      final android = lines.indexWhere((l) => l.contains('Android SDK: '));
      final hooks = lines.indexWhere((l) => l.contains('Build hooks: '));
      expect(android, greaterThan(-1));
      expect(hooks, greaterThan(android));
    });

    test('it never changes the exit code', () async {
      final with_ = await doctor(sdk: sdk3441, projectFiles: hooked);
      final without = await doctor(sdk: sdk3441);
      expect(with_.code, without.code);
    });

    test('every package with hooks is named', () async {
      final report = await doctor(
        sdk: sdk3441,
        projectFiles: <String, String>{
          '.dart_tool/package_config.json': pkgConfig(<String, String>{
            'patrol': '../packages/patrol',
            'jni': '../packages/jni',
          }),
          'packages/patrol/hook/build.dart': '',
          'packages/jni/hook/build.dart': '',
        },
      );
      expect(
          line(report), contains(buildHooksSummary(<String>['jni', 'patrol'])));
    });

    test('a package outside the project, found through fileExists', () async {
      final report = await doctor(
        sdk: sdk3441,
        projectFiles: <String, String>{
          '.dart_tool/package_config.json': pkgConfig(<String, String>{
            'jni': 'file:///home/dev/.pub-cache/hosted/pub.dev/jni-1.0.1',
          }),
        },
        existing: <String>{
          '/android/sdk',
          perchCommand,
          '/home/dev/.pub-cache/hosted/pub.dev/jni-1.0.1/hook/build.dart',
        },
      );
      expect(line(report), isNotNull, reason: report.out);
    });

    test('3.38.0 .. 3.49 are inside, by the version the SDK check reports',
        () async {
      final report = await doctor(
        sdk: sdk3441,
        projectFiles: hooked,
        handler: (executable, args) {
          if ('$executable ${args.join(' ')}' ==
              'flutter --version --machine') {
            return ProcessResult(
                0, 0, '{"frameworkVersion":"3.38.0","channel":"stable"}', '');
          }
          return null;
        },
      );
      expect(line(report), isNotNull, reason: report.out);
    });

    for (final sdk in <TestSdk>[sdk3500, sdk3293, sdk3106]) {
      test('no warning on Flutter ${sdk.version}', () async {
        final report = await doctor(sdk: sdk, projectFiles: hooked);
        expect(line(report), isNull, reason: report.out);
        expect(report.out, isNot(contains('Build hooks')));
      });
    }

    test('no warning when no package has hooks', () async {
      final report = await doctor(
        sdk: sdk3441,
        projectFiles: <String, String>{
          '.dart_tool/package_config.json':
              pkgConfig(<String, String>{'http': '../packages/http'}),
          'packages/http/lib/http.dart': '',
          'packages/http/hook/link.dart': '',
        },
      );
      expect(line(report), isNull);
    });

    test('no warning without a package config, or with a broken one', () async {
      expect(line(await doctor(sdk: sdk3441)), isNull);
      expect(
        line(await doctor(
          sdk: sdk3441,
          projectFiles: <String, String>{
            '.dart_tool/package_config.json': 'not json'
          },
        )),
        isNull,
      );
    });

    test('the seven checks are the same with the warning', () async {
      final report = await doctor(sdk: sdk3441, projectFiles: hooked);
      expect(report.statuses.length, 8);
      final plain = await doctor(sdk: sdk3441);
      expect(plain.statuses.length, 7);
    });
  });

  group('perch setup', () {
    late Directory tmp;
    late String sdkRoot;
    late String project;

    void write(String path, String text) => File('$project/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('perch_hooks_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      project = '${tmp.path}/app';
      Directory(project).createSync();
    });

    void hooked() {
      write('.dart_tool/package_config.json',
          pkgConfig(<String, String>{'jni': '../packages/jni'}));
      write('packages/jni/hook/build.dart', '');
    }

    Future<(int, String, String)> setup(
      TestSdk sdk, {
      List<String> args = const <String>[],
      bool withRoot = true,
    }) async {
      sdkRoot = makeSdkRoot(tmp, sdk);
      final out = StringBuffer();
      final err = StringBuffer();
      final code = await run(
        <String>['setup', ...args],
        runner: (e, a) async {
          if (a.length > 1 && a[0] == 'custom-devices' && a[1] == 'delete') {
            return ProcessResult(
                0, 1, '', 'Couldn\'t find device with id "x" in config');
          }
          return ProcessResult(0, 0, '', '');
        },
        out: out,
        err: err,
        operatingSystem: 'macos',
        listDir: noDirectories,
        environment: <String, String>{
          'HOME': '${tmp.path}/home',
          if (withRoot) 'FLUTTER_ROOT': sdkRoot,
        },
        projectDir: project,
        resolvedExecutable: '/usr/lib/dart/bin/dart',
      );
      return (code, out.toString(), err.toString());
    }

    test('prints the note on 3.44.1, and still registers the device', () async {
      hooked();
      final (code, out, err) = await setup(sdk3441);
      expect(code, 0, reason: err);
      expect(err,
          contains('Note: Build hooks: ${buildHooksSummary(<String>['jni'])}'));
      expect(out, contains('Added the "perch" custom device'));
    });

    test('setup --wifi prints it too', () async {
      hooked();
      final (code, out, err) = await setup(sdk3441, args: <String>['--wifi']);
      expect(code, 0, reason: err);
      expect(
          err, contains('Build hooks: ${buildHooksSummary(<String>['jni'])}'));
      expect(out, contains('perch-wifi'));
    });

    test('it is one line, nothing more', () async {
      hooked();
      final (_, _, err) = await setup(sdk3441);
      expect(
        err.split('\n').where((l) => l.trim().isNotEmpty).length,
        1,
        reason: err,
      );
    });

    test('--print prints the JSON only', () async {
      hooked();
      final (code, out, err) = await setup(sdk3441, args: <String>['--print']);
      expect(code, 0);
      expect(jsonDecode(out), isA<Map<String, Object?>>());
      expect(err, isEmpty);
    });

    for (final sdk in <TestSdk>[sdk3500, sdk3293, sdk3106]) {
      test('no note on Flutter ${sdk.version}', () async {
        hooked();
        final (code, out, err) = await setup(sdk);
        expect(code, 0, reason: err);
        expect(err, isEmpty);
        expect(out, isNot(contains('Build hooks')));
      });
    }

    test('no note when no package has hooks', () async {
      write('.dart_tool/package_config.json',
          pkgConfig(<String, String>{'http': '../packages/http'}));
      write('packages/http/lib/http.dart', '');
      final (code, _, err) = await setup(sdk3441);
      expect(code, 0);
      expect(err, isEmpty);
    });

    test('no note without a package config', () async {
      final (code, _, err) = await setup(sdk3441);
      expect(code, 0);
      expect(err, isEmpty);
    });

    test('no Flutter SDK found: no note and no failure', () async {
      hooked();
      final (code, out, err) = await setup(sdk3441, withRoot: false);
      expect(err, isNot(contains('Build hooks')));
      expect(out, isNot(contains('Build hooks')));
      expect(code, anyOf(0, 1));
    });
  });

  group('installing is never blocked', () {
    test('wifi install on 3.44.1 with a build-hook package still publishes',
        () async {
      final rig = await WifiRig.start(sdk: sdk3441);
      final token = await rig.pair();
      File('${rig.projectDir}/.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync(
            pkgConfig(<String, String>{'jni': '../packages/jni'}));
      File('${rig.projectDir}/packages/jni/hook/build.dart')
        ..createSync(recursive: true)
        ..writeAsStringSync('');
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
      expect(rig.serve.server.rev, 1);
      expect((await rig.serve.manifest(token)).engineRev, sdk3441.rev12);
    });

    test('and without hooks, as before', () async {
      final rig = await WifiRig.start(sdk: sdk3441);
      await rig.pair();
      expect(await rig.go(<String>['wifi', 'install', rig.bundle]), 0,
          reason: rig.errText);
    });
  });
}
