import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

import 'support/shell_rig.dart';

const int hostPid = 777;
const String currentName = '3.50.0-perch-371f77202a73-t$buildKey8';

/// A bundle: the kernel and snapshots plus [assets] (relative path -> text).
/// Paths ending in `/` create empty directories.
Future<Directory> bundle({
  Map<String, String> assets = const <String, String>{},
  bool withKernel = true,
}) async {
  // The prefix must not contain "perch_assets": the tests grep adb call
  // arguments for that staging-dir name, and the kernel push path embeds this
  // temp dir.
  final dir = await Directory.systemTemp.createTemp('perch_bundle_test_');
  addTearDown(() => dir.delete(recursive: true));
  if (withKernel) {
    File('${dir.path}/kernel_blob.bin').writeAsStringSync('kernel');
  }
  File('${dir.path}/vm_snapshot_data').writeAsStringSync('vm');
  File('${dir.path}/isolate_snapshot_data').writeAsStringSync('isolate');
  assets.forEach((path, content) {
    if (path.endsWith('/')) {
      Directory('${dir.path}/$path').createSync(recursive: true);
    } else {
      File('${dir.path}/$path')
        ..createSync(recursive: true)
        ..writeAsStringSync(content);
    }
  });
  return dir;
}

/// A typical `flutter_assets` bundle. The names sort differently by code unit
/// ('A…' before 'a…') than by locale.
const Map<String, String> typicalAssets = <String, String>{
  'fonts/MaterialIcons-Regular.otf': 'font',
  'assets/hello.png': 'png',
  'AssetManifest.json': '{}',
  'AssetManifest.bin': 'bin',
  'FontManifest.json': '[]',
};

const List<String> typicalEntries = <String>[
  'AssetManifest.bin',
  'AssetManifest.json',
  'FontManifest.json',
  'assets',
  'fonts',
];

String stagingDir(int pid) => '/data/local/tmp/perch_assets_$pid';

String assetScript(int pid) =>
    'rm -rf files/perch/res && mkdir -p files/perch/res/assets && '
    'cp -r ${stagingDir(pid)} files/perch/res/assets/flutter_assets';

List<String> adb(List<String> args, {String? serial}) =>
    adbArgs(args, serial: serial);

List<String> dumpsysCall({String? serial}) => adb(
      <String>['shell', 'dumpsys', 'package', kShellPackage],
      serial: serial,
    );

/// The project id of the project dir (the cwd in these tests); the generic
/// shell keeps it on the device.
final String cwdProjectId = projectId(Directory.current.path);

List<String> catCall({String? serial}) => adb(
      <String>['shell', 'run-as', kShellPackage, 'cat', 'files/perch/project'],
      serial: serial,
    );

List<String> idWriteCall({String? serial}) => adb(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'sh',
        '-c',
        "'echo $cwdProjectId > files/perch/project'",
      ],
      serial: serial,
    );

/// The kernel flow that precedes the assets: read the project id, push,
/// chmod, mkdir, cp, rm, the version stamp, write the project id.
List<List<String>> kernelFlow(Directory dir, {String? serial}) {
  final staging = stagingPath(hostPid);
  return <List<String>>[
    catCall(serial: serial),
    adb(<String>['push', '${dir.path}/kernel_blob.bin', staging],
        serial: serial),
    adb(<String>['shell', 'chmod', 'a+r', staging], serial: serial),
    adb(
      <String>['shell', 'run-as', kShellPackage, 'mkdir', '-p', 'files/perch'],
      serial: serial,
    ),
    adb(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'cp',
        staging,
        kAppKernelPath,
      ],
      serial: serial,
    ),
    adb(<String>['shell', 'rm', '-f', staging], serial: serial),
    adb(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'sh',
        '-c',
        "'echo $currentName > files/perch/kernel.shell'",
      ],
      serial: serial,
    ),
    idWriteCall(serial: serial),
  ];
}

