import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';
import 'package:xml/xml.dart';

import 'project_wifi_loader_test.dart' show javaProject;
import 'support/project_rig.dart';
import 'support/shell_rig.dart';

/// The branded dev menu in the project shell (T-5).
///
/// - Loader keys `res/<values|drawable|layout|anim>/perch_<name>.xml` go to
///   `android/app/src/debug/res/...` (Kotlin apps only); any other `res/` key
///   is refused. Resources are part of the loader hash.
/// - The menu is `PerchDevMenuSheet.kt` (package `dev.perch.loader`). The app's
///   `R` class lives in a package that differs per app, so it uses NO `R`:
///   every resource is found with `Resources.getIdentifier(name, type,
///   packageName)`, with `name` written as a whole string literal.
/// - Every injected resource name starts with `perch_`, and every reference
///   resolves among the injected resources.
const String resDir = 'android/app/src/debug/res';
const String menu = 'PerchDevMenuSheet.kt';
const String shellRes = '../../apps/perch_shell/android/app/src/main/res';

const Map<String, String> menuLoader = <String, String>{
  ...testWifiLoader,
  'res/drawable/perch_ic.xml': '<vector/>\n',
  'res/layout/perch_menu.xml': '<LinearLayout/>\n',
  'res/anim/perch_in.xml': '<alpha/>\n',
  'res/values/perch_menu.xml': '<resources/>\n',
};

Map<String, String> get resources => <String, String>{
      for (final e in kLoaderTemplate.entries)
        if (e.key.startsWith('res/')) e.key: e.value,
    };

/// `type/name` of every resource the injected files define.
Set<String> defined() {
  final names = <String>{};
  resources.forEach((key, text) {
    final type = key.split('/')[1];
    final root = XmlDocument.parse(text).rootElement;
    if (type == 'values') {
      for (final element in root.childElements) {
        names.add('${element.name.local}/${element.getAttribute('name')}');
      }
    } else {
      names.add('$type/${key.split('/').last.replaceAll('.xml', '')}');
    }
    for (final m in RegExp(r'@\+id/(\w+)').allMatches(text)) {
      names.add('id/${m[1]}');
    }
  });
  return names;
}

String withoutComments(String kotlin) =>
    kotlin.replaceAll(RegExp(r'//.*|/\*[\s\S]*?\*/'), '');

const List<String> watched = <String>[
  '$loaderDir/PerchConnectActivity.kt',
  '$resDir/drawable/perch_ic.xml',
  '$resDir/layout/perch_menu.xml',
  '$resDir/anim/perch_in.xml',
  '$resDir/values/perch_menu.xml',
  '$resDir/values/strings.xml',
  'android/app/src/main/res/drawable/perch_ic.xml',
  'android/app/src/main/res/values/perch_menu.xml',
];

Future<(ShellRig, int)> build(
  Directory project, {
  Map<String, String> loader = menuLoader,
  ShellRig? into,
}) async {
  final rig = into ?? await ShellRig.create();
  rig.extraSnapshotPaths.addAll(watched);
  final code = await rig.goProject(
    <String>['shell', 'build', '--shell', 'project'],
    projectDir: project.path,
    loaderTemplate: loader,
  );
  return (rig, code);
}

String buildName(ShellRig rig) =>
    rig.builds.last.arguments.singleWhere((a) => a.startsWith('--build-name='));

