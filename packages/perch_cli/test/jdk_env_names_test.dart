import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// J1: the JAVA_HOME_17 variables, in both spellings of the architecture.
///
/// GitHub's macOS and Linux runners (and installers on arm64) name them
/// `JAVA_HOME_17_X64`, `JAVA_HOME_17_arm64` and so on; POSIX environment names
/// are case-sensitive, so the spellings are tried one by one. On macOS and
/// Linux, in this order, the first one that is set (non-empty) decides:
///
///   `JAVA_HOME_17_X64`, `JAVA_HOME_17_x64`, `JAVA_HOME_17_ARM64`,
///   `JAVA_HOME_17_arm64`, `JAVA_HOME_17`
///
/// - On macOS they come after `java_home` (a JDK 17 it finds wins) and before
///   Android Studio's JBR; on Linux before the `/usr/lib/jvm` scan.
/// - A variable that is set but is not a JDK 17 gives null: no scan, no JBR.
/// - Empty ones are ignored. Other spellings (`java_home_17_x64`,
///   `JAVA_HOME_17_Arm64`) and the generic `JAVA_HOME` do not count.
/// - Windows is unchanged: its names are case-insensitive, so `JAVA_HOME_17_X64`
///   also finds `JAVA_HOME_17_x64`; the order there is `_X64`, `_ARM64`, then
///   `JAVA_HOME_17`.
const String jbr =
    '/Applications/Android Studio.app/Contents/jbr/Contents/Home';
const String optJbr = '/opt/android-studio/jbr';
const String lib = '/usr/lib/jvm';

String v(String version) => 'JAVA_VERSION="$version"\n';

const List<String> posixNames = <String>[
  'JAVA_HOME_17_X64',
  'JAVA_HOME_17_x64',
  'JAVA_HOME_17_ARM64',
  'JAVA_HOME_17_arm64',
  'JAVA_HOME_17',
];

class Machine {
  Machine({this.release = const <String, String>{}});

  /// Home -> release file.
  final Map<String, String> release;
  final List<String> listed = <String>[];

  Future<String?> find(
    String os,
    Map<String, String> env, {
    bool javaHomeFinds = false,
  }) {
    final homes = <String, String>{
      jbr: v('17.0.7'),
      optJbr: v('17.0.7'),
      '$lib/java-17-openjdk-amd64': v('17.0.9'),
      ...release,
    };
    return findJdk17(
      env: env,
      operatingSystem: os,
      runner: (String executable, List<String> arguments) async => javaHomeFinds
          ? ProcessResult(0, 0, '/from/java_home\n', '')
          : ProcessResult(0, 1, '', 'Unable to find any JVMs'),
      read: (String path) {
        if (path == '/from/java_home/release') return v('17.0.1');
        for (final suffix in <String>['/release', r'\release']) {
          if (path.endsWith(suffix)) {
            return homes[path.substring(0, path.length - suffix.length)];
          }
        }
        return null;
      },
      listDir: (String directory) {
        listed.add(directory);
        return directory == lib
            ? <String>['java-17-openjdk-amd64']
            : const <String>[];
      },
      fileExists: (String path) =>
          path == '$jbr/bin/javac' ||
          path == '$optJbr/bin/javac' ||
          path == '$lib/java-17-openjdk-amd64/bin/javac',
    );
  }
}

Map<String, String> homes(Iterable<String> names) =>
    <String, String>{for (final name in names) name: '/home/of/$name'};

Map<String, String> valid(Iterable<String> names) =>
    <String, String>{for (final name in names) '/home/of/$name': v('17.0.9')};