List<String> mkdirStaging({int pid = hostPid, String? serial}) =>
    adb(<String>['shell', 'mkdir', '-p', stagingDir(pid)], serial: serial);

List<String> pushEntry(Directory dir, String entry,
        {int pid = hostPid, String? serial}) =>
    adb(<String>['push', '${dir.path}/$entry', '${stagingDir(pid)}/'],
        serial: serial);

/// The asset staging dir must be world-readable (and traversable) before the
/// app's run-as copy.
List<String> chmodStaging({int pid = hostPid, String? serial}) => adb(
      <String>['shell', 'chmod', '-R', 'a+rX', stagingDir(pid)],
      serial: serial,
    );

List<String> runAs({int pid = hostPid, String? serial}) => adb(
      <String>[
        'shell',
        'run-as',
        kShellPackage,
        'sh',
        '-c',
        "'${assetScript(pid)}'",
      ],
      serial: serial,
    );

List<String> cleanupStaging({int pid = hostPid, String? serial}) =>
    adb(<String>['shell', 'rm', '-rf', stagingDir(pid)], serial: serial);

/// The whole asset flow for [entries].
List<List<String>> assetFlow(
  Directory dir,
  List<String> entries, {
  int pid = hostPid,
  String? serial,
}) =>
    <List<String>>[
      mkdirStaging(pid: pid, serial: serial),
      for (final entry in entries)
        pushEntry(dir, entry, pid: pid, serial: serial),
      chmodStaging(pid: pid, serial: serial),
      runAs(pid: pid, serial: serial),
      cleanupStaging(pid: pid, serial: serial),
    ];

final String matching = fixture('dumpsys/installed.txt')
    .replaceFirst('versionName=0.1.0', 'versionName=$currentName');

String get missingDump => fixture('dumpsys/missing.txt');

Future<ShellRig> matchingRig({
  ProcessResult? Function(Call)? other,
}) {
  return ShellRig.create(
    handler: (call) {
      if (call.arguments.contains('dumpsys')) return ok(matching);
      return other == null ? null : other(call);
    },
  );
}

/// Fails exactly the runner call whose arguments equal [target].
ProcessResult? Function(Call) failOn(List<String> target) {
  return (call) =>
      call.arguments.join('\u0000') == target.join('\u0000') ? failed() : null;
}