void main() {
  group('injection', () {
    test('a Kotlin app gets the resources in src/debug/res only', () async {
      const ownStrings = '<resources><string name="menu_title">Mine</string>'
          '</resources>\n';
      final project = makeProject(
        const ProjectSpec(
          helper: true,
          extraFiles: <String, String>{
            '$resDir/values/strings.xml': ownStrings,
          },
        ),
      );
      final (rig, code) = await build(project);
      expect(code, 0, reason: rig.err.toString());
      for (final key in menuLoader.keys.where((k) => k.startsWith('res/'))) {
        expect(rig.atBuild['$resDir/${key.substring(4)}'], menuLoader[key],
            reason: key);
      }
      expect(rig.atBuild['$resDir/values/strings.xml'], ownStrings);
      expect(rig.atBuild['android/app/src/main/res/drawable/perch_ic.xml'],
          isNull);
      expect(rig.atBuild['android/app/src/main/res/values/perch_menu.xml'],
          isNull);
      expect(
          Directory('${project.path}/$resDir/drawable').existsSync(), isFalse,
          reason: 'the original is untouched');
    });

    test('a Java-only app gets none', () async {
      final (rig, code) = await build(javaProject());
      expect(code, 0, reason: rig.err.toString());
      for (final key in menuLoader.keys.where((k) => k.startsWith('res/'))) {
        expect(rig.atBuild['$resDir/${key.substring(4)}'], isNull, reason: key);
      }
    });

    for (final bad in <String>[
      'res/values/strings.xml',
      'res/drawable/ic_lucide_house.xml',
      'res/drawable/sub/perch_x.xml',
      'res/perch_x.xml',
      'res/raw/perch_x.xml',
      'res/../perch_x.xml',
      'res/drawable/perch_x.png',
      r'res\drawable\perch_x.xml',
    ]) {
      test('refuses the loader file $bad', () async {
        final (_, code) = await build(
          makeProject(const ProjectSpec(helper: true)),
          loader: <String, String>{...menuLoader, bad: '<resources/>'},
        );
        expect(code, 1);
      });
    }

    test('injecting again gives the same build and the same files', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final (rig, _) = await build(project);
      final builds = rig.builds.length;
      final name = buildName(rig);
      final first = rig.atBuild['$resDir/values/perch_menu.xml'];
      await build(project, into: rig);
      expect(rig.builds.length, builds, reason: 'cached');
      // An interrupted build is copied and injected from scratch.
      final copy = rig.builds.last.workingDirectory!;
      File('$copy/.perch-complete').deleteSync();
      final (_, code) = await build(project, into: rig);
      expect(code, 0, reason: rig.err.toString());
      expect(buildName(rig), name);
      expect(rig.atBuild['$resDir/values/perch_menu.xml'], first);
    });

    test('a changed resource is another build', () async {
      final project = makeProject(const ProjectSpec(helper: true));
      final (rig, _) = await build(project);
      final first = buildName(rig);
      await build(project, into: rig, loader: <String, String>{
        ...menuLoader,
        'res/values/perch_menu.xml': '<resources><!-- 2 --></resources>\n',
      });
      expect(buildName(rig), isNot(first));
    });
  });

  group('the embedded dev menu', () {
    test('its Kotlin, layouts, icons and animations are there', () {
      expect(kLoaderTemplate.keys, contains(menu));
      expect(
        resources.keys,
        containsAll(<String>[
          'res/layout/perch_dev_menu.xml',
          'res/layout/perch_dev_menu_row.xml',
          // The Perch mark in the header (the shell's launcher foreground).
          'res/drawable/perch_ic_launcher_foreground.xml',
          for (final icon in <String>[
            'chevron_right',
            'house',
            'rotate_cw',
            'unplug',
            'wifi',
            'x',
          ])
            'res/drawable/perch_ic_lucide_$icon.xml',
          for (final anim in <String>[
            'scrim_in',
            'scrim_out',
            'sheet_in',
            'sheet_out',
          ])
            'res/anim/perch_$anim.xml',
        ]),
      );
    });

    test('every resource file and name is perch_ prefixed', () {
      expect(resources, isNotEmpty);
      for (final key in resources.keys) {
        expect(
          key,
          matches(RegExp(
              r'^res/(values|drawable|layout|anim)/perch_[a-z0-9_]+\.xml$')),
        );
      }
      for (final name in defined()) {
        expect(name.split('/').last, startsWith('perch_'), reason: name);
      }
    });

    test('every reference resolves among the injected resources', () {
      final have = defined();
      resources.forEach((key, text) {
        final code = text.replaceAll(RegExp(r'<!--[\s\S]*?-->'), '');
        for (final m
            in RegExp(r'@(?!android:|\+)([a-z]+)/([\w.]+)').allMatches(code)) {
          expect(have, contains('${m[1]}/${m[2]}'), reason: '$key: ${m[0]}');
        }
        for (final m in RegExp(r'''parent="(?!@android:|android:)([^"]+)"''')
            .allMatches(code)) {
          expect(have, contains('style/${m[1]!.replaceAll('@style/', '')}'),
              reason: '$key: ${m[0]}');
        }
      });
    });

    test('no loader Kotlin uses an R class', () {
      for (final e in kLoaderTemplate.entries) {
        if (!e.key.endsWith('.kt')) continue;
        final code = withoutComments(e.value);
        expect(code, isNot(matches(RegExp(r'import\s+[\w.]+\.R\b'))),
            reason: e.key);
        expect(code, isNot(contains('dev.perch.shell.R')), reason: e.key);
        expect(code, isNot(matches(RegExp(r'(?<![\w.])R\.[a-z]+\.'))),
            reason: e.key);
      }
    });

    test('every name the menu looks up is an injected resource', () {
      final code = withoutComments(kLoaderTemplate[menu] ?? '');
      expect(code, contains('getIdentifier'));
      final names = defined().map((n) => n.split('/').last).toSet();
      final used =
          RegExp(r'"(perch_\w+)"').allMatches(code).map((m) => m[1]!).toSet();
      expect(
        used,
        containsAll(<String>[
          'perch_dev_menu',
          'perch_ic_lucide_rotate_cw',
          'perch_ic_lucide_house',
          'perch_ic_lucide_unplug',
        ]),
      );
      for (final name in used) {
        expect(names, contains(name));
      }
    });

    test('the three actions are named for a project app', () {
      final strings = <String>[
        for (final e in resources.entries)
          if (e.key.startsWith('res/values/'))
            for (final s
                in XmlDocument.parse(e.value).findAllElements('string'))
              s.innerText.replaceAll(r"\'", "'"),
      ];
      expect(
        strings,
        containsAll(<String>[
          'Restart project',
          "Run the app's own build",
          'Disconnect',
        ]),
      );
      expect(strings, isNot(contains('Back to Perch')));
      expect(strings, isNot(contains('Return to the launcher')));
    });

    test('the shake opens it, and the own build is asked for', () {
      final kotlin = <String>[
        for (final e in kLoaderTemplate.entries)
          if (e.key.endsWith('.kt') && !e.key.startsWith('shell/'))
            withoutComments(e.value),
      ].join('\n');
      expect(kotlin, matches(RegExp(r'\bonShake\s*=')));
      expect(kotlin, contains('PerchDevMenuSheet('));
      // Beats a pushed adb kernel too, unlike only forgetting the project.
      expect(kotlin, contains('requestLauncher('));
    });

    test('newer window APIs are guarded: apps may run below Android 11', () {
      expect(withoutComments(kLoaderTemplate[menu] ?? ''),
          contains('Build.VERSION'));
    });

    test('icons and colours stay those of the generic shell', () {
      List<String> paths(String xml) => RegExp(r'android:pathData="([^"]*)"')
          .allMatches(xml)
          .map((m) => m[1]!)
          .toList();
      var icons = 0;
      resources.forEach((key, text) {
        final m =
            RegExp(r'res/drawable/perch_(ic_lucide_\w+)\.xml$').firstMatch(key);
        if (m == null) return;
        icons++;
        final shell = File('$shellRes/drawable/${m[1]}.xml').readAsStringSync();
        expect(paths(text), paths(shell), reason: key);
      });
      expect(icons, 6);

      Map<String, String> colours(Iterable<String> files) => <String, String>{
            for (final text in files)
              for (final c in XmlDocument.parse(text).findAllElements('color'))
                c.getAttribute('name')!: c.innerText,
          };
      final shell = colours(<String>[
        File('$shellRes/values/perch_dev_menu.xml').readAsStringSync(),
      ]);
      final injected = colours(<String>[
        for (final e in resources.entries)
          if (e.key.startsWith('res/values/')) e.value,
      ]);
      expect(injected, isNotEmpty);
      injected
          .forEach((name, value) => expect(value, shell[name], reason: name));
    });
  });
}
