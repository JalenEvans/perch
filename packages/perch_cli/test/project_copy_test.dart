import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// `isExcludedFromProjectCopy(relativePath)` takes a path relative to the
/// project root with `/` separators (an optional trailing `/` is ignored) and
/// is true when the entry, or any ancestor directory, is excluded from the
/// copy of the project into the cache.
///
/// Anchored (top level only): /build, /.dart_tool, /.git, /ios, /macos,
/// /linux, /windows, /web, /android/build, /android/app/build,
/// /android/local.properties. Anywhere in the tree: .gradle/ and .idea/.
/// (`.git`, `android/build` and `android/app/build` go beyond the spike's
/// rsync list: they are build outputs and history, never sources.)
void main() {
  group('isExcludedFromProjectCopy', () {
    const excluded = <String>[
      'build',
      'build/',
      'build/app/outputs/flutter-apk/app-debug.apk',
      '.dart_tool',
      '.dart_tool/package_config.json',
      '.git',
      '.git/objects/ab/cdef',
      'ios',
      'ios/Runner/AppDelegate.swift',
      'macos',
      'macos/Runner.xcodeproj/project.pbxproj',
      'linux',
      'linux/CMakeLists.txt',
      'windows',
      'windows/runner/main.cpp',
      'web',
      'web/index.html',
      'android/.gradle',
      'android/.gradle/8.5/checksums/checksums.lock',
      '.gradle',
      '.gradle/caches/x',
      'some/nested/.gradle/x',
      'plugins/foo/android/.gradle/buildOutputCleanup/cache.properties',
      '.idea',
      '.idea/workspace.xml',
      'lib/.idea/x',
      'android/.idea/gradle.xml',
      'android/local.properties',
      'android/build',
      'android/build/reports/x.html',
      'android/app/build',
      'android/app/build/outputs/apk/debug/app-debug.apk',
      // Native tool caches and IDE files shared with the native fingerprint.
      'android/.kotlin/sessions/1.salive',
      'android/app/.kotlin/errors/x.log',
      'android/.cxx/Debug/abc/build.ninja',
      'android/app/.cxx/Debug/abc/build.ninja',
      'android/captures/x.hprof',
      'android/app/debug/x86/libapp.so',
      'android/app/profile/arm64/libapp.so',
      'android/app/release/arm64/libapp.so',
      'perch_app.iml',
      'android/perch_app_android.iml',
      'lib/x.iml',
    ];
    for (final path in excluded) {
      test('"$path" is excluded', () {
        expect(isExcludedFromProjectCopy(path), isTrue);
      });
    }

    const included = <String>[
      '',
      'pubspec.yaml',
      'pubspec.lock',
      '.flutter-plugins-dependencies',
      'analysis_options.yaml',
      'lib/main.dart',
      // A source dir that merely shares a name with an excluded top-level dir.
      'lib/build/generated.dart',
      'lib/ios/platform.dart',
      'lib/web/widget.dart',
      'lib/linux/x.dart',
      'assets/web/index.html',
      'assets/ios/icon.png',
      'test/windows/x_test.dart',
      'foo/.dart_tool/x',
      'foo/.git/x',
      'foo/build/x',
      'foo/macos/x',
      // Names that start like an excluded one.
      'build.yaml',
      'build_runner.dart',
      'buildx/y',
      'web.dart',
      'ios_app/x',
      '.dart_tool_extra/x',
      '.gradlew',
      '.idea_backup/x',
      '.gitignore',
      '.github/workflows/x.yml',
      // Android sources and files that must be copied.
      'android/app/src/main/AndroidManifest.xml',
      'android/app/src/debug/AndroidManifest.xml',
      'android/app/build.gradle',
      'android/app/build.gradle.kts',
      'android/build.gradle.kts',
      'android/settings.gradle.kts',
      'android/gradle.properties',
      'android/gradle/wrapper/gradle-wrapper.properties',
      'android/gradlew',
      // Only /android/local.properties is excluded.
      'android/app/local.properties',
      'local.properties',
      'android/app/src/main/kotlin/com/example/build/Foo.kt',
      'android/app/src/main/res/values/colors.xml',
      'android/key.properties',
      // Source sets are not output dirs.
      'android/app/src/debug/AndroidManifest.xml',
      'android/app/src/release/AndroidManifest.xml',
      'android/app/src/main/kotlin/com/example/debug/Bar.kt',
      'android/app/debug.keystore',
      'lib/x.imlx',
      'lib/iml',
    ];
    for (final path in included) {
      test('"$path" is copied', () {
        expect(isExcludedFromProjectCopy(path), isFalse);
      });
    }

    test('a trailing slash does not change the answer', () {
      for (final path in <String>['build', 'lib/build', 'android/.gradle']) {
        expect(
          isExcludedFromProjectCopy('$path/'),
          isExcludedFromProjectCopy(path),
          reason: path,
        );
      }
    });
  });
}
