import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// Manifest entries the generic shell cannot honor: a mirrored entry
/// (`<application><meta-data>`, `<queries>` children, `<uses-permission>`,
/// `<uses-feature>`) with an attribute value that starts with `@` (but is not
/// `@android:`) or contains `${` refers to a project resource or a manifest
/// placeholder that the shell does not have.
///
/// - auto: such a project needs the project shell (`ShellReason.
///   manifestResources`);
/// - `--shell generic`: the entry is skipped in `mergeProjectManifest` and
///   `manifestAdditions`, and the build warns on `err`, once per entry:
///   `Skipping <meta-data android:name="NAME">: references a project
///   resource/placeholder`.
const String androidNs = 'http://schemas.android.com/apk/res/android';

const String mapsResource = '<meta-data '
    'android:name="com.google.android.geo.API_KEY" '
    'android:value="@string/maps_key"/>';
const String mapsPlaceholder = '<meta-data '
    'android:name="com.google.android.geo.API_KEY" '
    r'android:value="${MAPS_API_KEY}"/>';
const String fcmIcon = '<meta-data '
    'android:name="com.google.firebase.messaging.default_notification_icon" '
    'android:resource="@drawable/ic_notification"/>';
const String plainMeta = '<meta-data android:name="my.plain" '
    'android:value="literal"/>';

String manifestWith(String applicationChildren, {String top = ''}) =>
    '<manifest xmlns:android="$androidNs">\n$top'
    '<application>\n$applicationChildren</application>\n</manifest>\n';

String shell() => fixtureText('manifests/shell.AndroidManifest.xml');

String merge(String project) =>
    mergeProjectManifest(shellManifest: shell(), projectManifest: project);

List<String?> applicationMetaNames(String manifest) =>
    XmlDocument.parse(manifest)
        .findAllElements('application')
        .expand((a) => a.childElements)
        .where((e) => e.name.local == 'meta-data')
        .map((e) => e.getAttribute('android:name'))
        .toList();

final List<String> resourceEntries = <String>[
  mapsResource,
  mapsPlaceholder,
  fcmIcon,
];

