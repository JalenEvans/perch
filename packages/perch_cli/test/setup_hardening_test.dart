import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:test/test.dart';

String fixture(String relative) =>
    File('test/fixtures/$relative').readAsStringSync();

/// `perch setup` hardening.
///
/// - `String defaultPerchCommand(String resolvedExecutable,
///   {required String operatingSystem})`: `perch` when the running binary is
///   the Dart VM (basename `dart`, `dart.exe`, `dartaotruntime` or
///   `dartaotruntime.exe`, case-insensitive on every OS), otherwise the
///   binary's own absolute path (one element, spaces and all).
/// - `run()` takes `String? resolvedExecutable` (default
///   `Platform.resolvedExecutable`); `--perch-command` always wins.
/// - Non-print setup runs `flutter config --enable-custom-devices`, then
///   `flutter custom-devices delete -d perch`, then `custom-devices add
///   --json <json>`. A delete that fails with Flutter's "Couldn't find
///   device with id" (stdout or stderr) is ignored; any other delete failure
///   (or a missing flutter) exits 1 and nothing is added.
class Call {
  Call(this.executable, this.arguments);
  final String executable;
  final List<String> arguments;
}

class Rig {
  Rig({this.handler});
  final ProcessResult? Function(Call call)? handler;
  final List<Call> calls = <Call>[];
  final StringBuffer out = StringBuffer();
  final StringBuffer err = StringBuffer();

  /// A home of its own (setup may write `~/.perch/projects.json`).
  late final Directory home = () {
    final dir = Directory.systemTemp.createTempSync('perch_setup_home_');
    addTearDown(() => dir.deleteSync(recursive: true));
    return dir;
  }();

  Future<int> go(List<String> args, {String? resolvedExecutable}) {
    return run(
      args,
      runner: (String executable, List<String> a) async {
        final call = Call(executable, a);
        calls.add(call);
        final h = handler;
        final custom = h == null ? null : h(call);
        if (custom != null) return custom;
        if (a.length > 1 && a[1] == 'delete') {
          return ProcessResult(0, 1, '', notFoundMessage);
        }
        return ProcessResult(0, 0, '', '');
      },
      out: out,
      err: err,
      operatingSystem: 'macos',
      environment: <String, String>{
        ...Platform.environment, // home-ok: HOME replaced below
        'HOME': home.path,
        'USERPROFILE': home.path,
      },
      resolvedExecutable: resolvedExecutable,
    );
  }

  List<String> get verbs =>
      calls.map((c) => c.arguments.take(2).join(' ')).toList();
}

ProcessResult failed(int code, {String stdout = '', String stderr = ''}) =>
    ProcessResult(0, code, stdout, stderr);

String get notFoundMessage =>
    fixture('flutter/custom_devices_delete_notfound.txt').trim();

Map<String, Object?> decode(String text) =>
    jsonDecode(text) as Map<String, Object?>;

