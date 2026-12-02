import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

/// The real wrapper template with `{{gradleVersion}}` filled in the way
/// `flutter create` does it (the SDK's `templateDefaultGradleVersion`).
String wrapper(String sdk, String gradleVersion) =>
    File('test/fixtures/templates/$sdk/gradle-wrapper.properties.tmpl')
        .readAsStringSync()
        .replaceAll('{{gradleVersion}}', gradleVersion);

String url(String distribution) => 'distributionBase=GRADLE_USER_HOME\n'
    'distributionPath=wrapper/dists\n'
    'zipStoreBase=GRADLE_USER_HOME\n'
    'zipStorePath=wrapper/dists\n'
    'distributionUrl=$distribution\n';

/// `parseGradleVersion(properties)` is the Gradle version in the first active
/// `distributionUrl` (`...gradle-<version>-(all|bin).zip`), or null.
/// `gradleWrapperNeedsJdk17(properties)` is true below Gradle 8.4, false from
/// 8.4 on, and null when the version is unknown (or the file is null).
void main() {
  group('parseGradleVersion', () {
    test('the real 3.10.6 wrapper (Gradle 7.5)', () {
      expect(parseGradleVersion(wrapper('3.10.6', '7.5')), '7.5');
    });

    test('the real 3.29.3 wrapper (Gradle 8.10.2)', () {
      expect(parseGradleVersion(wrapper('3.29.3', '8.10.2')), '8.10.2');
    });

    test('the real 3.50.0 wrapper (Gradle 9.5.0)', () {
      expect(parseGradleVersion(wrapper('3.50.0', '9.5.0')), '9.5.0');
    });

    final cases = <String, String>{
      r'https\://services.gradle.org/distributions/gradle-7.6.3-all.zip':
          '7.6.3',
      r'https\://services.gradle.org/distributions/gradle-8.3-bin.zip': '8.3',
      'https://services.gradle.org/distributions/gradle-8.4-all.zip': '8.4',
      r'https\://services.gradle.org/distributions/gradle-8.4-rc-1-bin.zip':
          '8.4-rc-1',
      r'https\://services.gradle.org/distributions-snapshots/'
          'gradle-8.5-20230809000000+0000-bin.zip': '8.5-20230809000000+0000',
      r'https\://mirror.example.com/gradle/gradle-7.6.3-all.zip': '7.6.3',
      r'file\:///opt/gradle/gradle-8.0.2-bin.zip': '8.0.2',
      'gradle-6.9.4-all.zip': '6.9.4',
    };
    cases.forEach((distribution, version) {
      test('$distribution -> $version', () {
        expect(parseGradleVersion(url(distribution)), version);
      });
    });

    test('surrounding whitespace and CRLF line endings', () {
      const text = 'distributionBase=GRADLE_USER_HOME\r\n'
          r'distributionUrl = https\://services.gradle.org/distributions/'
          'gradle-8.3-all.zip  \r\n';
      expect(parseGradleVersion(text), '8.3');
    });

    test('a commented-out distributionUrl is ignored', () {
      final text = '#distributionUrl=https\\://x/gradle-6.0-all.zip\n'
          '${url(r'https\://services.gradle.org/distributions/gradle-8.3-all.zip')}';
      expect(parseGradleVersion(text), '8.3');
    });

    test('with two active lines the first wins', () {
      final first = url(r'https\://x/gradle-7.5-all.zip');
      final text = '$first'
          r'distributionUrl=https\://x/gradle-8.9-all.zip'
          '\n';
      expect(parseGradleVersion(text), '7.5');
    });

    for (final bad in <String>[
      '',
      'distributionBase=GRADLE_USER_HOME\n',
      'distributionUrl=\n',
      r'distributionUrl=https\://example.com/not-gradle.zip' '\n',
      r'distributionUrl=https\://example.com/gradle-all.zip' '\n',
      r'distributionUrl=https\://example.com/gradle-x.y-all.zip' '\n',
      '#distributionUrl=https://services.gradle.org/gradle-8.3-all.zip\n',
    ]) {
      test('null for "${bad.replaceAll('\n', r'\n')}"', () {
        expect(parseGradleVersion(bad), isNull);
      });
    }
  });

  group('gradleWrapperNeedsJdk17', () {
    test('real 3.10.6 wrapper: Gradle 7.5 needs JDK 17', () {
      expect(gradleWrapperNeedsJdk17(wrapper('3.10.6', '7.5')), isTrue);
    });

    test('real 3.29.3 wrapper: Gradle 8.10.2 does not', () {
      expect(gradleWrapperNeedsJdk17(wrapper('3.29.3', '8.10.2')), isFalse);
    });

    test('real 3.50.0 wrapper: Gradle 9.5.0 does not', () {
      expect(gradleWrapperNeedsJdk17(wrapper('3.50.0', '9.5.0')), isFalse);
    });

    final table = <String, bool>{
      '6.9.4': true,
      '7.0': true,
      '7.6.3': true,
      '8.0': true,
      '8.0.2': true,
      '8.3': true,
      '8.3.9': true,
      '8.4': false,
      '8.4.1': false,
      '8.5': false,
      '8.10.2': false,
      '9.0': false,
      '10.0': false,
    };
    table.forEach((version, needs) {
      for (final kind in <String>['all', 'bin']) {
        test('Gradle $version ($kind) -> $needs', () {
          final text = url('https\\://services.gradle.org/distributions/'
              'gradle-$version-$kind.zip');
          expect(gradleWrapperNeedsJdk17(text), needs);
        });
      }
    });

    test('a release candidate counts by its numeric version', () {
      expect(
        gradleWrapperNeedsJdk17(url(r'https\://x/gradle-8.4-rc-1-bin.zip')),
        isFalse,
      );
      expect(
        gradleWrapperNeedsJdk17(url(r'https\://x/gradle-8.3-rc-1-bin.zip')),
        isTrue,
      );
    });

    test('a snapshot of 8.5 does not need it', () {
      expect(
        gradleWrapperNeedsJdk17(
          url(r'https\://x/gradle-8.5-20230809000000+0000-bin.zip'),
        ),
        isFalse,
      );
    });

    test('null when the file is missing', () {
      expect(gradleWrapperNeedsJdk17(null), isNull);
    });

    for (final bad in <String>[
      '',
      'nothing useful here\n',
      r'distributionUrl=https\://example.com/not-gradle.zip' '\n',
    ]) {
      test('null when the version is unknown: "${bad.replaceAll('\n', r'\n')}"',
          () {
        expect(gradleWrapperNeedsJdk17(bad), isNull);
      });
    }

    test('agrees with the SDK template rule for the same Gradle version', () {
      for (final version in <String>['7.5', '8.3', '8.4', '9.5.0']) {
        final fromWrapper = gradleWrapperNeedsJdk17(
          url('https\\://services.gradle.org/distributions/'
              'gradle-$version-all.zip'),
        );
        final fromTemplate = templateNeedsJdk17(
          "const String templateDefaultGradleVersion = '$version';\n",
        );
        expect(fromWrapper, fromTemplate, reason: version);
      }
    });
  });
}