void main() {
  group('chooseShell: manifestResources', () {
    Directory projectWith(ProjectSpec spec) => makeProject(spec);

    for (final entry in <String, String>{
      'a Google Maps key from a string resource': mapsResource,
      'a Google Maps key from a placeholder': mapsPlaceholder,
      'the FCM default notification icon': fcmIcon,
    }.entries) {
      test('${entry.key} needs the project shell', () {
        final project = projectWith(
          ProjectSpec(applicationExtras: entry.value),
        );
        final choice = chooseShell(project.path);
        expect(choice.kind, ShellKind.project);
        expect(choice.reasons, <ShellReason>[ShellReason.manifestResources]);
      });
    }

    for (final extras in <String>[
      '<uses-permission android:name="\${applicationId}.permission.C2D_MESSAGE"/>',
      '<uses-feature android:name="@string/feature_name"/>',
      '<uses-permission android:name="@string/permission_name"/>',
    ]) {
      test('top-level entry $extras', () {
        final project =
            projectWith(ProjectSpec(manifestExtras: '$extras\n    '));
        expect(chooseShell(project.path).kind, ShellKind.project);
        expect(
          chooseShell(project.path).reasons,
          <ShellReason>[ShellReason.manifestResources],
        );
      });
    }

    test('a queries child with a placeholder', () {
      final project = projectWith(
        const ProjectSpec(
          manifestExtras: '<queries><package android:name="\${pkg}"/></queries>'
              '\n    ',
        ),
      );
      expect(chooseShell(project.path).kind, ShellKind.project);
    });

    group('values that are fine for the generic shell', () {
      final fine = <String, String>{
        'a framework resource':
            '<meta-data android:name="x" android:resource="@android:color/white"/>',
        'a literal value': plainMeta,
        'an @ that does not start the value':
            '<meta-data android:name="x" android:value="me@example.com"/>',
        'a dollar without a brace':
            '<meta-data android:name="x" android:value="costs \$5"/>',
        'a plain boolean': '<meta-data android:name="x" android:value="true"/>',
      };
      fine.forEach((label, entry) {
        test(label, () {
          final project = projectWith(ProjectSpec(applicationExtras: entry));
          expect(chooseShell(project.path).kind, ShellKind.generic);
        });
      });

      test('resources on elements that are not mirrored do not count', () {
        // The stock manifest already has @mipmap, @style and ${applicationName}
        // on <application> and <activity>.
        final project = projectWith(const ProjectSpec());
        expect(chooseShell(project.path).kind, ShellKind.generic);
      });

      test('an activity theme and an application label resource', () {
        final project = projectWith(
          const ProjectSpec(
            extraFiles: <String, String>{
              'android/app/src/main/AndroidManifest.xml':
                  '<manifest xmlns:android="$androidNs">'
                      '<application android:label="@string/app_name" '
                      'android:icon="@mipmap/ic" android:name="\${applicationName}">'
                      '<activity android:name=".MainActivity" '
                      'android:theme="@style/LaunchTheme"/>'
                      '</application></manifest>',
            },
          ),
        );
        expect(chooseShell(project.path).kind, ShellKind.generic);
      });
    });

    test('a resource reference in an XML comment does not count', () {
      final project = projectWith(
        const ProjectSpec(
          applicationExtras:
              '<!-- <meta-data android:name="k" android:value="@string/x"/> -->',
        ),
      );
      expect(chooseShell(project.path).kind, ShellKind.generic);
    });

    test('--shell generic overrides', () {
      final project = projectWith(ProjectSpec(applicationExtras: mapsResource));
      final choice = chooseShell(
        project.path,
        preference: ShellPreference.generic,
      );
      expect(choice.kind, ShellKind.generic);
      expect(choice.reasons, <ShellReason>[ShellReason.forcedGeneric]);
    });

    test('it accumulates with the other reasons', () {
      final project = projectWith(
        ProjectSpec(helper: true, applicationExtras: mapsResource),
      );
      expect(
        chooseShell(project.path).reasons,
        unorderedEquals(<ShellReason>[
          ShellReason.nativeSources,
          ShellReason.manifestResources,
        ]),
      );
    });
  });

  group('mergeProjectManifest and manifestAdditions skip them', () {
    test('the three fixtures are not merged', () {
      final project = manifestWith(
        '$mapsResource\n$mapsPlaceholder\n$fcmIcon\n$plainMeta\n',
      );
      final names = applicationMetaNames(merge(project));
      expect(names, contains('my.plain'));
      expect(names, isNot(contains('com.google.android.geo.API_KEY')));
      expect(
        names,
        isNot(contains(
          'com.google.firebase.messaging.default_notification_icon',
        )),
      );
    });

    test('the merge equals the merge without them', () {
      final withResources = manifestWith(
        '$mapsResource\n$fcmIcon\n$plainMeta\n',
      );
      final without = manifestWith('$plainMeta\n');
      expect(merge(withResources), merge(without));
    });

    test('only skipped entries: the shell manifest comes back unchanged', () {
      final project =
          manifestWith('$mapsResource\n$mapsPlaceholder\n$fcmIcon\n');
      expect(merge(project), shell());
    });

    test('manifestAdditions leaves them out', () {
      final withResources =
          manifestWith('$mapsResource\n$fcmIcon\n$plainMeta\n');
      final without = manifestWith('$plainMeta\n');
      expect(manifestAdditions(withResources), manifestAdditions(without));
      expect(
        manifestAdditions(manifestWith('$mapsResource\n$fcmIcon\n')),
        manifestAdditions(manifestWith('')),
      );
    });

    test('a permission with a placeholder is skipped, a plain one kept', () {
      final project = manifestWith(
        '',
        top:
            '<uses-permission android:name="\${applicationId}.permission.X"/>\n'
            '<uses-permission android:name="android.permission.CAMERA"/>\n',
      );
      final out = XmlDocument.parse(merge(project));
      final names = out
          .findAllElements('uses-permission')
          .map((e) => e.getAttribute('android:name'))
          .toList();
      expect(names, <String?>['android.permission.CAMERA']);
    });

    test('a uses-feature that names a resource is skipped', () {
      final project = manifestWith(
        '',
        top: '<uses-feature android:name="@string/feature"/>\n'
            '<uses-feature android:name="android.hardware.camera"/>\n',
      );
      final out = XmlDocument.parse(merge(project));
      final names = out
          .findAllElements('uses-feature')
          .map((e) => e.getAttribute('android:name'))
          .toList();
      expect(names, <String?>['android.hardware.camera']);
    });

    test('queries children are judged one by one', () {
      final project = manifestWith(
        '',
        top: '<queries>\n'
            '  <package android:name="com.example.ok"/>\n'
            '  <package android:name="\${pkg}"/>\n'
            '</queries>\n',
      );
      final out = XmlDocument.parse(merge(project));
      final packages = out
          .findAllElements('package')
          .map((e) => e.getAttribute('android:name'))
          .toList();
      expect(packages, <String?>['com.example.ok']);
    });

    test('@android: framework references are kept', () {
      final project = manifestWith(
        '<meta-data android:name="fw" '
        'android:resource="@android:color/white"/>\n',
      );
      expect(applicationMetaNames(merge(project)), contains('fw'));
    });

    test('is idempotent', () {
      final project = manifestWith('$mapsResource\n$plainMeta\n');
      final once = merge(project);
      expect(
        mergeProjectManifest(shellManifest: once, projectManifest: project),
        once,
      );
    });
  });

  group('perch shell build --shell generic', () {
    String key(ShellRig rig, Directory project) {
      final plain = File(
        '${project.path}/android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      return shellBuildKey(
        shellTemplate,
        manifestAdditions: manifestAdditions(plain),
      );
    }

    test('skips the entries and warns once per entry, naming each', () async {
      final project = makeProject(
        ProjectSpec(
          applicationExtras: '$mapsResource\n$fcmIcon\n$plainMeta',
        ),
      );
      final rig = await ShellRig.create();
      rig.buildKey = key(rig, project);

      final code = await rig.goProject(
        <String>['shell', 'build', '--shell', 'generic'],
        projectDir: project.path,
      );
      expect(code, 0);

      final merged = rig.atBuild[rig.manifestPath]!;
      expect(applicationMetaNames(merged), contains('my.plain'));
      expect(applicationMetaNames(merged),
          isNot(contains('com.google.android.geo.API_KEY')));

      final lines = rig.err
          .toString()
          .split('\n')
          .where((l) => l.contains('Skipping'))
          .toList();
      expect(lines, hasLength(2));
      expect(
        lines,
        contains(
          'Skipping <meta-data android:name="com.google.android.geo.API_KEY">'
          ': references a project resource/placeholder',
        ),
      );
      expect(
        lines,
        contains(
          'Skipping <meta-data android:name="com.google.firebase.messaging.'
          'default_notification_icon">: references a project '
          'resource/placeholder',
        ),
      );
    });

    test('a placeholder entry warns the same way', () async {
      final project = makeProject(
        ProjectSpec(applicationExtras: '$mapsPlaceholder\n$plainMeta'),
      );
      final rig = await ShellRig.create();
      rig.buildKey = key(rig, project);

      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'generic'],
          projectDir: project.path,
        ),
        0,
      );
      expect(
        rig.err.toString(),
        contains(
          'Skipping <meta-data android:name="com.google.android.geo.API_KEY">'
          ': references a project resource/placeholder',
        ),
      );
    });

    test('a permission with a placeholder is named too', () async {
      final project = makeProject(
        const ProjectSpec(
          manifestExtras:
              '<uses-permission android:name="\${applicationId}.permission.X"/>'
              '\n    ',
        ),
      );
      final rig = await ShellRig.create();

      await rig.goProject(
        <String>['shell', 'build', '--shell', 'generic'],
        projectDir: project.path,
      );
      expect(
        rig.err.toString(),
        contains(
          'Skipping <uses-permission android:name="\${applicationId}.permission.X">',
        ),
      );
    });

    test('the key is the one of the project without those entries', () async {
      final withEntries = makeProject(
        ProjectSpec(applicationExtras: '$mapsResource\n$plainMeta'),
      );
      final withoutEntries = makeProject(
        const ProjectSpec(applicationExtras: plainMeta),
      );
      final rigA = await ShellRig.create();
      final rigB = await ShellRig.create();
      rigA.buildKey = key(rigA, withoutEntries);
      rigB.buildKey = key(rigB, withoutEntries);

      for (final entry in <(ShellRig, Directory)>[
        (rigA, withEntries),
        (rigB, withoutEntries),
      ]) {
        expect(
          await entry.$1.goProject(
            <String>['shell', 'build', '--shell', 'generic'],
            projectDir: entry.$2.path,
          ),
          0,
        );
      }
      expect(rigA.builds.first.arguments.last.split('/').last, 'perch_shell');
    });

    test('a stock manifest: no warning at all', () async {
      final project = makeProject();
      final rig = await ShellRig.create();

      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'generic'],
          projectDir: project.path,
        ),
        0,
      );
      expect(rig.err.toString(), isNot(contains('Skipping')));
    });
  });

  group('perch shell build in auto and project mode', () {
    test('auto builds the project shell for a Maps key resource', () async {
      final project = makeProject(
        ProjectSpec(applicationExtras: mapsResource),
      );
      final rig = await ShellRig.create();

      expect(
        await rig.goProject(
          <String>['shell', 'build'],
          projectDir: project.path,
        ),
        0,
      );
      expect(Directory(projectCache(rig, project)).existsSync(), isTrue);
      expect(rig.builds.any((c) => c.arguments.first == 'create'), isFalse);
      expect(rig.err.toString(), isNot(contains('Skipping')));
    });

    test('the project copy keeps the manifest entries as they are', () async {
      final project = makeProject(
        ProjectSpec(applicationExtras: '$mapsResource\n$fcmIcon'),
      );
      final rig = await ShellRig.create();
      final original = File(
        '${project.path}/android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();

      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
        ),
        0,
      );
      final copy = File(
        '${copyDirOf(rig, project)}/android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      expect(copy, original);
    });
  });
}
