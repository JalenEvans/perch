import 'dart:io';

import 'package:test/test.dart';

import 'support/shell_rig.dart';

const String javaHome = '/opt/jdk 17/home';

Matcher get lockedEnv => isA<Map<String, String>>().having(
      (e) => e['FLUTTER_ALREADY_LOCKED'],
      'FLUTTER_ALREADY_LOCKED',
      'true',
    );

void main() {
  for (final sdk in <TestSdk>[sdk3106, sdk3500]) {
    group('E11 shell build with Flutter ${sdk.version}', () {
      test('creates, overlays, patches, then builds the debug apk', () async {
        final rig = await ShellRig.create(sdk: sdk);
        final code = await rig.go(<String>['shell', 'build']);

        expect(code, 0);
        expect(rig.err.toString(), isEmpty);

        // flutter create ... then flutter build apk ..., in that order.
        expect(rig.builds, hasLength(2));
        final create = rig.builds[0];
        final build = rig.builds[1];
        expect(create.executable, '${rig.sdkRoot}/bin/flutter');
        expect(create.arguments, <String>[
          'create',
          '--platforms=android',
          '--org',
          'dev.perch',
          '--project-name',
          'perch_shell',
          rig.buildDir,
        ]);
        expect(create.environment, lockedEnv);
        expect(build.executable, '${rig.sdkRoot}/bin/flutter');
        expect(build.arguments, <String>[
          'build',
          'apk',
          '--debug',
          '--build-name=${sdk.buildName}',
        ]);
        expect(build.workingDirectory, rig.buildDir);
        expect(build.environment, lockedEnv);
      });

      test('uses the cache dir keyed by the 12-char engine revision', () async {
        final rig = await ShellRig.create(sdk: sdk);
        await rig.go(<String>['shell', 'build']);
        expect(
          rig.buildDir,
          '${rig.cacheRoot}/${sdk.rev12}/perch_shell',
        );
        expect(Directory(rig.buildDir).existsSync(), isTrue);
        expect(rig.builds.first.arguments.last, rig.buildDir);
      });

      test('overlays the shell template files before building', () async {
        final rig = await ShellRig.create(sdk: sdk);
        await rig.go(<String>['shell', 'build']);

        shellTemplate.forEach((path, content) {
          expect(rig.atBuild[path], content, reason: path);
          expect(rig.read(path), content, reason: path);
        });
      });

      test('deletes the generated MainActivity before building', () async {
        final rig = await ShellRig.create(sdk: sdk);
        await rig.go(<String>['shell', 'build']);
        expect(rig.atBuild[generatedMainActivity], isNull);
        expect(rig.read(generatedMainActivity), isNull);
      });

      test('patches the gradle file (${sdk.gradleName}) before building',
          () async {
        final rig = await ShellRig.create(sdk: sdk);
        await rig.go(<String>['shell', 'build']);

        final gradle = rig.atBuild[rig.gradlePath]!;
        final eq = sdk.kts ? ' = ' : ' ';
        expect(gradle, contains('applicationId$eq"dev.perch.shell"'));
        expect(gradle, contains('namespace$eq"dev.perch.shell"'));
        expect(
          gradle,
          sdk.kts ? contains('minSdk = 30') : contains('minSdkVersion 30'),
        );
        expect(gradle, isNot(contains('dev.perch.perch_shell')));
        expect(gradle, isNot(contains('flutter.minSdkVersion')));
      });

      test('patches the manifest label to Perch', () async {
        final rig = await ShellRig.create(sdk: sdk);
        await rig.go(<String>['shell', 'build']);
        final manifest = rig.atBuild[rig.manifestPath]!;
        expect(manifest, contains('android:label="Perch"'));
        expect(manifest, isNot(contains('perch_shell')));
      });

      test('leaves gradle.properties alone without --java-home', () async {
        final rig = await ShellRig.create(sdk: sdk);
        await rig.go(<String>['shell', 'build']);
        expect(rig.atBuild[rig.propertiesPath], generatedProperties);
      });

      test('--java-home sets exactly one org.gradle.java.home line', () async {
        final rig = await ShellRig.create(sdk: sdk);
        final code = await rig.go(
          <String>['shell', 'build', '--java-home', javaHome],
        );
        expect(code, 0);

        final props = rig.atBuild[rig.propertiesPath]!;
        final lines = props.split('\n');
        expect(
          lines.where((l) => l.startsWith('org.gradle.java.home=')),
          <String>['org.gradle.java.home=$javaHome'],
        );
        for (final line in generatedProperties.trimRight().split('\n')) {
          expect(lines, contains(line));
        }
      });

      test('prints the apk path and exits 0', () async {
        final rig = await ShellRig.create(sdk: sdk);
        expect(await rig.go(<String>['shell', 'build']), 0);
        expect(rig.outLines, contains(rig.apkPath));
        expect(File(rig.apkPath).existsSync(), isTrue);
        expect(
          rig.apkPath,
          endsWith('build/app/outputs/flutter-apk/app-debug.apk'),
        );
      });
    });
  }

  group('E11 shell build cache and cleanup', () {
    test('an existing apk is a cache hit: path printed, nothing run', () async {
      final rig = await ShellRig.create();
      rig.putApk();

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.outLines, contains(rig.apkPath));
      expect(rig.builds, isEmpty);
      expect(rig.calls, isEmpty);
    });

    test('--java-home does not defeat the cache', () async {
      final rig = await ShellRig.create();
      rig.putApk();
      expect(
        await rig.go(<String>['shell', 'build', '--java-home', javaHome]),
        0,
      );
      expect(rig.builds, isEmpty);
    });

    test('the default cache root is <HOME>/.perch/shells', () async {
      final rig = await ShellRig.create();
      final apk = '${rig.home}/.perch/shells/${rig.sdk.rev12}/perch_shell/'
          'build/app/outputs/flutter-apk/app-debug.apk';
      File(apk)
        ..createSync(recursive: true)
        ..writeAsStringSync('apk');

      final code =
          await rig.go(<String>['shell', 'build'], useCacheRoot: false);
      expect(code, 0);
      expect(rig.outLines, contains(apk));
      expect(rig.builds, isEmpty);
    });

    test('a partial build dir (no apk) is deleted before create', () async {
      final rig = await ShellRig.create();
      File('${rig.buildDir}/stale.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('left over');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.staleExistedAtCreate, isFalse);
      expect(File('${rig.buildDir}/stale.txt').existsSync(), isFalse);
    });
  });

  group('E12 shell build failures', () {
    test('flutter create exits non-zero: exit 1, no build, no path', () async {
      final rig = await ShellRig.create();
      rig.createExit = 2;

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.builds, hasLength(1));
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
    });

    test('flutter create throws ProcessException: exit 1, no throw', () async {
      final rig = await ShellRig.create();
      rig.createThrows = true;

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
    });

    test('flutter build exits non-zero: exit 1, path not printed', () async {
      final rig = await ShellRig.create();
      rig.buildExit = 1;

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.builds, hasLength(2));
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
    });

    test('build exits 0 but writes no apk: exit 1, path not printed', () async {
      final rig = await ShellRig.create();
      rig.writeApk = false;

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
    });

    test('a failing patch exits 1, names the patch, and does not build',
        () async {
      final rig = await ShellRig.create();
      rig.gradleOverride = 'android {\n  compileSdk 34\n}\n';

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.err.toString(), contains('applicationId'));
      expect(rig.builds, hasLength(1), reason: 'only flutter create ran');
      expect(rig.out.toString(), isNot(contains(rig.apkPath)));
    });

    test('no android gradle file at all: exit 1, no build', () async {
      final rig = await ShellRig.create();
      rig.omitGradle = true;

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.err.toString(), isNotEmpty);
      expect(rig.builds, hasLength(1));
    });
  });

  group('E12 flutter root resolution', () {
    test('--flutter-root wins over FLUTTER_ROOT', () async {
      final rig = await ShellRig.create();
      final code = await rig.go(
        <String>['shell', 'build', '--flutter-root', rig.sdkRoot],
        env: <String, String>{
          'HOME': rig.home,
          'FLUTTER_ROOT': '/nonexistent/flutter',
        },
      );
      expect(code, 0);
      expect(rig.builds.first.executable, '${rig.sdkRoot}/bin/flutter');
    });

    test('FLUTTER_ROOT is used without the flag', () async {
      final rig = await ShellRig.create();
      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.builds.first.executable, '${rig.sdkRoot}/bin/flutter');
      expect(rig.calls, isEmpty, reason: 'no which needed');
    });

    test('falls back to `which flutter`', () async {
      late ShellRig rig;
      rig = await ShellRig.create(
        handler: (call) => call.executable == 'which'
            ? ok('${rig.sdkRoot}/bin/flutter\n')
            : null,
      );
      final code = await rig.go(
        <String>['shell', 'build'],
        env: rig.environment(withRoot: false),
      );
      expect(code, 0);
      expect(rig.calls.single.executable, 'which');
      expect(rig.calls.single.arguments, <String>['flutter']);
      expect(rig.builds.first.executable, '${rig.sdkRoot}/bin/flutter');
    });

    test('no flutter anywhere: exit 1, nothing built', () async {
      final rig = await ShellRig.create(
        handler: (call) => call.executable == 'which' ? failed() : null,
      );
      final code = await rig.go(
        <String>['shell', 'build'],
        env: rig.environment(withRoot: false),
      );
      expect(code, 1);
      expect(rig.err.toString().toLowerCase(), contains('flutter'));
      expect(rig.builds, isEmpty);
    });

    test('a root without version files: exit 1 naming the root', () async {
      final rig = await ShellRig.create();
      final empty = Directory('${rig.tmp.path}/empty_sdk')..createSync();
      final code = await rig.go(
        <String>['shell', 'build', '--flutter-root', empty.path],
      );
      expect(code, 1);
      expect(rig.err.toString(), contains(empty.path));
      expect(rig.builds, isEmpty);
    });
  });

  group('E12 shell usage errors', () {
    final cases = <List<String>>[
      <String>['shell'],
      <String>['shell', 'bogus'],
      <String>['shell', 'build', 'extra'],
      <String>['shell', 'build', '--bogus'],
      <String>['shell', 'build', '--flutter-root'],
      <String>['shell', 'build', '--java-home'],
    ];
    for (final args in cases) {
      test('$args exits 64 and touches nothing', () async {
        final rig = await ShellRig.create();
        expect(await rig.go(args), 64);
        expect(rig.calls, isEmpty);
        expect(rig.builds, isEmpty);
        expect(rig.err.toString(), isNotEmpty);
        expect(Directory(rig.cacheRoot).existsSync(), isFalse);
      });
    }
  });
}