void main() {
  group('assetEntriesToPush: the Linux-built native assets', () {
    test('NativeAssetsManifest.json and native_assets/ are left out', () async {
      final dir = await bundle(assets: <String, String>{
        ...typicalAssets,
        'NativeAssetsManifest.json': '{}',
        'native_assets/linux/x64/libjni.so': 'elf',
      });
      expect(assetEntriesToPush(dir.path), typicalEntries);
    });

    test('a native_assets directory that is empty or deep', () async {
      final dir = await bundle(assets: <String, String>{
        'a.txt': 'x',
        'native_assets/': '',
        'native_assets/linux/x64/arm/deep/lib.so': 'elf',
      });
      expect(assetEntriesToPush(dir.path), <String>['a.txt']);
    });

    test('only the exact names: look-alikes are assets', () async {
      final dir = await bundle(assets: <String, String>{
        'NativeAssetsManifest.json.bak': 'x',
        'NativeAssetsManifest.jsonx': 'x',
        'nativeassetsmanifest.json': 'x',
        'native_assets.txt': 'x',
        'native_assets_extra/a.txt': 'x',
        'my_native_assets/a.txt': 'x',
        'Native_Assets/a.txt': 'x',
      });
      expect(assetEntriesToPush(dir.path), <String>[
        'NativeAssetsManifest.json.bak',
        'NativeAssetsManifest.jsonx',
        'Native_Assets',
        'my_native_assets',
        'native_assets.txt',
        'native_assets_extra',
        'nativeassetsmanifest.json',
      ]);
    });

    test('only the top level: a nested one is the project\'s own file',
        () async {
      final dir = await bundle(assets: <String, String>{
        'assets/NativeAssetsManifest.json': '{}',
        'assets/native_assets/x.txt': 'x',
      });
      expect(assetEntriesToPush(dir.path), <String>['assets']);
    });

    test('a file named native_assets is left out too', () async {
      final dir = await bundle(assets: <String, String>{
        'native_assets': 'a file',
        'b.txt': 'x',
      });
      expect(assetEntriesToPush(dir.path), <String>['b.txt']);
    });

    test('nothing else changes: the sorted order and the kernel exclusions',
        () async {
      final dir = await bundle(assets: <String, String>{
        'z.txt': 'x',
        'NativeAssetsManifest.json': '{}',
        'A.txt': 'x',
      });
      expect(assetEntriesToPush(dir.path), <String>['A.txt', 'z.txt']);
    });
  });

  group('assetEntriesToPush', () {
    test('lists the top-level entries, sorted by code unit', () async {
      final dir = await bundle(assets: typicalAssets);
      expect(assetEntriesToPush(dir.path), typicalEntries);
    });

    test('excludes exactly the kernel and the two snapshots', () async {
      final dir = await bundle(assets: <String, String>{'a.txt': 'x'});
      expect(assetEntriesToPush(dir.path), <String>['a.txt']);
    });

    test('a bundle with only kernel and snapshots has no entries', () async {
      final dir = await bundle();
      expect(assetEntriesToPush(dir.path), isEmpty);
    });

    test('an empty directory has no entries', () async {
      final dir = await Directory.systemTemp.createTemp('perch_bundle_empty_');
      addTearDown(() => dir.delete(recursive: true));
      expect(assetEntriesToPush(dir.path), isEmpty);
    });

    test('only the top level is excluded: nested copies stay inside entries',
        () async {
      final dir = await bundle(
        assets: <String, String>{
          'assets/kernel_blob.bin': 'data',
          'assets/vm_snapshot_data': 'data',
          'assets/isolate_snapshot_data': 'data',
        },
      );
      expect(assetEntriesToPush(dir.path), <String>['assets']);
    });

    test('lookalike names are not excluded', () async {
      final dir = await bundle(
        assets: <String, String>{
          'kernel_blob.bin.bak': 'x',
          'vm_snapshot_data.old': 'x',
          'isolate_snapshot_data2': 'x',
        },
      );
      // No case-variant lookalike: on case-insensitive file systems (APFS)
      // `Kernel_blob.bin` would be the same file as `kernel_blob.bin`.
      expect(assetEntriesToPush(dir.path), <String>[
        'isolate_snapshot_data2',
        'kernel_blob.bin.bak',
        'vm_snapshot_data.old',
      ]);
    });

    test('returns names only, never paths', () async {
      final dir = await bundle(assets: typicalAssets);
      for (final entry in assetEntriesToPush(dir.path)) {
        expect(entry, isNot(contains('/')));
        expect(entry, isNot(contains(dir.path)));
      }
    });

    test('empty subdirectories count as entries', () async {
      final dir = await bundle(assets: <String, String>{'empty_dir/': ''});
      expect(assetEntriesToPush(dir.path), <String>['empty_dir']);
    });
  });

  group('install pushes assets', () {
    test('after the kernel flow: stage, push each entry, run-as copy, clean up',
        () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig();

      final code = await rig.go(<String>['android', 'install', dir.path]);
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...kernelFlow(dir),
        ...assetFlow(dir, typicalEntries),
      ]);
      expect(rig.calls.every((c) => c.executable == 'adb'), isTrue);
    });

    test('the run-as script is one single-quoted sh -c argument', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig();
      await rig.go(<String>['android', 'install', dir.path]);

      final call = rig.runnerArgs.singleWhere((a) =>
          a.contains('sh') && a.any((x) => x.contains('flutter_assets')));
      expect(call, <String>[
        'shell',
        'run-as',
        'dev.perch.shell',
        'sh',
        '-c',
        "'rm -rf files/perch/res && mkdir -p files/perch/res/assets && "
            "cp -r /data/local/tmp/perch_assets_777 "
            "files/perch/res/assets/flutter_assets'",
      ]);
    });

    test('a single top-level entry is pushed on its own', () async {
      final dir = await bundle(assets: <String, String>{'only.txt': 'x'});
      final rig = await matchingRig();
      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs.skip(1 + kernelFlow(dir).length), <List<String>>[
        ...assetFlow(dir, <String>['only.txt']),
      ]);
    });

    test('snapshots and the kernel are never pushed as assets', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig();
      await rig.go(<String>['android', 'install', dir.path]);

      final assetPushes = rig.runnerArgs
          .where(
              (a) => a.first == 'push' && a.last.endsWith('perch_assets_777/'))
          .map((a) => a[1])
          .toList();
      expect(assetPushes, hasLength(typicalEntries.length));
      for (final source in assetPushes) {
        expect(source, isNot(endsWith('kernel_blob.bin')));
        expect(source, isNot(endsWith('vm_snapshot_data')));
        expect(source, isNot(endsWith('isolate_snapshot_data')));
      }
    });

    test('the Linux-built native assets are never pushed', () async {
      // Flutter 3.38+ writes `NativeAssetsManifest.json` and `native_assets/`
      // for the Linux custom device into the bundle; the APK's own manifest
      // must win (flutter/flutter#187980).
      final dir = await bundle(assets: <String, String>{
        ...typicalAssets,
        'NativeAssetsManifest.json': '{"native-assets":{}}',
        'native_assets/linux/x64/libjni.so': 'elf',
        'native_assets/linux/x64/libother.so': 'elf',
      });
      final rig = await matchingRig();
      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...kernelFlow(dir),
        ...assetFlow(dir, typicalEntries),
      ]);
      for (final call in rig.runnerArgs) {
        expect(call.join(' '), isNot(contains('NativeAssetsManifest')));
        expect(call.join(' '), isNot(contains('native_assets/')));
        expect(call.last, isNot(endsWith('native_assets')));
      }
    });

    test('a bundle of only native assets pushes no assets at all', () async {
      final dir = await bundle(assets: <String, String>{
        'NativeAssetsManifest.json': '{}',
        'native_assets/linux/x64/libjni.so': 'elf',
      });
      final rig = await matchingRig();
      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[dumpsysCall(), ...kernelFlow(dir)]);
    });

    test('a bundle with no assets skips the asset flow entirely', () async {
      final dir = await bundle();
      final rig = await matchingRig();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...kernelFlow(dir),
      ]);
      expect(
        rig.runnerArgs.expand((a) => a).join(' '),
        isNot(contains('perch_assets')),
      );
    });

    test('a replaced shell gets the same flow: kernel, stamp, then assets',
        () async {
      final dir = await bundle(assets: typicalAssets);
      final stale = fixture('dumpsys/installed.txt').replaceFirst(
        'versionName=0.1.0',
        'versionName=3.50.0-perch-aaaaaaaaaaaa-t$buildKey8',
      );
      final rig = await ShellRig.create(
        handler: (call) =>
            call.arguments.contains('dumpsys') ? ok(stale) : null,
      );
      rig.putApk();

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        adb(<String>['uninstall', kShellPackage]),
        adb(<String>['install', rig.apkPath]),
        ...kernelFlow(dir),
        ...assetFlow(dir, typicalEntries),
      ]);
    });
  });

  group('install asset failures', () {
    test('a failed staging mkdir exits 1, pushes nothing, still cleans up',
        () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(other: failOn(mkdirStaging()));

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs.skip(1 + kernelFlow(dir).length), <List<String>>[
        mkdirStaging(),
        cleanupStaging(),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failed push stops the remaining pushes and still cleans up',
        () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(
        other: failOn(pushEntry(dir, 'AssetManifest.json')),
      );

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs.skip(1 + kernelFlow(dir).length), <List<String>>[
        mkdirStaging(),
        pushEntry(dir, 'AssetManifest.bin'),
        pushEntry(dir, 'AssetManifest.json'),
        cleanupStaging(),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failed chmod exits 1, skips the run-as copy, still cleans up',
        () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(other: failOn(chmodStaging()));

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs.skip(1 + kernelFlow(dir).length), <List<String>>[
        mkdirStaging(),
        for (final entry in typicalEntries) pushEntry(dir, entry),
        chmodStaging(),
        cleanupStaging(),
      ]);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('no asset call is made when the kernel chmod failed', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(
        other: failOn(<String>[
          'shell',
          'chmod',
          'a+r',
          stagingPath(hostPid),
        ]),
      );

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(
        rig.runnerArgs.expand((a) => a).join(' '),
        isNot(contains('perch_assets')),
      );
    });

    test('a failed run-as copy exits 1 and still cleans up', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(other: failOn(runAs()));

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(),
        ...kernelFlow(dir),
        ...assetFlow(dir, typicalEntries),
      ]);
    });

    test('a cleanup failure alone still exits 0', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(other: failOn(cleanupStaging()));

      expect(await rig.go(<String>['android', 'install', dir.path]), 0);
      expect(rig.runnerArgs.last, cleanupStaging());
    });

    test('a failure plus a failing cleanup still exits 1', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(
        other: (call) {
          final joined = call.arguments.join('\u0000');
          return joined == runAs().join('\u0000') ||
                  joined == cleanupStaging().join('\u0000')
              ? failed()
              : null;
        },
      );
      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(rig.runnerArgs.last, cleanupStaging());
    });

    test('no asset call is made when the kernel copy failed', () async {
      final dir = await bundle(assets: typicalAssets);
      final staging = stagingPath(hostPid);
      final rig = await matchingRig(
        other: failOn(<String>[
          'shell',
          'run-as',
          kShellPackage,
          'cp',
          staging,
          kAppKernelPath,
        ]),
      );

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(
        rig.runnerArgs.expand((a) => a).join(' '),
        isNot(contains('perch_assets')),
      );
    });

    test('no asset call is made when the version stamp failed', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig(
        other: (call) =>
            call.arguments.join(' ').contains('kernel.shell') ? failed() : null,
      );

      expect(await rig.go(<String>['android', 'install', dir.path]), 1);
      expect(
        rig.runnerArgs.expand((a) => a).join(' '),
        isNot(contains('perch_assets')),
      );
    });
  });

  group('install assets: serial and host pid', () {
    test('--serial prefixes every asset call', () async {
      final dir = await bundle(assets: typicalAssets);
      final rig = await matchingRig();

      final code = await rig.go(
        <String>['android', '--serial', 'emu-1', 'install', dir.path],
      );
      expect(code, 0);
      expect(rig.runnerArgs, <List<String>>[
        dumpsysCall(serial: 'emu-1'),
        ...kernelFlow(dir, serial: 'emu-1'),
        ...assetFlow(dir, typicalEntries, serial: 'emu-1'),
      ]);
      for (final call in rig.runnerArgs) {
        expect(call.take(2).toList(), <String>['-s', 'emu-1'], reason: '$call');
      }
    });

    for (final pid in <int>[1, 99999]) {
      test('the staging dir carries the host pid ($pid)', () async {
        final dir = await bundle(assets: typicalAssets);
        final rig = await matchingRig();

        await rig.go(
          <String>['android', 'install', dir.path],
          hostPid: pid,
        );
        final assetCalls = rig.runnerArgs
            .where((a) => a.join(' ').contains('perch_assets'))
            .toList();
        expect(assetCalls, hasLength(typicalEntries.length + 4));
        for (final call in assetCalls) {
          expect(call.join(' '), contains('perch_assets_$pid'));
          if (pid != hostPid) {
            expect(call.join(' '), isNot(contains('perch_assets_$hostPid')));
          }
        }
        expect(rig.runnerArgs.last, cleanupStaging(pid: pid));
      });
    }
  });
}