void main() {
  for (final os in <String>['macos', 'linux']) {
    group('$os: the spellings', () {
      for (final name in posixNames) {
        test('$name alone is used', () async {
          final m = Machine(release: valid(<String>[name]));
          expect(await m.find(os, homes(<String>[name])), '/home/of/$name');
        });
      }

      test('the order is X64, x64, ARM64, arm64, JAVA_HOME_17', () async {
        for (var i = 0; i < posixNames.length; i++) {
          final set = posixNames.sublist(i);
          final m = Machine(release: valid(set));
          expect(
            await m.find(os, homes(set)),
            '/home/of/${posixNames[i]}',
            reason: 'with ${set.join(', ')} set',
          );
        }
      });

      test('the first one set decides, even if a later one is a JDK 17',
          () async {
        final m = Machine(
          release: <String, String>{
            '/home/of/JAVA_HOME_17_x64': v('21.0.1'),
            '/home/of/JAVA_HOME_17_arm64': v('17.0.9'),
          },
        );
        expect(
          await m.find(
            os,
            homes(<String>['JAVA_HOME_17_x64', 'JAVA_HOME_17_arm64']),
          ),
          isNull,
        );
      });

      for (final name in posixNames) {
        test('$name set but not a JDK 17: null, no scan, no JBR', () async {
          final m = Machine(
            release: <String, String>{'/home/of/$name': v('21.0.1')},
          );
          expect(await m.find(os, homes(<String>[name])), isNull);
          expect(m.listed, isEmpty);
        });

        test('$name set, without a release file: null', () async {
          final m = Machine();
          expect(await m.find(os, homes(<String>[name])), isNull);
        });
      }

      test('empty variables are ignored: the next one is used', () async {
        final m = Machine(release: valid(<String>['JAVA_HOME_17_arm64']));
        expect(
          await m.find(os, <String, String>{
            'JAVA_HOME_17_X64': '',
            'JAVA_HOME_17_x64': '',
            'JAVA_HOME_17_ARM64': '',
            'JAVA_HOME_17_arm64': '/home/of/JAVA_HOME_17_arm64',
          }),
          '/home/of/JAVA_HOME_17_arm64',
        );
      });

      test('all empty: on to the next place', () async {
        final m = Machine();
        final found = await m.find(os, <String, String>{
          for (final name in posixNames) name: '',
        });
        expect(found, isNotNull, reason: 'the scan or the JBR answers');
      });

      for (final other in <String>[
        'java_home_17_x64',
        'JAVA_HOME_17_Arm64',
        'JAVA_HOME_17_X86',
        'JAVA_HOME',
      ]) {
        test('$other does not count', () async {
          final m = Machine(release: valid(<String>[other]));
          final found = await m.find(os, homes(<String>[other]));
          expect(found, isNot('/home/of/$other'));
        });
      }
    });
  }

  group('macOS: where they come in', () {
    test('after java_home that finds a JDK 17', () async {
      final m = Machine(release: valid(<String>['JAVA_HOME_17_arm64']));
      expect(
        await m.find(
          'macos',
          homes(<String>['JAVA_HOME_17_arm64']),
          javaHomeFinds: true,
        ),
        '/from/java_home',
      );
    });

    test('before the JBR', () async {
      final m = Machine(release: valid(<String>['JAVA_HOME_17_x64']));
      expect(
        await m.find('macos', homes(<String>['JAVA_HOME_17_x64'])),
        '/home/of/JAVA_HOME_17_x64',
      );
    });

    test('without any: the JBR, as before', () async {
      expect(await Machine().find('macos', const <String, String>{}), jbr);
    });

    test('a set but invalid lowercase one does not fall back to the JBR',
        () async {
      final m = Machine(
        release: <String, String>{'/home/of/JAVA_HOME_17_arm64': v('21.0.1')},
      );
      expect(
        await m.find('macos', homes(<String>['JAVA_HOME_17_arm64'])),
        isNull,
      );
    });
  });

  group('Linux: where they come in', () {
    test('before the scan, which is then not even listed', () async {
      final m = Machine(release: valid(<String>['JAVA_HOME_17_x64']));
      expect(
        await m.find('linux', homes(<String>['JAVA_HOME_17_x64'])),
        '/home/of/JAVA_HOME_17_x64',
      );
      expect(m.listed, isEmpty);
    });

    test('without any: the scan, as before', () async {
      final m = Machine();
      expect(
        await m.find('linux', const <String, String>{}),
        '$lib/java-17-openjdk-amd64',
      );
    });
  });

  group('Windows is unchanged', () {
    const pf = r'C:\Program Files';

    test('names are case-insensitive: _x64 finds _X64', () async {
      final m = Machine(release: <String, String>{r'D:\jdk17': v('17.0.9')});
      expect(
        await m.find('windows', <String, String>{
          'JAVA_HOME_17_x64': r'D:\jdk17',
          'ProgramFiles': pf,
        }),
        r'D:\jdk17',
      );
    });

    test('the order is X64, ARM64, JAVA_HOME_17', () async {
      final m = Machine(
        release: <String, String>{
          r'D:\x64': v('17.0.1'),
          r'D:\arm64': v('17.0.2'),
          r'D:\plain': v('17.0.3'),
        },
      );
      expect(
        await m.find('windows', <String, String>{
          'JAVA_HOME_17_X64': r'D:\x64',
          'JAVA_HOME_17_ARM64': r'D:\arm64',
          'JAVA_HOME_17': r'D:\plain',
        }),
        r'D:\x64',
      );
      expect(
        await m.find('windows', <String, String>{
          'JAVA_HOME_17_ARM64': r'D:\arm64',
          'JAVA_HOME_17': r'D:\plain',
        }),
        r'D:\arm64',
      );
    });

    test('a set but invalid one gives null', () async {
      final m = Machine(release: <String, String>{r'D:\old': v('21.0.1')});
      expect(
        await m.find('windows', <String, String>{
          'JAVA_HOME_17_X64': r'D:\old',
          'ProgramFiles': pf,
        }),
        isNull,
      );
    });
  });
}
