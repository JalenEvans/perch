import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'doctor_test.dart' show doctor;
import 'support/shell_rig.dart';
import 'support/shell_rig_host.dart';

/// Finding a JDK 17 without help from the environment (T-710).
///
/// `findJdk17({env, runner, operatingSystem, FileReader? read,
/// List<String> Function(String directory)? listDir,
/// bool Function(String path)? fileExists})`: `listDir` returns the NAMES of
/// the entries of a directory (empty when it does not exist); `fileExists`
/// says whether a file exists (both default to the real file system).
///
/// Order, first valid one wins:
///   - macOS: `/usr/libexec/java_home -F -v 17`, then Android Studio's JBR;
///   - Linux, Windows: `JAVA_HOME_17_X64`, `_ARM64`, `JAVA_HOME_17` (as
///     before: a variable that is set but not a JDK 17 gives null, with no
///     scan), then the scan, then Android Studio's JBR.
/// Scan: Linux `/usr/lib/jvm/*17*`; Windows
/// `%ProgramFiles%\{Eclipse Adoptium,Microsoft,Zulu,Java}\jdk-17*`. A scanned
/// home or a JBR is valid only if its `release` says `JAVA_VERSION="17…"` AND
/// it has `bin/javac` (`bin\javac.exe` on Windows): a JRE is rejected. The
/// highest 17.x of the scan wins (compared as numbers: 17.0.10 > 17.0.9); a
/// tie goes to the first found. JBR: macOS `/Applications/Android
/// Studio.app/Contents/jbr/Contents/Home`; Linux `/opt/android-studio/jbr`,
/// then `$HOME/android-studio/jbr`; Windows `%ProgramFiles%\Android\Android
/// Studio\jbr`. Windows environment names are case-insensitive.
class Machine {
  Machine({
    this.dirs = const <String, List<String>>{},
    this.release = const <String, String>{},
    this.files = const <String>{},
  });

  /// Directory -> entry names.
  final Map<String, List<String>> dirs;

  /// Home -> content of its `release` file (key is the home, not the file).
  final Map<String, String> release;

  /// Files that exist (javac and the like).
  final Set<String> files;

  final List<String> listed = <String>[];

  Future<String?> find(
    String os,
    Map<String, String> env, {
    String? javaHome,
  }) {
    return findJdk17(
      env: env,
      operatingSystem: os,
      runner: (String executable, List<String> arguments) async {
        if (executable != '/usr/libexec/java_home') {
          fail('unexpected $executable');
        }
        return javaHome == null
            ? ProcessResult(0, 1, '', 'Unable to find any JVMs')
            : ProcessResult(0, 0, '$javaHome\n', '');
      },
      read: (String path) {
        // The `release` file of a home, whichever separator the library uses.
        for (final suffix in <String>['/release', r'\release']) {
          if (path.endsWith(suffix)) {
            return release[path.substring(0, path.length - suffix.length)];
          }
        }
        return null;
      },
      listDir: (String directory) {
        listed.add(directory);
        return dirs[directory] ?? const <String>[];
      },
      fileExists: files.contains,
    );
  }
}

String v(String version) => 'JAVA_VERSION="$version"\n';

const String lib = '/usr/lib/jvm';

