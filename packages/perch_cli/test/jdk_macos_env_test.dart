import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// On macOS, when `java_home` finds no JDK 17 (or is not there), the
/// `JAVA_HOME_17_X64`, `JAVA_HOME_17_ARM64` and `JAVA_HOME_17` variables are
/// checked, in that order, BEFORE Android Studio's JBR.
///
/// - `java_home` that finds a JDK 17 wins over the variables.
/// - A variable that is set but is not a JDK 17 gives null, with no further
///   look (a misconfigured variable should be fixed, not hidden): as on
///   Linux and Windows.
/// - Empty variables are ignored.
const String jbr =
    '/Applications/Android Studio.app/Contents/jbr/Contents/Home';

String v(String version) => 'JAVA_VERSION="$version"\n';

Future<String?> find(
  Map<String, String> env, {
  String? javaHome,
  bool javaHomeMissing = false,
  Map<String, String> release = const <String, String>{},
  bool jbrIsJdk17 = true,
}) {
  final homes = <String, String>{
    if (jbrIsJdk17) jbr: v('17.0.7'),
    ...release,
  };
  return findJdk17(
    env: env,
    operatingSystem: 'macos',
    runner: (String executable, List<String> arguments) async {
      if (javaHomeMissing) {
        throw ProcessException(executable, arguments, 'not found', 2);
      }
      return javaHome == null
          ? ProcessResult(0, 1, '', 'Unable to find any JVMs')
          : ProcessResult(0, 0, '$javaHome\n', '');
    },
    read: (String path) {
      for (final suffix in <String>['/release', r'\release']) {
        if (path.endsWith(suffix)) {
          return homes[path.substring(0, path.length - suffix.length)];
        }
      }
      return null;
    },
    listDir: (String directory) => const <String>[],
    fileExists: (String path) => path == '$jbr/bin/javac',
  );
}

void main() {
  group('after java_home fails', () {
    test('JAVA_HOME_17_ARM64 is used, before the JBR', () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME_17_ARM64': '/arm64'},
          release: <String, String>{'/arm64': v('17.0.9')},
        ),
        '/arm64',
      );
    });

    test('JAVA_HOME_17_X64 is used', () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME_17_X64': '/x64'},
          release: <String, String>{'/x64': v('17.0.9')},
        ),
        '/x64',
      );
    });

    test('JAVA_HOME_17 is used', () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME_17': '/plain'},
          release: <String, String>{'/plain': v('17.0.9')},
        ),
        '/plain',
      );
    });

    test('the order is X64, ARM64, JAVA_HOME_17', () async {
      final release = <String, String>{
        '/x64': v('17.0.1'),
        '/arm64': v('17.0.2'),
        '/plain': v('17.0.3'),
      };
      expect(
        await find(
          <String, String>{
            'JAVA_HOME_17_X64': '/x64',
            'JAVA_HOME_17_ARM64': '/arm64',
            'JAVA_HOME_17': '/plain',
          },
          release: release,
        ),
        '/x64',
      );
      expect(
        await find(
          <String, String>{
            'JAVA_HOME_17_ARM64': '/arm64',
            'JAVA_HOME_17': '/plain',
          },
          release: release,
        ),
        '/arm64',
      );
    });

    test('java_home that is not installed at all: the variables still count',
        () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME_17_ARM64': '/arm64'},
          javaHomeMissing: true,
          release: <String, String>{'/arm64': v('17.0.9')},
        ),
        '/arm64',
      );
    });

    test('a variable that is not a JDK 17 gives null, not the JBR', () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME_17_ARM64': '/arm64'},
          release: <String, String>{'/arm64': v('21.0.1')},
        ),
        isNull,
      );
    });

    test('a variable without a release file gives null, not the JBR', () async {
      expect(
        await find(<String, String>{'JAVA_HOME_17': '/nowhere'}),
        isNull,
      );
    });

    test('empty variables are ignored: on to the JBR', () async {
      expect(
        await find(<String, String>{
          'JAVA_HOME_17_X64': '',
          'JAVA_HOME_17_ARM64': '',
          'JAVA_HOME_17': '',
        }),
        jbr,
      );
    });

    test('no variable at all: the JBR, as before', () async {
      expect(await find(const <String, String>{}), jbr);
    });

    test('no variable and no JBR: null', () async {
      expect(
        await find(const <String, String>{}, jbrIsJdk17: false),
        isNull,
      );
    });

    test('the generic JAVA_HOME says nothing about 17 and is ignored',
        () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME': '/generic'},
          release: <String, String>{'/generic': v('17.0.9')},
          jbrIsJdk17: false,
        ),
        isNull,
      );
    });
  });

  group('java_home that finds a JDK', () {
    test('wins over the variables', () async {
      expect(
        await find(
          <String, String>{'JAVA_HOME_17_ARM64': '/arm64'},
          javaHome: '/from/java_home',
          release: <String, String>{
            '/from/java_home': v('17.0.9'),
            '/arm64': v('17.0.12'),
          },
        ),
        '/from/java_home',
      );
    });
  });

  group('Linux and Windows are unchanged', () {
    for (final os in <String>['linux', 'windows']) {
      test('$os: the variables first, then no java_home call', () async {
        final found = await findJdk17(
          env: <String, String>{'JAVA_HOME_17_X64': '/x64'},
          operatingSystem: os,
          runner: (String executable, List<String> arguments) =>
              throw StateError('java_home is for macOS only'),
          read: (String path) => path.endsWith('release') ? v('17.0.9') : null,
          listDir: (String directory) => const <String>[],
          fileExists: (String path) => false,
        );
        expect(found, '/x64');
      });
    }
  });
}
