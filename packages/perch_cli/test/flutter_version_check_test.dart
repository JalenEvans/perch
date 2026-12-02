import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart';

/// The SDK version ends up in the APK's versionName and must round-trip
/// through `parseShellBuildId`, so it has to look like
/// `^\d+\.\d+\.\d+(-[0-9A-Za-z.]+)*(\+hotfix\.\d+\.pre-\d+)?$`.
///
/// The shapes come from flutter_tools' `GitTagVersion.frameworkVersionFor`
/// (version.dart in the 3.50.0 SDK on disk):
/// - a stable tag, `3.50.0`, and a beta tag, `3.38.0-0.2.pre`;
/// - past a beta tag (dev/master): `3.39.0-1.0.pre-123`, which has a SECOND
///   hyphen before the commit count;
/// - past a stable tag: `3.38.2-0.0.pre-7`;
/// - past a hotfix (an unexpected state): `3.38.1+hotfix.2.pre-5`.
const List<String> validVersions = <String>[
  '3.10.6',
  '3.50.0',
  '10.0.0',
  '3.32.0-0.1.pre',
  '3.50.0-beta.1',
  '3.50.0-dev',
  '3.50.0-A.b.9',
  // Real Flutter shapes.
  '3.38.0-0.2.pre',
  '3.39.0-1.0.pre',
  '3.39.0-1.0.pre-123',
  '3.41.0-1.0.pre-12345',
  '3.38.2-0.0.pre-7',
  '3.39.0-1.0.pre.123',
  '3.38.1+hotfix.2.pre-5',
  // Hyphen-separated suffix segments in general.
  '3.50.0-beta-1',
];

const List<String> invalidVersions = <String>[
  '3.50',
  '3',
  '3.50.0.1',
  'v3.50.0',
  '3.50.0+build',
  '3.50.0-',
  '3.50.0-beta_1',
  '3.50.0 beta',
  '3.50.0\nx',
  '../3.50.0',
  '3.50.0/../x',
  'x.y.z',
  '-3.50.0',
  '3.-1.0',
  '3.50.0-ß',
  '3.50.0-perch-abc/def',
  // Malformed variants of the real shapes.
  '3.39.0-1.0.pre-',
  '3.39.0--1',
  '3.39.0-1.0.pre--123',
  '3.39.0-1.0.pre-12 3',
  '3.38.1+hotfix',
  '3.38.1+hotfix.2',
  '3.38.1+hotfix.2.pre',
  '3.38.1+hotfix.x.pre-5',
  '3.38.1+hotfix.2.pre-5+x',
  '3.38.1+hotfix.2.pre-5-extra',
  '3.38.1+other.2.pre-5',
];

Future<ShellRig> rigWithVersion(String version) async {
  final rig = await ShellRig.create(sdk: sdk3106);
  File('${rig.sdkRoot}/version').writeAsStringSync(version);
  return rig;
}

Future<Directory> bundle() async {
  final dir = await Directory.systemTemp.createTemp('perch_bundle_version_');
  addTearDown(() => dir.delete(recursive: true));
  File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
  return dir;
}

void main() {
  group('shell build checks the Flutter version', () {
    for (final version in invalidVersions) {
      test('refuses "${version.replaceAll('\n', r'\n')}" before doing anything',
          () async {
        final rig = await rigWithVersion(version);

        expect(await rig.go(<String>['shell', 'build']), 1);
        expect(rig.err.toString(), isNotEmpty);
        expect(rig.err.toString().toLowerCase(), contains('version'));
        expect(rig.err.toString(), contains(version.split('\n').first));
        expect(rig.builds, isEmpty);
        expect(rig.calls, isEmpty);
        expect(Directory(rig.cacheRoot).existsSync(), isFalse);
        expect(rig.out.toString(), isEmpty);
      });
    }

    for (final version in validVersions) {
      test('accepts "$version" and names the build after it', () async {
        final rig = await rigWithVersion(version);

        expect(
            await rig.go(<String>['shell', 'build', '--java-home', '/jdk']), 0);
        final name = '$version-perch-${rig.sdk.rev12}-t$buildKey8';
        expect(rig.builds.last.arguments, contains('--build-name=$name'));
        expect(parseShellBuildId(name)?.flutterVersion, version);
      });
    }

    test('a version read from flutter.version.json is checked too', () async {
      final rig = await ShellRig.create();
      File('${rig.sdkRoot}/bin/cache/flutter.version.json').writeAsStringSync(
        '{"frameworkVersion":"3.50.0+local","engineRevision":'
        '"371f77202a738dff57a8b3bff75bca55c090aee"}',
      );

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.err.toString(), contains('3.50.0+local'));
      expect(rig.builds, isEmpty);
      expect(Directory(rig.cacheRoot).existsSync(), isFalse);
    });

    test('a cache hit does not skip the check', () async {
      final rig = await rigWithVersion('3.50.0+local');
      rig.putApk();

      expect(await rig.go(<String>['shell', 'build']), 1);
      expect(rig.outLines, isEmpty);
    });
  });

  group('install checks the Flutter version', () {
    for (final version in invalidVersions) {
      test('refuses "${version.replaceAll('\n', r'\n')}" before any adb call',
          () async {
        final rig = await rigWithVersion(version);
        final dir = await bundle();

        expect(await rig.go(<String>['android', 'install', dir.path]), 1);
        expect(rig.err.toString(), isNotEmpty);
        expect(rig.err.toString().toLowerCase(), contains('version'));
        expect(rig.err.toString(), contains(version.split('\n').first));
        expect(rig.calls, isEmpty, reason: 'no dumpsys, no push');
        expect(rig.builds, isEmpty);
        expect(Directory(rig.cacheRoot).existsSync(), isFalse);
      });
    }

    for (final version in <String>[
      '3.32.0-0.1.pre',
      '3.50.0-beta.1',
      '3.38.0-0.2.pre',
      '3.39.0-1.0.pre-123',
      '3.38.2-0.0.pre-7',
      '3.38.1+hotfix.2.pre-5',
    ]) {
      test('"$version" round-trips: a shell built for it matches', () async {
        final name = '$version-perch-cdbeda788a29-t$buildKey8';
        final dump = fixture('dumpsys/installed.txt')
            .replaceFirst('versionName=0.1.0', 'versionName=$name');
        final rig = await ShellRig.create(
          sdk: sdk3106,
          handler: (call) =>
              call.arguments.contains('dumpsys') ? ok(dump) : null,
        );
        File('${rig.sdkRoot}/version').writeAsStringSync(version);
        final dir = await bundle();

        expect(await rig.go(<String>['android', 'install', dir.path]), 0);
        expect(rig.builds, isEmpty, reason: 'matched: no rebuild');
        expect(
          rig.runnerArgs.any((a) => a.contains('install')),
          isFalse,
          reason: 'matched: no adb install',
        );
      });
    }
  });

  group('every accepted Flutter version round-trips through parseShellBuildId',
      () {
    for (final version in validVersions) {
      test('"$version"', () {
        final name = '$version-perch-371f77202a73-t$buildKey8';
        final id = parseShellBuildId(name);
        expect(id, isNotNull);
        expect(id!.flutterVersion, version);
        expect(id.engineRev12, '371f77202a73');
        expect(id.templateHash, buildKey8);
      });
    }
  });
}
