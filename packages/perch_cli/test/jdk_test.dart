import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/platform.dart';
import 'support/shell_rig.dart';

String gradleUtils(String version) => fixture('gradle_utils/$version.dart');

const String javaHomeCall = '/usr/libexec/java_home';

/// `findJdk17` that cannot see the machine it runs on: no directories to
/// scan and no files (so no `/usr/lib/jvm`, Program Files or Android Studio
/// JDK can leak in), unless a test says otherwise.
Future<String?> hermeticFindJdk17({
  required Map<String, String> env,
  required ProcessRunner runner,
  required String operatingSystem,
  FileReader? read,
}) =>
    findJdk17(
      env: env,
      runner: runner,
      operatingSystem: operatingSystem,
      read: read,
      listDir: noDirectories,
      fileExists: noFiles,
    );

/// A real temp-dir "JDK home" whose `release` file says JDK 17 (set up in
/// `main`), so detection results validate against the real file system.
late String jdk17;

/// A `release` reader that calls every home a JDK 17.
String? validRelease(String path) =>
    path.endsWith('/release') ? 'JAVA_VERSION="17.0.1"\n' : null;

/// Creates a fake JDK home whose release file holds [releaseContent]
/// (no file at all when null).
Directory fakeJdkHome(String? releaseContent) {
  final dir = Directory.systemTemp.createTempSync('perch_fake_jdk_');
  addTearDown(() => dir.deleteSync(recursive: true));
  if (releaseContent != null) {
    File('${dir.path}/release').writeAsStringSync(releaseContent);
  }
  return dir;
}

ProcessResult? Function(Call) detectsJdk([String? path]) {
  return (call) =>
      call.executable == javaHomeCall ? ok('${path ?? jdk17}\n') : null;
}