void main() {
  group('defaultPerchCommand', () {
    final dart = <String, String>{
      // resolvedExecutable -> operating system
      '/usr/local/bin/dart': 'macos',
      '/opt/homebrew/bin/dart': 'macos',
      '/Users/me/fvm/versions/3.50.0/bin/cache/dart-sdk/bin/dart': 'macos',
      '/usr/lib/dart/bin/dart': 'linux',
      '/opt/dart/dartaotruntime': 'linux',
      r'C:\Dart\bin\dart.exe': 'windows',
      r'C:\Dart\bin\dartaotruntime.exe': 'windows',
      r'C:\Dart\bin\DART.EXE': 'windows',
      '/Applications/Dart Sdk/bin/dart': 'macos',
    };
    dart.forEach((executable, os) {
      test('the Dart VM ($executable) gives "perch"', () {
        expect(defaultPerchCommand(executable, operatingSystem: os), 'perch');
      });
    });

    final compiled = <String, String>{
      '/usr/local/bin/perch': 'macos',
      '/home/me/.pub-cache/bin/perch': 'linux',
      '/Users/me/My Tools/perch': 'macos',
      '/opt/perch/bin/perch-cli': 'linux',
      r'C:\tools\perch.exe': 'windows',
      r'C:\Program Files\Perch\perch.exe': 'windows',
      // Only the basename counts: these merely END in "dart".
      '/usr/local/bin/mydart': 'macos',
      '/home/me/dart/perch': 'linux',
      '/home/me/dart_tool/perch': 'linux',
      '/home/me/dartaotruntime2': 'linux',
    };
    compiled.forEach((executable, os) {
      test('a compiled binary ($executable) is its own absolute path', () {
        expect(
          defaultPerchCommand(executable, operatingSystem: os),
          executable,
        );
      });
    });
  });

  group('perch setup uses it', () {
    test('a compiled perch: its absolute path is the device command', () async {
      final rig = Rig();
      expect(
        await rig.go(
          <String>['setup', '--print'],
          resolvedExecutable: '/opt/perch bin/perch',
        ),
        0,
      );
      final json = decode(rig.out.toString().trim());
      expect(json['ping'], <String>['/opt/perch bin/perch', 'android', 'ping']);
      expect(
          json['runDebug'], <String>['/opt/perch bin/perch', 'android', 'run']);
    });

    test('running under the Dart VM: plain "perch"', () async {
      final rig = Rig();
      await rig.go(
        <String>['setup', '--print'],
        resolvedExecutable: '/usr/local/bin/dart',
      );
      expect(decode(rig.out.toString().trim()), perchCustomDeviceJson());
    });

    test('an explicit --perch-command wins', () async {
      final rig = Rig();
      await rig.go(
        <String>['setup', '--print', '--perch-command', '/custom/perch'],
        resolvedExecutable: '/opt/perch/bin/perch',
      );
      final json = decode(rig.out.toString().trim());
      expect(json['ping'], <String>['/custom/perch', 'android', 'ping']);
    });

    test('the default is used for registering too', () async {
      final rig = Rig();
      await rig
          .go(<String>['setup'], resolvedExecutable: '/opt/perch/bin/perch');
      final add = rig.calls.last.arguments;
      expect(
        jsonDecode(add[3]),
        perchCustomDeviceJson(perchCommand: <String>['/opt/perch/bin/perch']),
      );
    });

    test('shell and flavor options still apply on top', () async {
      final rig = Rig();
      await rig.go(
        <String>['setup', '--print', '--shell', 'project', '--flavor', 'dev'],
        resolvedExecutable: '/opt/perch/bin/perch',
      );
      expect(
        decode(rig.out.toString().trim()),
        perchCustomDeviceJson(
          perchCommand: <String>['/opt/perch/bin/perch'],
          shell: 'project',
          flavor: 'dev',
        ),
      );
    });
  });

  group('setup is idempotent: delete, then add', () {
    test('the three calls in order', () async {
      final rig = Rig();
      expect(await rig.go(<String>['setup']), 0);
      expect(rig.calls.map((c) => c.executable).toSet(), <String>{'flutter'});
      expect(rig.verbs, <String>[
        'config --enable-custom-devices',
        'custom-devices delete',
        'custom-devices add',
      ]);
      expect(
        rig.calls[1].arguments,
        <String>['custom-devices', 'delete', '-d', 'perch'],
      );
    });

    test('Flutter\'s real "not found" on stderr is ignored', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('delete')
            ? failed(1, stderr: notFoundMessage)
            : null,
      );
      expect(await rig.go(<String>['setup']), 0);
      expect(rig.verbs.last, 'custom-devices add');
      expect(rig.err.toString(), isEmpty);
    });

    test('and on stdout', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('delete')
            ? failed(1, stdout: notFoundMessage)
            : null,
      );
      expect(await rig.go(<String>['setup']), 0);
      expect(rig.verbs.last, 'custom-devices add');
    });

    test('the captured message names the id and the config path', () {
      expect(notFoundMessage, contains('Couldn\'t find device with id'));
      expect(notFoundMessage, contains('custom_devices.json'));
    });

    test('a not-found message for perch itself (the id we delete)', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('delete')
            ? failed(
                1,
                stderr: 'Couldn\'t find device with id "perch" in config at '
                    '"/home/me/.config/custom_devices.json"',
              )
            : null,
      );
      expect(await rig.go(<String>['setup']), 0);
    });

    test('any other delete failure exits 1 and nothing is added', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('delete')
            ? failed(1, stderr: 'Could not decode custom devices config: x')
            : null,
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.verbs, <String>[
        'config --enable-custom-devices',
        'custom-devices delete',
      ]);
      expect('${rig.out}${rig.err}', isNotEmpty);
    });

    test('a delete that fails with no output at all exits 1', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('delete') ? failed(2) : null,
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.verbs.last, 'custom-devices delete');
    });

    test('a missing flutter at delete time exits 1 without throwing', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('delete')
            ? throw ProcessException(call.executable, call.arguments, 'x', 2)
            : null,
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.err.toString(), isNotEmpty);
    });

    test('a failing add still exits 1', () async {
      final rig = Rig(
        handler: (call) =>
            call.arguments.contains('add') ? failed(1, stderr: 'bad') : null,
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.verbs.last, 'custom-devices add');
    });

    test('a failing config step stops before the delete', () async {
      final rig = Rig(
        handler: (call) => call.arguments.contains('config') ? failed(1) : null,
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.verbs, <String>['config --enable-custom-devices']);
    });

    test('--print runs nothing at all', () async {
      final rig = Rig();
      expect(await rig.go(<String>['setup', '--print']), 0);
      expect(rig.calls, isEmpty);
    });

    test('the second run replaces the first: the same three calls again',
        () async {
      final rig = Rig();
      await rig.go(<String>['setup']);
      await rig.go(<String>['setup']);
      expect(rig.verbs, <String>[
        'config --enable-custom-devices',
        'custom-devices delete',
        'custom-devices add',
        'config --enable-custom-devices',
        'custom-devices delete',
        'custom-devices add',
      ]);
    });
  });
  group('setup deletes until Flutter finds nothing left', () {
    /// Succeeds [existing] times, then answers with the real not-found.
    ProcessResult? Function(Call) entries(int existing) {
      var deletes = 0;
      return (call) {
        if (!call.arguments.contains('delete')) return null;
        deletes++;
        return deletes <= existing ? ProcessResult(0, 0, '', '') : null;
      };
    }

    int deleteCount(Rig rig) =>
        rig.calls.where((c) => c.arguments.contains('delete')).length;

    for (final existing in <int>[1, 2, 3]) {
      test('$existing existing entries: ${existing + 1} deletes, then add',
          () async {
        final rig = Rig(handler: entries(existing));
        expect(await rig.go(<String>['setup']), 0);
        expect(deleteCount(rig), existing + 1);
        expect(rig.verbs.first, 'config --enable-custom-devices');
        expect(rig.verbs.last, 'custom-devices add');
        expect(rig.verbs.where((v) => v == 'custom-devices add'), hasLength(1));
        for (final c
            in rig.calls.where((c) => c.arguments.contains('delete'))) {
          expect(
              c.arguments, <String>['custom-devices', 'delete', '-d', 'perch']);
        }
        expect(rig.err.toString(), isEmpty);
      });
    }

    test('ten successful deletes and one not-found is still fine', () async {
      final rig = Rig(handler: entries(9));
      expect(await rig.go(<String>['setup']), 0);
      expect(deleteCount(rig), 10);
      expect(rig.verbs.last, 'custom-devices add');
    });

    test('still deleting after 10: exit 1 with a message, nothing added',
        () async {
      final rig = Rig(handler: entries(1000));
      expect(await rig.go(<String>['setup']), 1);
      expect(deleteCount(rig), 10);
      expect(rig.verbs, isNot(contains('custom-devices add')));
      expect(rig.err.toString(), contains('10'));
    });

    const removed = 'The previous perch device was removed; fix the error '
        'above and run `perch setup` again.';

    for (final existing in <int>[1, 3]) {
      test('add fails after $existing deletes: err says it was removed',
          () async {
        final deletes = entries(existing);
        final rig = Rig(
          handler: (call) => call.arguments.contains('add')
              ? failed(1, stderr: 'bad entry')
              : deletes(call),
        );
        expect(await rig.go(<String>['setup']), 1);
        expect(rig.err.toString(), contains('bad entry'));
        expect(rig.err.toString(), contains(removed));
      });
    }

    test('add fails with nothing deleted: no "was removed" line', () async {
      final rig = Rig(
        handler: (call) =>
            call.arguments.contains('add') ? failed(1, stderr: 'bad') : null,
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.err.toString(), isNot(contains('was removed')));
    });

    test('a delete failure other than not-found: no "was removed" line',
        () async {
      var n = 0;
      final rig = Rig(
        handler: (call) {
          if (!call.arguments.contains('delete')) return null;
          n++;
          return n == 1 ? failed(1, stderr: 'config is broken') : null;
        },
      );
      expect(await rig.go(<String>['setup']), 1);
      expect(rig.err.toString(), isNot(contains('was removed')));
    });
  });
}
