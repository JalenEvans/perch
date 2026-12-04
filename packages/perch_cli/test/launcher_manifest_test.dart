import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// The deep link `perch://connect?...` has to open the GENERIC shell, and to
/// reach it when it already runs. `patchLauncherIntent(String manifest)` (in
/// `lib/src/patch.dart`, exported by `perch_cli.dart` like `patchManifestLabel`)
/// edits the generated shell's AndroidManifest.xml:
///
/// - the `<activity>` whose `android:name` is `MainActivity` (`.MainActivity`
///   or any `<package>.MainActivity`; text inside XML comments is not an
///   activity) gets `android:launchMode="singleTask"` (replacing another
///   value, added when there is none) and `android:exported="true"` (added or
///   corrected: an activity with an intent-filter must be exported);
/// - and exactly one more `<intent-filter>`:
///   ```xml
///   <intent-filter>
///       <action android:name="android.intent.action.VIEW"/>
///       <category android:name="android.intent.category.DEFAULT"/>
///       <category android:name="android.intent.category.BROWSABLE"/>
///       <data android:scheme="perch" android:host="connect"/>
///   </intent-filter>
///   ```
///   (the MAIN/LAUNCHER filter stays as it is);
/// - everything else is untouched, the result is well-formed XML, and patching
///   twice is the same as patching once (an activity that already has a filter
///   with the `perch` scheme gets no second one);
/// - no `MainActivity` (or no text): `PatchException` whose `patch` is
///   `launcher`.
///
/// `perch shell build` applies it to the GENERIC shell (after the label patch
/// and the merge of the project's manifest additions); the project shell, which
/// is the project's own app, is built from a copy whose manifest is not
/// touched by it.
///
/// ACCESS_NETWORK_STATE (device acceptance: without it the shell's
/// `registerDefaultNetworkCallback` threw a SecurityException): a sibling
/// `String patchNetworkStatePermission(String manifest)` (same file, exported
/// like `patchLauncherIntent`) adds
/// `<uses-permission android:name="android.permission.ACCESS_NETWORK_STATE"/>`
/// as a direct child of `<manifest>` (before `<application>`); nothing else
/// changes; idempotent; not added again when the manifest (outside comments)
/// already has it, including a project manifest merged in before; a manifest
/// with no `<manifest>` element throws `PatchException` with patch `permission`.
/// `perch shell build` applies it to the GENERIC shell after the launcher
/// patch; the project shell is untouched. The checked-in shell manifest
/// (apps/perch_shell/android/app/src/main/AndroidManifest.xml) has it once.
///
/// Note for the implementer: the generic shell's output changes, so the
/// recipe version behind `kShellRecipeVersion` should be bumped, or shells
/// built before this change are reused without the deep link (the tests do
/// not pin that here: it would change every hash in the suite).
String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

class Sdk {
  const Sdk(this.version);
  final String version;
  String get manifest => fixture('templates/$version/AndroidManifest.xml.tmpl');
}

const List<TestSdk> buildSdks = <TestSdk>[sdk3106, sdk3500];
const List<Sdk> sdks = <Sdk>[Sdk('3.10.6'), Sdk('3.29.3'), Sdk('3.50.0')];

XmlElement activityOf(String manifest, [String suffix = 'MainActivity']) {
  final document = XmlDocument.parse(manifest);
  return document.findAllElements('activity').firstWhere((e) {
    final name = e.getAttribute('android:name') ?? '';
    return name == '.$suffix' || name.endsWith('.$suffix') || name == suffix;
  });
}

List<XmlElement> filtersOf(XmlElement activity) =>
    activity.findElements('intent-filter').toList();

Set<String> namesOf(XmlElement filter, String element) => filter
    .findElements(element)
    .map((e) => e.getAttribute('android:name')!)
    .toSet();

bool isPerchFilter(XmlElement filter) => filter
    .findElements('data')
    .any((d) => d.getAttribute('android:scheme') == 'perch');

List<XmlElement> perchFilters(String manifest) =>
    filtersOf(activityOf(manifest)).where(isPerchFilter).toList();