void main() {
  group('Linux: /usr/lib/jvm/*17*', () {
    Map<String, String> env([Map<String, String> more = const {}]) =>
        <String, String>{'HOME': '/home/me', ...more};

    test('a JDK 17 in the scan', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>[
            'java-11-openjdk-amd64',
            'java-17-openjdk-amd64',
            'java-21-openjdk-amd64',
          ],
        },
        release: <String, String>{
          '$lib/java-11-openjdk-amd64': v('11.0.2'),
          '$lib/java-17-openjdk-amd64': v('17.0.9'),
          '$lib/java-21-openjdk-amd64': v('21.0.1'),
        },
        files: <String>{
          '$lib/java-11-openjdk-amd64/bin/javac',
          '$lib/java-17-openjdk-amd64/bin/javac',
          '$lib/java-21-openjdk-amd64/bin/javac',
        },
      );
      expect(await m.find('linux', env()), '$lib/java-17-openjdk-amd64');
      expect(m.listed, contains(lib));
    });

    test('the highest 17.x wins, compared as numbers', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>[
            'java-17-openjdk-amd64',
            'temurin-17-jdk-amd64',
            'jdk-17.0.9',
          ],
        },
        release: <String, String>{
          '$lib/java-17-openjdk-amd64': v('17.0.9'),
          '$lib/temurin-17-jdk-amd64': v('17.0.12'),
          '$lib/jdk-17.0.9': v('17.0.10'),
        },
        files: <String>{
          '$lib/java-17-openjdk-amd64/bin/javac',
          '$lib/temurin-17-jdk-amd64/bin/javac',
          '$lib/jdk-17.0.9/bin/javac',
        },
      );
      expect(await m.find('linux', env()), '$lib/temurin-17-jdk-amd64');
    });

    test('17.0.10 beats 17.0.9 whatever the order', () async {
      for (final names in <List<String>>[
        <String>['a-17', 'b-17'],
        <String>['b-17', 'a-17'],
      ]) {
        final m = Machine(
          dirs: <String, List<String>>{lib: names},
          release: <String, String>{
            '$lib/a-17': v('17.0.9'),
            '$lib/b-17': v('17.0.10'),
          },
          files: <String>{'$lib/a-17/bin/javac', '$lib/b-17/bin/javac'},
        );
        expect(await m.find('linux', env()), '$lib/b-17');
      }
    });

    test('a tie goes to the first one found', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['first-17', 'second-17'],
        },
        release: <String, String>{
          '$lib/first-17': v('17.0.9'),
          '$lib/second-17': v('17.0.9'),
        },
        files: <String>{'$lib/first-17/bin/javac', '$lib/second-17/bin/javac'},
      );
      expect(await m.find('linux', env()), '$lib/first-17');
    });

    test('a JRE without bin/javac is rejected', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['java-17-openjdk-jre'],
        },
        release: <String, String>{'$lib/java-17-openjdk-jre': v('17.0.9')},
      );
      expect(await m.find('linux', env()), isNull);
    });

    test('a JRE does not hide a real JDK', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['java-17-openjdk-jre', 'java-17-openjdk-amd64'],
        },
        release: <String, String>{
          '$lib/java-17-openjdk-jre': v('17.0.12'),
          '$lib/java-17-openjdk-amd64': v('17.0.9'),
        },
        files: <String>{'$lib/java-17-openjdk-amd64/bin/javac'},
      );
      expect(await m.find('linux', env()), '$lib/java-17-openjdk-amd64');
    });

    test('a name with 17 whose release says otherwise is rejected', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['jdk-21.0.1+17'],
        },
        release: <String, String>{'$lib/jdk-21.0.1+17': v('21.0.1')},
        files: <String>{'$lib/jdk-21.0.1+17/bin/javac'},
      );
      expect(await m.find('linux', env()), isNull);
    });

    test('a name without 17 is never looked at', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['default-java', 'java-11-openjdk-amd64'],
        },
        release: <String, String>{
          '$lib/default-java': v('17.0.9'),
          '$lib/java-11-openjdk-amd64': v('17.0.9'),
        },
        files: <String>{
          '$lib/default-java/bin/javac',
          '$lib/java-11-openjdk-amd64/bin/javac',
        },
      );
      expect(await m.find('linux', env()), isNull);
    });

    test('a home with no release file is rejected', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['java-17-x'],
        },
        files: <String>{'$lib/java-17-x/bin/javac'},
      );
      expect(await m.find('linux', env()), isNull);
    });

    test('no /usr/lib/jvm at all: null', () async {
      expect(await Machine().find('linux', env()), isNull);
    });

    test('the environment variables come first, without a scan', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['java-17-openjdk-amd64'],
        },
        release: <String, String>{
          '/env/jdk': v('17.0.1'),
          '$lib/java-17-openjdk-amd64': v('17.0.9'),
        },
        files: <String>{'$lib/java-17-openjdk-amd64/bin/javac'},
      );
      expect(
        await m.find(
            'linux', env(<String, String>{'JAVA_HOME_17_X64': '/env/jdk'})),
        '/env/jdk',
      );
      expect(m.listed, isEmpty);
    });

    test('a variable that is set but invalid gives null, with no scan',
        () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['java-17-openjdk-amd64'],
        },
        release: <String, String>{
          '/env/jdk': v('21.0.1'),
          '$lib/java-17-openjdk-amd64': v('17.0.9'),
        },
        files: <String>{'$lib/java-17-openjdk-amd64/bin/javac'},
      );
      expect(
        await m.find(
            'linux', env(<String, String>{'JAVA_HOME_17': '/env/jdk'})),
        isNull,
      );
      expect(m.listed, isEmpty);
    });
  });

  group('Windows: %ProgramFiles%\\{vendor}\\jdk-17*', () {
    const pf = r'C:\Program Files';
    final env = <String, String>{'ProgramFiles': pf};

    String home(String vendor, String name) => '$pf\\$vendor\\$name';

    test('Eclipse Adoptium', () async {
      final adoptium = home('Eclipse Adoptium', 'jdk-17.0.9.9-hotspot');
      final m = Machine(
        dirs: <String, List<String>>{
          '$pf\\Eclipse Adoptium': <String>['jdk-17.0.9.9-hotspot'],
        },
        release: <String, String>{adoptium: v('17.0.9')},
        files: <String>{'$adoptium\\bin\\javac.exe'},
      );
      expect(await m.find('windows', env), adoptium);
    });

    test('Microsoft, Zulu and Java are looked at too', () async {
      for (final vendor in <String>['Microsoft', 'Zulu', 'Java']) {
        final jdk = home(vendor, 'jdk-17.0.2');
        final m = Machine(
          dirs: <String, List<String>>{
            '$pf\\$vendor': <String>['jdk-17.0.2'],
          },
          release: <String, String>{jdk: v('17.0.2')},
          files: <String>{'$jdk\\bin\\javac.exe'},
        );
        expect(await m.find('windows', env), jdk, reason: vendor);
      }
    });

    test('the highest 17.x across the vendors wins', () async {
      final a = home('Eclipse Adoptium', 'jdk-17.0.9.9-hotspot');
      final b = home('Microsoft', 'jdk-17.0.12.7-hotspot');
      final c = home('Java', 'jdk-17.0.10');
      final m = Machine(
        dirs: <String, List<String>>{
          '$pf\\Eclipse Adoptium': <String>['jdk-17.0.9.9-hotspot'],
          '$pf\\Microsoft': <String>['jdk-17.0.12.7-hotspot'],
          '$pf\\Java': <String>['jdk-17.0.10'],
        },
        release: <String, String>{
          a: v('17.0.9'),
          b: v('17.0.12'),
          c: v('17.0.10'),
        },
        files: <String>{
          '$a\\bin\\javac.exe',
          '$b\\bin\\javac.exe',
          '$c\\bin\\javac.exe',
        },
      );
      expect(await m.find('windows', env), b);
    });

    test('other versions and other names are ignored', () async {
      final ok = home('Eclipse Adoptium', 'jdk-17.0.9.9-hotspot');
      final m = Machine(
        dirs: <String, List<String>>{
          '$pf\\Eclipse Adoptium': <String>[
            'jdk-21.0.1.12-hotspot',
            'jdk-11.0.21.9-hotspot',
            'jre-17.0.9.9-hotspot',
            'jdk-17.0.9.9-hotspot',
          ],
        },
        release: <String, String>{
          home('Eclipse Adoptium', 'jdk-21.0.1.12-hotspot'): v('21.0.1'),
          home('Eclipse Adoptium', 'jdk-11.0.21.9-hotspot'): v('11.0.21'),
          home('Eclipse Adoptium', 'jre-17.0.9.9-hotspot'): v('17.0.9'),
          ok: v('17.0.9'),
        },
        files: <String>{
          '${home('Eclipse Adoptium', 'jre-17.0.9.9-hotspot')}\\bin\\javac.exe',
          '$ok\\bin\\javac.exe',
        },
      );
      expect(await m.find('windows', env), ok);
    });

    test('a JRE without javac.exe is rejected', () async {
      final jre = home('Java', 'jdk-17.0.9');
      final m = Machine(
        dirs: <String, List<String>>{
          '$pf\\Java': <String>['jdk-17.0.9'],
        },
        release: <String, String>{jre: v('17.0.9')},
        files: <String>{'$jre\\bin\\java.exe'},
      );
      expect(await m.find('windows', env), isNull);
    });

    test('ProgramFiles in any case', () async {
      final jdk = home('Microsoft', 'jdk-17.0.2');
      final m = Machine(
        dirs: <String, List<String>>{
          '$pf\\Microsoft': <String>['jdk-17.0.2'],
        },
        release: <String, String>{jdk: v('17.0.2')},
        files: <String>{'$jdk\\bin\\javac.exe'},
      );
      expect(
        await m.find('windows', <String, String>{'PROGRAMFILES': pf}),
        jdk,
      );
    });

    test('no ProgramFiles: nothing to scan, no crash', () async {
      final m = Machine();
      expect(await m.find('windows', <String, String>{}), isNull);
      expect(m.listed, isEmpty);
    });

    test('JAVA_HOME_17_X64 first, as on Linux', () async {
      final m = Machine(release: <String, String>{r'D:\jdk17': v('17.0.1')});
      expect(
        await m.find(
          'windows',
          <String, String>{...env, 'JAVA_HOME_17_X64': r'D:\jdk17'},
        ),
        r'D:\jdk17',
      );
      expect(m.listed, isEmpty);
    });
  });

  group("Android Studio's JBR", () {
    const macJbr =
        '/Applications/Android Studio.app/Contents/jbr/Contents/Home';

    test('macOS: after java_home fails, if it says 17', () async {
      final m = Machine(
        release: <String, String>{macJbr: v('17.0.7')},
        files: <String>{'$macJbr/bin/javac'},
      );
      expect(await m.find('macos', <String, String>{}), macJbr);
    });

    test('macOS: java_home wins over it', () async {
      final m = Machine(
        release: <String, String>{
          macJbr: v('17.0.7'),
          '/jdk17': v('17.0.9'),
        },
        files: <String>{'$macJbr/bin/javac'},
      );
      expect(
        await m.find('macos', <String, String>{}, javaHome: '/jdk17'),
        '/jdk17',
      );
    });

    test('macOS: a JBR that says 21 is not used', () async {
      final m = Machine(
        release: <String, String>{macJbr: v('21.0.5')},
        files: <String>{'$macJbr/bin/javac'},
      );
      expect(await m.find('macos', <String, String>{}), isNull);
    });

    test('macOS: a JBR without javac is not used', () async {
      final m = Machine(release: <String, String>{macJbr: v('17.0.7')});
      expect(await m.find('macos', <String, String>{}), isNull);
    });

    test('Linux: /opt/android-studio/jbr', () async {
      final m = Machine(
        release: <String, String>{'/opt/android-studio/jbr': v('17.0.7')},
        files: <String>{'/opt/android-studio/jbr/bin/javac'},
      );
      expect(
        await m.find('linux', <String, String>{'HOME': '/home/me'}),
        '/opt/android-studio/jbr',
      );
    });

    test('Linux: then ~/android-studio/jbr', () async {
      final m = Machine(
        release: <String, String>{'/home/me/android-studio/jbr': v('17.0.7')},
        files: <String>{'/home/me/android-studio/jbr/bin/javac'},
      );
      expect(
        await m.find('linux', <String, String>{'HOME': '/home/me'}),
        '/home/me/android-studio/jbr',
      );
    });

    test('Linux: /opt wins over ~', () async {
      final m = Machine(
        release: <String, String>{
          '/opt/android-studio/jbr': v('17.0.7'),
          '/home/me/android-studio/jbr': v('17.0.9'),
        },
        files: <String>{
          '/opt/android-studio/jbr/bin/javac',
          '/home/me/android-studio/jbr/bin/javac',
        },
      );
      expect(
        await m.find('linux', <String, String>{'HOME': '/home/me'}),
        '/opt/android-studio/jbr',
      );
    });

    test('Linux: a 21 JBR is skipped for the next place', () async {
      final m = Machine(
        release: <String, String>{
          '/opt/android-studio/jbr': v('21.0.5'),
          '/home/me/android-studio/jbr': v('17.0.9'),
        },
        files: <String>{
          '/opt/android-studio/jbr/bin/javac',
          '/home/me/android-studio/jbr/bin/javac',
        },
      );
      expect(
        await m.find('linux', <String, String>{'HOME': '/home/me'}),
        '/home/me/android-studio/jbr',
      );
    });

    test('Linux: the scan wins over the JBR', () async {
      final m = Machine(
        dirs: <String, List<String>>{
          lib: <String>['java-17-openjdk-amd64'],
        },
        release: <String, String>{
          '$lib/java-17-openjdk-amd64': v('17.0.9'),
          '/opt/android-studio/jbr': v('17.0.12'),
        },
        files: <String>{
          '$lib/java-17-openjdk-amd64/bin/javac',
          '/opt/android-studio/jbr/bin/javac',
        },
      );
      expect(
        await m.find('linux', <String, String>{'HOME': '/home/me'}),
        '$lib/java-17-openjdk-amd64',
      );
    });

    test(r'Windows: %ProgramFiles%\Android\Android Studio\jbr', () async {
      const jbr = r'C:\Program Files\Android\Android Studio\jbr';
      final m = Machine(
        release: <String, String>{jbr: v('17.0.7')},
        files: <String>{'$jbr\\bin\\javac.exe'},
      );
      expect(
        await m.find(
          'windows',
          <String, String>{'ProgramFiles': r'C:\Program Files'},
        ),
        jbr,
      );
    });

    test('Windows: the scan wins over the JBR', () async {
      const pf = r'C:\Program Files';
      const jdk = '$pf\\Microsoft\\jdk-17.0.2';
      const jbr = '$pf\\Android\\Android Studio\\jbr';
      final m = Machine(
        dirs: <String, List<String>>{
          '$pf\\Microsoft': <String>['jdk-17.0.2'],
        },
        release: <String, String>{jdk: v('17.0.2'), jbr: v('17.0.12')},
        files: <String>{'$jdk\\bin\\javac.exe', '$jbr\\bin\\javac.exe'},
      );
      expect(
        await m.find('windows', <String, String>{'ProgramFiles': pf}),
        jdk,
      );
    });
  });

  group('where it is used', () {
    test('doctor finds a scanned JDK 17 and names it', () async {
      const home = '/usr/lib/jvm/java-17-openjdk-amd64';
      final r = await doctor(
        projectWrapper: '7.6.3',
        operatingSystem: 'linux',
        dirs: <String, List<String>>{
          lib: <String>['java-17-openjdk-amd64'],
        },
        files: <String, String>{'$home/release': v('17.0.9')},
        existing: <String>{
          '/android/sdk',
          '/opt/perch/bin/perch',
          '$home/bin/javac',
        },
      );
      expect(r.status('JDK 17'), 'PASS');
      expect(r.line('JDK 17'), contains(home));
    });

    test('doctor: nothing found is still a WARN with the PERCH_JAVA_HOME hint',
        () async {
      final r = await doctor(projectWrapper: '7.6.3', operatingSystem: 'linux');
      expect(r.status('JDK 17'), 'WARN');
      expect(r.hint('JDK 17'), contains('PERCH_JAVA_HOME'));
    });

    test('shell build on Linux uses the scanned JDK 17', () async {
      const home = '/usr/lib/jvm/java-17-openjdk-amd64';
      final rig = await ShellRig.create(sdk: sdk3106);
      final code = await rig.goHost(
        <String>['shell', 'build'],
        operatingSystem: 'linux',
        listDir: (directory) =>
            directory == lib ? <String>['java-17-openjdk-amd64'] : <String>[],
        fileExists: (path) => path == '$home/bin/javac',
        readFile: (path) => path == '$home/release' ? v('17.0.9') : null,
      );
      expect(code, 0, reason: rig.err.toString());
      final props = rig.atBuild[rig.propertiesPath]!;
      expect(props, contains('org.gradle.java.home=$home'));
    });

    test('shell build on Linux with nothing found says how to fix it',
        () async {
      final rig = await ShellRig.create(sdk: sdk3106);
      final code = await rig.goHost(
        <String>['shell', 'build'],
        operatingSystem: 'linux',
      );
      expect(code, 0);
      expect(rig.err.toString(), contains('PERCH_JAVA_HOME'));
    });
  });
}
