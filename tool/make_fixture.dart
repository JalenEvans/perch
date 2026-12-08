// Generates one of the project-shell fixture apps (examples/project_fixtures)
// with a given Flutter SDK: `flutter create`, then the fixture's overlay.
//
// Usage, from the repo root:
//   dart run tool/make_fixture.dart <kotlin_app|java_app> <new-dir>
//       --sdk <flutter-sdk-dir>
//
// If PERCH_JAVA_HOME is set, Gradle is pointed at that JDK (old SDKs need 17).
import 'dart:io';

const String _org = 'com.example.fixture';

Future<void> main(List<String> args) async {
  if (args.length != 4 ||
      args[2] != '--sdk' ||
      (args[0] != 'kotlin_app' && args[0] != 'java_app')) {
    stderr.writeln('usage: dart run tool/make_fixture.dart '
        '<kotlin_app|java_app> <new-dir> --sdk <flutter-sdk-dir>');
    exit(64);
  }
  final name = args[0];
  final out = Directory(args[1]).absolute;
  final flutter = '${Directory(args[3]).absolute.path}/bin/flutter'
      '${Platform.isWindows ? '.bat' : ''}';
  final overlay = Directory('examples/project_fixtures/$name').absolute;
  if (!overlay.existsSync()) _fail('${overlay.path} not found (repo root?).');
  if (out.existsSync()) _fail('${out.path} already exists.');

  final java = name == 'java_app';
  await _run(flutter, [
    'create',
    '--no-pub',
    '--platforms=android',
    '--android-language',
    java ? 'java' : 'kotlin',
    '--org',
    _org,
    '--project-name',
    name,
    out.path,
  ]);

  // The template's test refers to the template's app.
  final tests = Directory('${out.path}/test');
  if (tests.existsSync()) tests.deleteSync(recursive: true);

  _copy('${overlay.path}/pubspec.yaml', '${out.path}/pubspec.yaml');
  _copy('${overlay.path}/lib/main.dart', '${out.path}/lib/main.dart');

  if (java) {
    _stripKotlin('${out.path}/android/app');
  } else {
    final main = '${out.path}/android/app/src/main';
    _copy('${overlay.path}/android/MainActivity.kt',
        '$main/kotlin/com/example/fixture/$name/MainActivity.kt');
    for (final entity
        in Directory('${overlay.path}/android/res').listSync(recursive: true)) {
      if (entity is! File) continue;
      final relative = entity.path.substring('${overlay.path}/android/'.length);
      _copy(entity.path, '$main/$relative');
    }

    final kts = File('${out.path}/android/app/build.gradle.kts');
    final gradle =
        kts.existsSync() ? kts : File('${out.path}/android/app/build.gradle');
    final snippet = kts.existsSync() ? 'flavors.gradle.kts' : 'flavors.gradle';
    gradle.writeAsStringSync(
      File('${overlay.path}/android/$snippet').readAsStringSync(),
      mode: FileMode.append,
    );

    // A redirect-scheme intent filter that uses the flavors' placeholder.
    final manifest = File('$main/AndroidManifest.xml');
    final text = manifest.readAsStringSync();
    if (!text.contains('</activity>')) _fail('no </activity> in the manifest');
    manifest.writeAsStringSync(text.replaceFirst(
      '</activity>',
      '''
    <intent-filter>
                <action android:name="android.intent.action.VIEW" />
                <category android:name="android.intent.category.DEFAULT" />
                <category android:name="android.intent.category.BROWSABLE" />
                <data android:scheme="\${appAuthRedirectScheme}" />
            </intent-filter>
        </activity>''',
    ));
  }

  final javaHome = Platform.environment['PERCH_JAVA_HOME'];
  if (javaHome != null && javaHome.isNotEmpty) {
    File('${out.path}/android/gradle.properties').writeAsStringSync(
      '\norg.gradle.java.home=${javaHome.replaceAll(r'\', '/')}\n',
      mode: FileMode.append,
    );
  }

  await _run(flutter, ['pub', 'get'], workingDirectory: out.path);
  stdout.writeln('Created $name in ${out.path}');
}

/// Makes the app module genuinely Java-only. Even with
/// `--android-language java`, the template applies Kotlin there: Flutter 3.10
/// has `apply plugin: 'kotlin-android'` (Groovy), 3.50 a `kotlin { }` block
/// (KTS). Fails if anything of Kotlin is left, so a template change is
/// noticed.
void _stripKotlin(String appDir) {
  final kts = File('$appDir/build.gradle.kts');
  final gradle = kts.existsSync() ? kts : File('$appDir/build.gradle');
  var text = gradle.readAsStringSync().replaceAll('\r\n', '\n');
  // `apply plugin: 'kotlin-android'`, or `id("...kotlin...")` in plugins {}.
  text = text.replaceAll(
    RegExp(
      r'''^[ \t]*(?:apply plugin:|id[ (])[ \t]*['"][^'"\n]*kotlin[^'"\n]*['"].*\n''',
      multiLine: true,
    ),
    '',
  );
  // Top-level or android-level `kotlin { }` / `kotlinOptions { }`: the block
  // ends at the closing brace with the opening line's indentation.
  text = text.replaceAll(
    RegExp(
      r'^([ \t]*)(?:kotlin|kotlinOptions)[ \t]*\{[ \t]*\n(?:.*\n)*?\1\}[ \t]*\n',
      multiLine: true,
    ),
    '',
  );
  gradle.writeAsStringSync(text);

  final code = text.replaceAll(RegExp(r'//.*'), '');
  final left = RegExp(r'kotlin', caseSensitive: false).hasMatch(code);
  final sources = Directory('$appDir/src')
      .listSync(recursive: true)
      .any((e) => e is File && e.path.endsWith('.kt'));
  if (left || sources) {
    _fail('java_app still has Kotlin in ${gradle.path} or its sources.');
  }
}

void _copy(String from, String to) {
  File(to).parent.createSync(recursive: true);
  File(from).copySync(to);
}

Future<void> _run(
  String executable,
  List<String> arguments, {
  String? workingDirectory,
}) async {
  final process = await Process.start(
    executable,
    arguments,
    workingDirectory: workingDirectory,
    mode: ProcessStartMode.inheritStdio,
    runInShell: Platform.isWindows,
  );
  final code = await process.exitCode;
  if (code != 0) _fail('$executable ${arguments.first} exited $code');
}

Never _fail(String message) {
  stderr.writeln('error: $message');
  exit(1);
}