/// Every line of [before] except those in [changed] appears in [after], in
/// order: nothing else was rewritten or moved.
void expectOnlyAdditions(String before, String after,
    {List<String> changed = const <String>[]}) {
  final b = before.split('\n').where((l) => !changed.any(l.contains)).toList();
  final a = after.split('\n');
  var at = 0;
  for (final line in b) {
    final found = a.indexOf(line, at);
    expect(found, isNot(-1), reason: 'line lost or moved: "$line"');
    at = found + 1;
  }
}

const String netState = 'android.permission.ACCESS_NETWORK_STATE';

List<XmlElement> netPermissions(String manifest) => XmlDocument.parse(manifest)
    .rootElement
    .findElements('uses-permission')
    .where((e) => e.getAttribute('android:name') == netState)
    .toList();

Matcher get permissionError => throwsA(
      isA<PatchException>().having((e) => e.patch, 'patch', 'permission'),
    );

const String minimal = '<manifest>\n'
    '  <application android:label="x">\n'
    '    <activity android:name=".MainActivity">\n'
    '      <intent-filter>\n'
    '        <action android:name="android.intent.action.MAIN"/>\n'
    '        <category android:name="android.intent.category.LAUNCHER"/>\n'
    '      </intent-filter>\n'
    '    </activity>\n'
    '  </application>\n'
    '</manifest>\n';

Matcher get launcherError => throwsA(
      isA<PatchException>().having((e) => e.patch, 'patch', 'launcher'),
    );