void main() {
  setUpAll(() {
    final home = Directory.systemTemp.createTempSync('perch_jdk17_');
    File('${home.path}/release').writeAsStringSync(
      'IMPLEMENTOR="Eclipse Adoptium"\nJAVA_VERSION="17.0.9"\n',
    );
    jdk17 = home.path;
  });
  tearDownAll(() => Directory(jdk17).deleteSync(recursive: true));

  group('templateNeedsJdk17', () {
    test('real 3.10.6 line (Gradle 7.5) needs JDK 17', () {
      expect(templateNeedsJdk17(gradleUtils('3.10.6')), isTrue);
    });

    test('real 3.29.3 line (Gradle 8.10.2) does not', () {
      expect(templateNeedsJdk17(gradleUtils('3.29.3')), isFalse);
    });

    test('real 3.50.0 line (Gradle 9.5.0, no type annotation) does not', () {
      expect(templateNeedsJdk17(gradleUtils('3.50.0')), isFalse);
    });

    // gradle version -> needs JDK 17 (Gradle < 8.4)
    final table = <String, bool>{
      '6.9.4': true,
      '7.3.0': true,
      '7.5': true,
      '7.6.3': true,
      '8.0': true,
      '8.3': true,
      '8.3.0': true,
      '8.3.9': true,
      '8.4': false,
      '8.4.0': false,
      '8.5': false,
      '8.10.2': false,
      '9.0': false,
      '9.5.0': false,
      '10.1': false,
    };
    table.forEach((version, needs) {
      test('Gradle $version -> $needs', () {
        final source =
            "const String templateDefaultGradleVersion = '$version';\n";
        expect(templateNeedsJdk17(source), needs);
      });
    });

    test('works inside a realistic file', () {
      const source = '''
import 'package:meta/meta.dart';

// Minimum Gradle version.
const String templateDefaultGradleVersion = '8.3';
const String templateDefaultGradleVersionForModule = '7.3.0';

void foo() {
  print('assuming Gradle version: \$templateDefaultGradleVersion');
}
''';
      expect(templateNeedsJdk17(source), isTrue);
    });

    test('the ForModule line is not mistaken for the template version', () {
      const onlyModule =
          "const String templateDefaultGradleVersionForModule = '7.3.0';\n";
      expect(templateNeedsJdk17(onlyModule), isNull);

      const both =
          "const String templateDefaultGradleVersionForModule = '7.3.0';\n"
          "const String templateDefaultGradleVersion = '8.10.2';\n";
      expect(templateNeedsJdk17(both), isFalse);
    });

    test('null when the file is missing', () {
      expect(templateNeedsJdk17(null), isNull);
    });

    for (final source in <String>[
      '',
      '\n',
      'void main() {}\n',
      "const String templateDefaultGradleVersion = 'latest';\n",
      "const String templateDefaultGradleVersion = '';\n",
      r"print('$templateDefaultGradleVersion');",
    ]) {
      test('null when the line is not found or malformed: "$source"', () {
        expect(templateNeedsJdk17(source), isNull);
      });
    }
  });

  group('findJdk17', () {
    final calls = <Call>[];
    setUp(calls.clear);

    ProcessRunner runnerReturning(ProcessResult Function() result) {
      return (String executable, List<String> arguments) async {
        calls.add(Call(executable, arguments));
        return result();
      };
    }

    test('macos asks /usr/libexec/java_home -v 17 and trims the output',
        () async {
      final found = await hermeticFindJdk17(
        env: <String, String>{},
        runner: runnerReturning(() => ok('$jdk17\n')),
        operatingSystem: 'macos',
      );
      expect(found, jdk17);
      expect(calls, hasLength(1));
      expect(calls.single.executable, javaHomeCall);
      expect(calls.single.arguments, <String>['-F', '-v', '17']);
    });

    test('macos: a set-but-invalid JAVA_HOME_17_* gives null', () async {
      final found = await hermeticFindJdk17(
        env: <String, String>{'JAVA_HOME_17_X64': '/from/env'},
        runner: runnerReturning(() => ok('')),
        operatingSystem: 'macos',
      );
      expect(found, isNull);
    });

    for (final entry in <String, ProcessResult Function()>{
      'a non-zero exit': () => failed(1, 'no JDK'),
      'empty output': () => ok(''),
      'blank output': () => ok(' \n'),
    }.entries) {
      test('macos with ${entry.key} gives null', () async {
        final found = await hermeticFindJdk17(
          env: <String, String>{},
          runner: runnerReturning(entry.value),
          operatingSystem: 'macos',
        );
        expect(found, isNull);
      });
    }

    test('macos ProcessException gives null without throwing', () async {
      final found = await hermeticFindJdk17(
        env: <String, String>{},
        runner: (String executable, List<String> arguments) async =>
            throw ProcessException(executable, arguments, 'nope', 2),
        operatingSystem: 'macos',
      );
      expect(found, isNull);
    });

    for (final os in <String>['linux', 'windows']) {
      group(os, () {
        Future<String?> find(Map<String, String> env) => hermeticFindJdk17(
              env: env,
              read: validRelease,
              runner: runnerReturning(() => fail('runner must not be called')),
              operatingSystem: os,
            );

        test('JAVA_HOME_17_X64 first', () async {
          expect(
            await find(<String, String>{
              'JAVA_HOME_17_X64': '/x64',
              'JAVA_HOME_17_ARM64': '/arm64',
              'JAVA_HOME_17': '/plain',
            }),
            '/x64',
          );
        });

        test('then JAVA_HOME_17_ARM64', () async {
          expect(
            await find(<String, String>{
              'JAVA_HOME_17_ARM64': '/arm64',
              'JAVA_HOME_17': '/plain',
            }),
            '/arm64',
          );
        });

        test('then JAVA_HOME_17', () async {
          expect(
            await find(<String, String>{'JAVA_HOME_17': '/plain'}),
            '/plain',
          );
        });

        test('empty values are skipped', () async {
          expect(
            await find(<String, String>{
              'JAVA_HOME_17_X64': '',
              'JAVA_HOME_17_ARM64': '',
              'JAVA_HOME_17': '/plain',
            }),
            '/plain',
          );
        });

        test('none set gives null; the generic JAVA_HOME is ignored', () async {
          expect(await find(<String, String>{}), isNull);
          expect(
            await find(<String, String>{'JAVA_HOME': '/some/other/jdk'}),
            isNull,
          );
        });
      });
    }
  });

  group('findJdk17 validates the release file', () {
    // Pinned seam: `findJdk17(..., FileReader? read)`, defaulting to reading
    // the real file system. The file read is `<home>/release`.
    const home = '/some/jdk/home';
    const releasePath = '$home/release';

    Future<String?> viaMacos(FileReader read) => hermeticFindJdk17(
          env: <String, String>{},
          runner: (String executable, List<String> arguments) async =>
              ok('$home\n'),
          operatingSystem: 'macos',
          read: read,
        );

    Future<String?> viaLinux(FileReader read, {String envHome = home}) =>
        hermeticFindJdk17(
          env: <String, String>{'JAVA_HOME_17_X64': envHome},
          runner: (String executable, List<String> arguments) async =>
              fail('runner must not be called'),
          operatingSystem: 'linux',
          read: read,
        );

    FileReader releaseOf(String? content) =>
        (String path) => path == releasePath ? content : null;

    for (final version in <String>['17', '17.0.9', '17.0.1+12', '17.0.9.1']) {
      test('accepts JAVA_VERSION="$version"', () async {
        final read = releaseOf('JAVA_VERSION="$version"\n');
        expect(await viaMacos(read), home);
        expect(await viaLinux(read), home);
      });
    }

    for (final version in <String>[
      '21',
      '21.0.1',
      '26',
      '11.0.2',
      '1.8.0_292',
      '1.17',
      '170',
      '170.1',
      '17abc',
      '117',
      '',
    ]) {
      test('rejects JAVA_VERSION="$version"', () async {
        final read = releaseOf('JAVA_VERSION="$version"\n');
        expect(await viaMacos(read), isNull);
        expect(await viaLinux(read), isNull);
      });
    }

    test('reads exactly <home>/release', () async {
      final asked = <String>[];
      await viaMacos((String path) {
        asked.add(path);
        return 'JAVA_VERSION="17.0.1"\n';
      });
      expect(asked, <String>[releasePath]);
    });

    test('a missing release file gives null', () async {
      expect(await viaMacos(releaseOf(null)), isNull);
      expect(await viaLinux(releaseOf(null)), isNull);
    });

    for (final content in <String>[
      '',
      '\n',
      'IMPLEMENTOR="Eclipse Adoptium"\n',
      'garbage',
      'JAVA_VERSION=17\n',
      "JAVA_VERSION='17.0.1'\n",
      'JAVA_VERSIONS="17.0.1"\n',
      'XJAVA_VERSION="17.0.1"\n',
      '# JAVA_VERSION="17.0.1"\n',
    ]) {
      test(
          'rejects a release file without a JAVA_VERSION="17…" line: '
          '"${content.replaceAll('\n', r'\n')}"', () async {
        expect(await viaMacos(releaseOf(content)), isNull);
      });
    }

    test('finds the line among others and with CRLF endings', () async {
      final read = releaseOf(
        'IMPLEMENTOR="Eclipse Adoptium"\r\n'
        'JAVA_VERSION="17.0.9"\r\n'
        'OS_NAME="Darwin"\r\n',
      );
      expect(await viaMacos(read), home);
      expect(
        await viaMacos(
          releaseOf(
            'JAVA_RUNTIME_VERSION="21.0.1+12"\n'
            'JAVA_VERSION="21.0.1"\n',
          ),
        ),
        isNull,
      );
    });

    test('the first non-empty env value is the candidate: invalid means null',
        () async {
      String? read(String path) => path == '/x64/release'
          ? 'JAVA_VERSION="21.0.1"\n'
          : path == '/plain/release'
              ? 'JAVA_VERSION="17.0.1"\n'
              : null;
      final found = await hermeticFindJdk17(
        env: <String, String>{
          'JAVA_HOME_17_X64': '/x64',
          'JAVA_HOME_17': '/plain',
        },
        runner: (String executable, List<String> arguments) async => ok(),
        operatingSystem: 'linux',
        read: read,
      );
      expect(found, isNull);
    });

    test('a real temp-dir JDK 17 is accepted with the default reader',
        () async {
      final good = fakeJdkHome('JAVA_VERSION="17.0.9"\n');
      final found = await hermeticFindJdk17(
        env: <String, String>{'JAVA_HOME_17': good.path},
        runner: (String executable, List<String> arguments) async => ok(),
        operatingSystem: 'linux',
      );
      expect(found, good.path);
    });

    test('real temp-dir JDKs 21 and 26 are rejected, as is a missing file',
        () async {
      for (final content in <String?>[
        'JAVA_VERSION="21.0.1"\n',
        'JAVA_VERSION="26"\n',
        null,
      ]) {
        final bad = fakeJdkHome(content);
        final found = await hermeticFindJdk17(
          env: <String, String>{},
          runner: (String executable, List<String> arguments) async =>
              ok('${bad.path}\n'),
          operatingSystem: 'macos',
        );
        expect(found, isNull, reason: '$content');
      }
    });

    test('a nonexistent home gives null, never throws', () async {
      final found = await hermeticFindJdk17(
        env: <String, String>{'JAVA_HOME_17': '/nonexistent/jdk/home'},
        runner: (String executable, List<String> arguments) async => ok(),
        operatingSystem: 'linux',
      );
      expect(found, isNull);
    });
  });

  group('shell build ignores an invalid detected JDK', () {
    String? javaHomeLine(ShellRig rig) {
      final props = rig.atBuild[rig.propertiesPath]!;
      final lines =
          props.split('\n').where((l) => l.startsWith('org.gradle.java.home'));
      return lines.isEmpty ? null : lines.single;
    }

    for (final entry in <String, String?>{
      'a JDK 21 home': 'JAVA_VERSION="21.0.1"\n',
      'a JDK 26 home': 'JAVA_VERSION="26"\n',
      'a home without a release file': null,
    }.entries) {
      test('${entry.key} is not used: warns and builds without it', () async {
        final home = fakeJdkHome(entry.value);
        final rig = await ShellRig.create(
          sdk: sdk3106,
          handler: detectsJdk(home.path),
        );

        expect(await rig.go(<String>['shell', 'build']), 0);
        expect(javaHomeLine(rig), isNull);
        expect(rig.err.toString(), contains('JDK 17'));
        expect(rig.err.toString(), contains('PERCH_JAVA_HOME'));
      });
    }

    test('a valid fake JDK 17 home is used', () async {
      final home = fakeJdkHome('JAVA_VERSION="17.0.9"\n');
      final rig = await ShellRig.create(
        sdk: sdk3106,
        handler: detectsJdk(home.path),
      );

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(javaHomeLine(rig), 'org.gradle.java.home=${posix(home.path)}');
      expect(rig.err.toString(), isEmpty);
    });
  });

  group('shell build picks a JDK', () {
    String? javaHomeLine(ShellRig rig) {
      final props = rig.atBuild[rig.propertiesPath]!;
      final lines =
          props.split('\n').where((l) => l.startsWith('org.gradle.java.home'));
      expect(lines.length, lessThanOrEqualTo(1));
      return lines.isEmpty ? null : lines.single;
    }

    bool askedJavaHome(ShellRig rig) =>
        rig.calls.any((c) => c.executable == javaHomeCall);

    Map<String, String> envWith(ShellRig rig, Map<String, String> extra) =>
        <String, String>{...rig.environment(), ...extra};

    test('--java-home wins over PERCH_JAVA_HOME and detection', () async {
      final rig = await ShellRig.create(sdk: sdk3106, handler: detectsJdk());
      final code = await rig.go(
        <String>['shell', 'build', '--java-home', '/flag/jdk'],
        env: envWith(rig, <String, String>{'PERCH_JAVA_HOME': '/env/jdk'}),
      );
      expect(code, 0);
      expect(javaHomeLine(rig), 'org.gradle.java.home=/flag/jdk');
      expect(askedJavaHome(rig), isFalse);
    });

    test('PERCH_JAVA_HOME wins over detection', () async {
      final rig = await ShellRig.create(sdk: sdk3106, handler: detectsJdk());
      final code = await rig.go(
        <String>['shell', 'build'],
        env: envWith(rig, <String, String>{'PERCH_JAVA_HOME': '/env/jdk'}),
      );
      expect(code, 0);
      expect(javaHomeLine(rig), 'org.gradle.java.home=/env/jdk');
      expect(askedJavaHome(rig), isFalse);
      expect(rig.err.toString(), isEmpty);
    });

    test('PERCH_JAVA_HOME is used even when the template does not need 17',
        () async {
      final rig = await ShellRig.create(handler: detectsJdk());
      await rig.go(
        <String>['shell', 'build'],
        env: envWith(rig, <String, String>{'PERCH_JAVA_HOME': '/env/jdk'}),
      );
      expect(javaHomeLine(rig), 'org.gradle.java.home=/env/jdk');
    });

    test('an empty PERCH_JAVA_HOME counts as unset', () async {
      final rig = await ShellRig.create(sdk: sdk3106, handler: detectsJdk());
      await rig.go(
        <String>['shell', 'build'],
        env: envWith(rig, <String, String>{'PERCH_JAVA_HOME': ''}),
      );
      expect(javaHomeLine(rig), 'org.gradle.java.home=${posix(jdk17)}');
    });

    test('Gradle 7.5 (3.10.6): detects JDK 17 and passes it on', () async {
      final rig = await ShellRig.create(sdk: sdk3106, handler: detectsJdk());
      expect(await rig.go(<String>['shell', 'build']), 0);

      expect(javaHomeLine(rig), 'org.gradle.java.home=${posix(jdk17)}');
      final asked = rig.calls.singleWhere((c) => c.executable == javaHomeCall);
      expect(asked.arguments, <String>['-F', '-v', '17']);
      expect(rig.err.toString(), isEmpty);
    });

    test('Gradle 9.5.0 (3.50.0): no detection, no java home, no warning',
        () async {
      final rig = await ShellRig.create(handler: detectsJdk());
      expect(await rig.go(<String>['shell', 'build']), 0);

      expect(javaHomeLine(rig), isNull);
      expect(askedJavaHome(rig), isFalse);
      expect(rig.err.toString(), isEmpty);
    });

    test('JDK 17 needed but not found: proceeds and warns', () async {
      final rig = await ShellRig.create(sdk: sdk3106);
      final code = await rig.go(<String>['shell', 'build']);

      expect(code, 0, reason: 'the build still runs');
      expect(rig.builds, hasLength(2));
      expect(javaHomeLine(rig), isNull);
      final warning = rig.err.toString();
      expect(warning, contains('JDK 17'));
      expect(warning, contains('PERCH_JAVA_HOME'));
    });

    test('a failing java_home counts as not found', () async {
      final rig = await ShellRig.create(
        sdk: sdk3106,
        handler: (call) => call.executable == javaHomeCall ? failed() : null,
      );
      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(javaHomeLine(rig), isNull);
      expect(rig.err.toString(), contains('PERCH_JAVA_HOME'));
    });

    test('unreadable gradle_utils.dart: tries detection anyway', () async {
      final rig = await ShellRig.create(handler: detectsJdk());
      rig.setGradleUtils(null);

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(askedJavaHome(rig), isTrue);
      expect(javaHomeLine(rig), 'org.gradle.java.home=${posix(jdk17)}');
    });

    test('unreadable gradle_utils.dart and no JDK: warns, still builds',
        () async {
      final rig = await ShellRig.create();
      rig.setGradleUtils(null);

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(javaHomeLine(rig), isNull);
      expect(rig.err.toString(), contains('JDK 17'));
      expect(rig.err.toString(), contains('PERCH_JAVA_HOME'));
    });

    test(
        'a gradle_utils.dart without the version line is treated as unreadable',
        () async {
      final rig = await ShellRig.create(handler: detectsJdk());
      rig.setGradleUtils('void main() {}\n');

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(askedJavaHome(rig), isTrue);
      expect(javaHomeLine(rig), 'org.gradle.java.home=${posix(jdk17)}');
    });

    test('a cache hit does no JDK detection at all', () async {
      final rig = await ShellRig.create(sdk: sdk3106, handler: detectsJdk());
      rig.putApk();

      expect(await rig.go(<String>['shell', 'build']), 0);
      expect(rig.calls, isEmpty);
      expect(rig.builds, isEmpty);
    });
  });

  group('install-triggered build picks a JDK', () {
    final stale = fixture('dumpsys/installed.txt').replaceFirst(
      'versionName=0.1.0',
      'versionName=3.10.6-perch-aaaaaaaaaaaa-t$buildKey8',
    );

    ProcessResult? Function(Call) installHandler(
      ProcessResult? Function(Call) other,
    ) {
      return (call) {
        if (call.arguments.contains('dumpsys')) return ok(stale);
        return other(call);
      };
    }

    Future<Directory> bundle() async {
      final dir = await Directory.systemTemp.createTemp('perch_jdk_install_');
      addTearDown(() => dir.delete(recursive: true));
      File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
      return dir;
    }

    String? javaHomeLine(ShellRig rig) {
      final props = rig.atBuild[rig.propertiesPath]!;
      final lines =
          props.split('\n').where((l) => l.startsWith('org.gradle.java.home'));
      return lines.isEmpty ? null : lines.single;
    }

    test('Gradle 7.5: detects JDK 17 for the auto-build', () async {
      final rig = await ShellRig.create(
        sdk: sdk3106,
        handler: installHandler(detectsJdk()),
      );
      final dir = await bundle();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.builds, hasLength(2));
      expect(javaHomeLine(rig), 'org.gradle.java.home=${posix(jdk17)}');
    });

    test('PERCH_JAVA_HOME applies to the auto-build too', () async {
      final rig = await ShellRig.create(
        sdk: sdk3106,
        handler: installHandler(detectsJdk()),
      );
      final dir = await bundle();

      final code = await rig.go(
        <String>['android', 'install', dir.path],
        env: <String, String>{
          ...rig.environment(),
          'PERCH_JAVA_HOME': '/env/jdk',
        },
      );
      expect(code, 0);
      expect(javaHomeLine(rig), 'org.gradle.java.home=/env/jdk');
      expect(
        rig.calls.any((c) => c.executable == javaHomeCall),
        isFalse,
      );
    });

    test('no JDK found: the install still builds and warns', () async {
      final rig = await ShellRig.create(
        sdk: sdk3106,
        handler: installHandler((_) => null),
      );
      final dir = await bundle();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(javaHomeLine(rig), isNull);
      expect(rig.err.toString(), contains('JDK 17'));
      expect(rig.err.toString(), contains('PERCH_JAVA_HOME'));
    });
  });
}