void main() {
  group('patchLauncherIntent', () {
    for (final sdk in sdks) {
      group('real ${sdk.version} template', () {
        late String after;
        setUp(() => after = patchLauncherIntent(sdk.manifest));

        test('MainActivity is singleTask and exported', () {
          final activity = activityOf(after);
          expect(activity.getAttribute('android:launchMode'), 'singleTask');
          expect(activity.getAttribute('android:exported'), 'true');
        });

        test('has one VIEW filter for perch://connect', () {
          final filters = perchFilters(after);
          expect(filters, hasLength(1));
          final filter = filters.single;
          expect(namesOf(filter, 'action'),
              <String>{'android.intent.action.VIEW'});
          expect(
            namesOf(filter, 'category'),
            <String>{
              'android.intent.category.DEFAULT',
              'android.intent.category.BROWSABLE',
            },
          );
          final data = filter.findElements('data').single;
          expect(data.getAttribute('android:scheme'), 'perch');
          expect(data.getAttribute('android:host'), 'connect');
          for (final other in <String>[
            'android:port',
            'android:path',
            'android:pathPrefix',
            'android:pathPattern',
            'android:mimeType',
          ]) {
            expect(data.getAttribute(other), isNull, reason: other);
          }
        });

        test('the MAIN/LAUNCHER filter is still there, unchanged', () {
          final main = filtersOf(activityOf(after))
              .where((f) =>
                  namesOf(f, 'action').contains('android.intent.action.MAIN'))
              .toList();
          expect(main, hasLength(1));
          expect(namesOf(main.single, 'category'),
              <String>{'android.intent.category.LAUNCHER'});
          expect(filtersOf(activityOf(after)), hasLength(2));
        });

        test('nothing else changes', () {
          expectOnlyAdditions(
            sdk.manifest,
            after,
            changed: <String>['android:launchMode'],
          );
          final before = activityOf(sdk.manifest);
          final now = activityOf(after);
          for (final attribute in before.attributes) {
            if (attribute.name.qualified == 'android:launchMode') continue;
            expect(
              now.getAttribute(attribute.name.qualified),
              attribute.value,
              reason: attribute.name.qualified,
            );
          }
          if (sdk.manifest.contains('<queries>')) {
            expect(after, contains('<queries>'));
          }
          expect(after, contains('flutterEmbedding'));
        });

        test('is idempotent', () {
          expect(patchLauncherIntent(after), after);
        });

        test('works after the label patch, and the label patch after it', () {
          final a = patchLauncherIntent(patchManifestLabel(sdk.manifest));
          final b = patchManifestLabel(patchLauncherIntent(sdk.manifest));
          expect(a, b);
          expect(a, contains('android:label="Perch"'));
          expect(perchFilters(a), hasLength(1));
        });

        test('the result is well-formed XML', () {
          XmlDocument.parse(after);
        });

        test('the activity count and the other elements are the same', () {
          final before = XmlDocument.parse(sdk.manifest);
          final now = XmlDocument.parse(after);
          expect(now.findAllElements('activity').length,
              before.findAllElements('activity').length);
          expect(now.findAllElements('meta-data').length,
              before.findAllElements('meta-data').length);
          expect(now.findAllElements('application').length, 1);
        });
      });
    }

    test('singleTop is replaced, not duplicated', () {
      final text = minimal.replaceFirst(
        'android:name=".MainActivity"',
        'android:name=".MainActivity" android:launchMode="singleTop"',
      );
      final patched = patchLauncherIntent(text);
      expect('launchMode'.allMatches(patched), hasLength(1));
      expect(
          activityOf(patched).getAttribute('android:launchMode'), 'singleTask');
    });

    test('other launch modes are replaced too', () {
      for (final mode in <String>['standard', 'singleInstance', 'singleTask']) {
        final text = minimal.replaceFirst(
          'android:name=".MainActivity"',
          'android:launchMode="$mode"\n        android:name=".MainActivity"',
        );
        expect(
          activityOf(patchLauncherIntent(text))
              .getAttribute('android:launchMode'),
          'singleTask',
          reason: mode,
        );
      }
    });

    test('a missing launchMode is added', () {
      final patched = patchLauncherIntent(minimal);
      expect(
          activityOf(patched).getAttribute('android:launchMode'), 'singleTask');
    });

    test('exported is added when missing and corrected when false', () {
      expect(
        activityOf(patchLauncherIntent(minimal))
            .getAttribute('android:exported'),
        'true',
      );
      final off = minimal.replaceFirst(
        'android:name=".MainActivity"',
        'android:name=".MainActivity" android:exported="false"',
      );
      final patched = patchLauncherIntent(off);
      expect('exported'.allMatches(patched), hasLength(1));
      expect(activityOf(patched).getAttribute('android:exported'), 'true');
    });

    test('a fully qualified activity name is found', () {
      final text = minimal.replaceFirst(
          '.MainActivity', 'dev.perch.perch_shell.MainActivity');
      final patched = patchLauncherIntent(text);
      expect(perchFilters(patched), hasLength(1));
    });

    test('single-quoted attribute values are fine', () {
      final text = minimal.replaceFirst(
        'android:name=".MainActivity"',
        "android:name='.MainActivity' android:launchMode='singleTop'",
      );
      final patched = patchLauncherIntent(text);
      expect(
          activityOf(patched).getAttribute('android:launchMode'), 'singleTask');
      expect(perchFilters(patched), hasLength(1));
    });

    test('only MainActivity is patched when there are other activities', () {
      final text = minimal.replaceFirst(
        '  </application>',
        '    <activity android:name=".Other" android:launchMode="standard">\n'
            '      <intent-filter>\n'
            '        <action android:name="android.intent.action.SEND"/>\n'
            '      </intent-filter>\n'
            '    </activity>\n'
            '  </application>',
      );
      final patched = patchLauncherIntent(text);
      final other = activityOf(patched, 'Other');
      expect(other.getAttribute('android:launchMode'), 'standard');
      expect(filtersOf(other), hasLength(1));
      expect(perchFilters(patched), hasLength(1));
    });

    test('an activity named in a comment is not the activity', () {
      final text = minimal.replaceFirst(
        '    <activity android:name=".MainActivity">',
        '    <!-- <activity android:name=".MainActivity" android:launchMode="standard"> -->\n'
            '    <activity android:name=".MainActivity">',
      );
      final patched = patchLauncherIntent(text);
      expect(
          '<!-- <activity android:name=".MainActivity" android:launchMode="standard"> -->'
              .allMatches(patched),
          hasLength(1),
          reason: 'the comment is untouched');
      expect(perchFilters(patched), hasLength(1));
      expect(
          activityOf(patched).getAttribute('android:launchMode'), 'singleTask');
    });

    test('a filter for perch that is already there is kept, none is added', () {
      final once = patchLauncherIntent(minimal);
      final handEdited = once.replaceFirst(
          'android:launchMode="singleTask"', 'android:launchMode="singleTop"');
      final patched = patchLauncherIntent(handEdited);
      expect(perchFilters(patched), hasLength(1));
      expect(
          activityOf(patched).getAttribute('android:launchMode'), 'singleTask');
    });

    test('an activity with no intent-filter at all gets the one filter', () {
      const text = '<manifest>\n  <application android:label="x">\n'
          '    <activity android:name=".MainActivity"/>\n'
          '  </application>\n</manifest>\n';
      final patched = patchLauncherIntent(text);
      expect(filtersOf(activityOf(patched)), hasLength(1));
      expect(perchFilters(patched), hasLength(1));
      expect(
          activityOf(patched).getAttribute('android:launchMode'), 'singleTask');
    });

    test('CRLF manifests stay well-formed and idempotent', () {
      final crlf = minimal.replaceAll('\n', '\r\n');
      final patched = patchLauncherIntent(crlf);
      XmlDocument.parse(patched);
      expect(perchFilters(patched), hasLength(1));
      expect(patchLauncherIntent(patched), patched);
    });

    test('the other applications elements and metadata are untouched', () {
      const text = '<manifest>\n  <application android:label="x">\n'
          '    <meta-data android:name="a" android:value="1"/>\n'
          '    <activity android:name=".MainActivity" android:theme="@style/T">\n'
          '      <meta-data android:name="b" android:value="2"/>\n'
          '    </activity>\n'
          '    <service android:name=".S"/>\n'
          '  </application>\n</manifest>\n';
      final patched = patchLauncherIntent(text);
      expect(patched, contains('<service android:name=".S"/>'));
      expect(patched, contains('android:theme="@style/T"'));
      expect(
          patched, contains('<meta-data android:name="b" android:value="2"/>'));
      expect(
          patched, contains('<meta-data android:name="a" android:value="1"/>'));
    });

    group('refused', () {
      for (final entry in <String, String>{
        'empty text': '',
        'no activity': '<manifest><application android:label="x"/></manifest>',
        'no MainActivity':
            '<manifest><application><activity android:name=".Other"/></application></manifest>',
        'MainActivity only in a comment':
            '<manifest><application><!-- <activity android:name=".MainActivity"/> --></application></manifest>',
        'a look-alike name':
            '<manifest><application><activity android:name=".MyMainActivityX"/></application></manifest>',
      }.entries) {
        test(entry.key, () {
          expect(() => patchLauncherIntent(entry.value), launcherError);
        });
      }
    });
  });

  group('the generic shell build', () {
    for (final sdk in buildSdks) {
      group('SDK ${sdk.version}', () {
        test('the generated manifest gets the deep link and singleTask',
            () async {
          final rig = await ShellRig.create(sdk: sdk);
          expect(await rig.go(<String>['shell', 'build']), 0,
              reason: rig.err.toString());
          final manifest = rig.atBuild[rig.manifestPath]!;
          expect(perchFilters(manifest), hasLength(1));
          expect(activityOf(manifest).getAttribute('android:launchMode'),
              'singleTask');
          expect(activityOf(manifest).getAttribute('android:exported'), 'true');
        });

        test('the label patch is still applied', () async {
          final rig = await ShellRig.create(sdk: sdk);
          await rig.go(<String>['shell', 'build']);
          expect(
              rig.atBuild[rig.manifestPath], contains('android:label="Perch"'));
        });

        test('the MAIN/LAUNCHER filter is still there', () async {
          final rig = await ShellRig.create(sdk: sdk);
          await rig.go(<String>['shell', 'build']);
          final manifest = rig.atBuild[rig.manifestPath]!;
          expect(manifest, contains('android.intent.action.MAIN'));
          expect(manifest, contains('android.intent.category.LAUNCHER'));
        });
      });
    }

    test('the deep link filter and singleTask appear once', () async {
      final rig = await ShellRig.create();
      await rig.go(<String>['shell', 'build']);
      final manifest = rig.atBuild[rig.manifestPath]!;
      expect('android:scheme="perch"'.allMatches(manifest), hasLength(1));
      expect('singleTask'.allMatches(manifest), hasLength(1));
    });

    test('with the project manifest additions merged the deep link stays',
        () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(
          manifestExtras:
              '<uses-permission android:name="android.permission.CAMERA"/>\n    ',
        ),
      );
      // A project whose manifest adds something builds its own generic shell,
      // cached under a key that includes those additions.
      rig.buildKey = shellBuildKey(
        shellTemplate,
        manifestAdditions: manifestAdditions(
          File('${project.path}/android/app/src/main/AndroidManifest.xml')
              .readAsStringSync(),
        ),
      );
      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'generic'],
          projectDir: project.path,
        ),
        0,
        reason: rig.err.toString(),
      );
      final manifest = rig.atBuild[rig.manifestPath]!;
      expect(manifest, contains('android.permission.CAMERA'));
      expect(perchFilters(manifest), hasLength(1));
      expect(activityOf(manifest).getAttribute('android:launchMode'),
          'singleTask');
      expect('android:scheme="perch"'.allMatches(manifest), hasLength(1));
    });
  });

  group('the project shell is untouched', () {
    test('the copy built has the project\'s own manifest', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final original = File(
        '${project.path}/android/app/src/main/AndroidManifest.xml',
      ).readAsStringSync();
      String? built;
      rig.onProjectBuild = (cwd) => built = File(
            '$cwd/android/app/src/main/AndroidManifest.xml',
          ).readAsStringSync();
      expect(
        await rig.goProject(
          <String>['shell', 'build', '--shell', 'project'],
          projectDir: project.path,
        ),
        0,
        reason: rig.err.toString(),
      );
      expect(built, isNotNull);
      expect(built, original);
      expect(built, isNot(contains('android:scheme="perch"')));
      expect(built, contains('singleTop'));
    });

    test('the project\'s own manifest is byte-identical afterwards', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      final file =
          File('${project.path}/android/app/src/main/AndroidManifest.xml');
      final before = file.readAsBytesSync();
      await rig.goProject(
        <String>['shell', 'build', '--shell', 'project'],
        projectDir: project.path,
      );
      expect(file.readAsBytesSync(), before);
    });
  });

  group('patchNetworkStatePermission', () {
    for (final sdk in sdks) {
      group('real ${sdk.version} template', () {
        late String after;
        setUp(() => after = patchNetworkStatePermission(sdk.manifest));

        test('adds the permission once, as a child of manifest', () {
          expect(netPermissions(after), hasLength(1));
          expect(
              after.indexOf(netState), lessThan(after.indexOf('<application')));
        });

        test('nothing else changes', () {
          expectOnlyAdditions(sdk.manifest, after);
          expect(after.split('\n').length,
              greaterThan(sdk.manifest.split('\n').length));
          XmlDocument.parse(after);
        });

        test('is idempotent', () {
          expect(patchNetworkStatePermission(after), after);
        });

        test('commutes with the other two patches', () {
          final a = patchNetworkStatePermission(
              patchLauncherIntent(patchManifestLabel(sdk.manifest)));
          final b = patchLauncherIntent(
              patchNetworkStatePermission(patchManifestLabel(sdk.manifest)));
          expect(netPermissions(a), hasLength(1));
          expect(netPermissions(b), hasLength(1));
          expect(perchFilters(a), hasLength(1));
          expect(perchFilters(b), hasLength(1));
        });
      });
    }

    test('not added when already there', () {
      final has = minimal.replaceFirst('<application',
          '<uses-permission android:name="$netState"/>\n  <application');
      expect(patchNetworkStatePermission(has), has);
    });

    test('the same permission with other attributes counts as there', () {
      final has = minimal.replaceFirst('<application',
          '<uses-permission android:maxSdkVersion="33" android:name="$netState"/>\n  <application');
      expect(netPermissions(patchNetworkStatePermission(has)), hasLength(1));
    });

    test('other permissions are kept and do not count', () {
      final other = minimal.replaceFirst('<application',
          '<uses-permission android:name="android.permission.INTERNET"/>\n  <application');
      final patched = patchNetworkStatePermission(other);
      expect(netPermissions(patched), hasLength(1));
      expect(patched, contains('android.permission.INTERNET'));
    });

    test('a similar name (ACCESS_NETWORK_STATE_X) does not count', () {
      final fake = minimal.replaceFirst('<application',
          '<uses-permission android:name="${netState}_X"/>\n  <application');
      expect(netPermissions(patchNetworkStatePermission(fake)), hasLength(1));
    });

    test('a commented-out permission does not count', () {
      final commented = minimal.replaceFirst('<application',
          '<!-- <uses-permission android:name="$netState"/> -->\n  <application');
      final patched = patchNetworkStatePermission(commented);
      expect(netPermissions(patched), hasLength(1));
      expect(patched,
          contains('<!-- <uses-permission android:name="$netState"/> -->'));
    });

    test('a manifest with the root on one line and CRLF', () {
      final crlf = minimal.replaceAll('\n', '\r\n');
      final patched = patchNetworkStatePermission(crlf);
      expect(netPermissions(patched), hasLength(1));
      expect(patchNetworkStatePermission(patched), patched);
    });

    test('no manifest element is refused', () {
      for (final bad in <String>['', '<application/>', 'text']) {
        expect(() => patchNetworkStatePermission(bad), permissionError);
      }
    });
  });

  group('ACCESS_NETWORK_STATE in the generic shell build', () {
    for (final sdk in buildSdks) {
      test('SDK ${sdk.version}: the generated manifest has it once', () async {
        final rig = await ShellRig.create(sdk: sdk);
        expect(await rig.go(<String>['shell', 'build']), 0,
            reason: rig.err.toString());
        final manifest = rig.atBuild[rig.manifestPath]!;
        expect(netPermissions(manifest), hasLength(1));
        expect(perchFilters(manifest), hasLength(1));
        expect(manifest, contains('android:label="Perch"'));
      });
    }

    test('a project that has the permission too: still once', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(
          manifestExtras: '<uses-permission android:name="$netState"/>\n    ',
        ),
      );
      rig.buildKey = shellBuildKey(
        shellTemplate,
        manifestAdditions: manifestAdditions(
          File('${project.path}/android/app/src/main/AndroidManifest.xml')
              .readAsStringSync(),
        ),
      );
      expect(
        await rig.goProject(<String>['shell', 'build', '--shell', 'generic'],
            projectDir: project.path),
        0,
        reason: rig.err.toString(),
      );
      expect(netPermissions(rig.atBuild[rig.manifestPath]!), hasLength(1));
    });

    test('a project with another permission gets both', () async {
      final rig = await ShellRig.create();
      final project = makeProject(
        const ProjectSpec(
          manifestExtras:
              '<uses-permission android:name="android.permission.CAMERA"/>\n    ',
        ),
      );
      rig.buildKey = shellBuildKey(
        shellTemplate,
        manifestAdditions: manifestAdditions(
          File('${project.path}/android/app/src/main/AndroidManifest.xml')
              .readAsStringSync(),
        ),
      );
      await rig.goProject(<String>['shell', 'build', '--shell', 'generic'],
          projectDir: project.path);
      final manifest = rig.atBuild[rig.manifestPath]!;
      expect(netPermissions(manifest), hasLength(1));
      expect(manifest, contains('android.permission.CAMERA'));
    });

    test('the project shell does not get it', () async {
      final rig = await ShellRig.create();
      final project = makeProject(const ProjectSpec(helper: true));
      String? built;
      rig.onProjectBuild = (cwd) => built = File(
            '$cwd/android/app/src/main/AndroidManifest.xml',
          ).readAsStringSync();
      expect(
        await rig.goProject(<String>['shell', 'build', '--shell', 'project'],
            projectDir: project.path),
        0,
        reason: rig.err.toString(),
      );
      expect(built, isNot(contains(netState)));
    });
  });

  group('the checked-in shell manifest', () {
    const path =
        '../../apps/perch_shell/android/app/src/main/AndroidManifest.xml';

    test('has ACCESS_NETWORK_STATE once', () {
      final text = File(path).readAsStringSync();
      expect(netPermissions(text), hasLength(1));
    });

    test('is the launcher: singleTask and the perch deep link', () {
      final text = File(path).readAsStringSync();
      expect(perchFilters(text), hasLength(1));
      expect(activityOf(text).getAttribute('android:launchMode'), 'singleTask');
    });

    test('both patches leave it as it is', () {
      final text = File(path).readAsStringSync();
      expect(patchNetworkStatePermission(text), text);
      expect(patchLauncherIntent(text), text);
    });
  });
}
