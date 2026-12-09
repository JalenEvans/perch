import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/perch_cli.dart';
import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

import 'support/serve_rig.dart';
import 'support/shell_rig.dart' show noDirectories, noFiles;

/// `perch doctor` and the Wi-Fi launcher: when `<HOME>/.perch/serve.json`
/// exists, an eighth check named `Wi-Fi` follows the seven others (an optional
/// feature, so it is never a FAIL):
/// - the server answers on the control port and at least one phone is paired:
///   `PASS  Wi-Fi: ...`, naming the paired phones (their models);
/// - the server answers but nobody is paired: `WARN`, hint `Fix: ...` with
///   `Perch on your phone`;
/// - the file is there but nothing answers (a `perch serve` that died, a wrong
///   secret): `WARN`, hint with ``perch serve``.
/// Without a `serve.json` the output has no `Wi-Fi` line at all (the doctor
/// is exactly what it was).
Future<(int, String)> doctor(String home) async {
  final out = StringBuffer();
  final code = await run(
    <String>['doctor'],
    runner: (e, a) async => ProcessResult(0, 1, '', 'not available'),
    out: out,
    err: StringBuffer(),
    operatingSystem: 'macos',
    listDir: noDirectories,
    fileExists: noFiles,
    readFile: (path) => null,
    environment: <String, String>{'HOME': home},
    projectDir: home,
    doctorTimeout: const Duration(seconds: 5),
  ).timeout(const Duration(seconds: 30));
  return (code, out.toString());
}

String? line(String text) {
  for (final l in text.split('\n')) {
    if (RegExp(r'^(PASS|WARN|FAIL)  Wi-Fi: ').hasMatch(l)) return l;
  }
  return null;
}

String? hint(String text) {
  final lines = text.split('\n');
  final at = lines.indexWhere((l) => l == line(text));
  if (at == -1 || at + 1 >= lines.length) return null;
  return lines[at + 1].startsWith('      Fix: ') ? lines[at + 1] : null;
}

void main() {
  late Directory tmp;
  late String home;
  setUp(() {
    tmp = Directory.systemTemp.createTempSync('perch_doctor_wifi_');
    home = '${tmp.path}/home';
    Directory(home).createSync(recursive: true);
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  Future<ServeRig> serving() =>
      ServeRig.start(stateFile: '$home/.perch/serve.json');

  test('no serve.json: no Wi-Fi line', () async {
    final (_, text) = await doctor(home);
    expect(line(text), isNull);
    expect(text, isNot(contains('Wi-Fi')));
  });

  test('a server with a paired phone: PASS, naming it', () async {
    final rig = await serving();
    await rig.pair(model: 'SM-S936U');
    final (_, text) = await doctor(home);
    expect(line(text), isNotNull, reason: text);
    expect(line(text)!.substring(0, 4), 'PASS');
    expect(line(text), contains('SM-S936U'));
  });

  // The model is the phone's own text: shown without control or bidi
  // characters (sanitizeForTerminal), whether it paired just now or sits in a
  // hand-edited devices file.
  final hostile = 'SM-\x1b[31mS936U${String.fromCharCode(0x202e)}\x07';
  const clean = 'SM-?[31mS936U??';

  test('a phone model with control characters is printed sanitized', () async {
    final rig = await serving();
    await rig.pair(model: hostile);
    final (_, text) = await doctor(home);
    expect(line(text), contains('paired: $clean'));
    expect(text, isNot(contains('\x1b')));
    expect(text, isNot(contains(String.fromCharCode(0x202e))));
    expect(text, isNot(contains('\x07')));
  });

  test('so is one from a hand-edited devices file', () async {
    final first = await serving();
    await first.pair();
    await first.server.close();
    final file = File(first.devicesFile);
    final json = jsonDecode(file.readAsStringSync()) as Map<String, Object?>;
    ((json['devices']! as List).single as Map<String, Object?>)['model'] =
        hostile;
    file.writeAsStringSync(jsonEncode(json));
    await ServeRig.start(
      stateFile: '$home/.perch/serve.json',
      devicesFile: first.devicesFile,
    );
    final (_, text) = await doctor(home);
    expect(line(text), contains('paired: $clean'));
    expect(text, isNot(contains('\x1b')));
  });

  test('several phones are all named', () async {
    final rig = await serving();
    await rig.pair(model: 'phone-a');
    await rig.pair(model: 'phone-b');
    final (_, text) = await doctor(home);
    expect(line(text), contains('phone-a'));
    expect(line(text), contains('phone-b'));
  });

  test('a server nobody has paired with: WARN, open Perch on the phone',
      () async {
    await serving();
    final (_, text) = await doctor(home);
    expect(line(text)!.substring(0, 4), 'WARN');
    expect(hint(text), contains('Perch on your phone'));
  });

  test('a serve.json nothing answers on: WARN, run perch serve', () async {
    final rig = await serving();
    final port = rig.server.controlPort;
    final secret = rig.server.controlSecret;
    await rig.server.close();
    File('$home/.perch/serve.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"port": $port, "secret": "$secret"}');
    final (_, text) = await doctor(home);
    expect(line(text)!.substring(0, 4), 'WARN');
    expect(hint(text), contains('`perch serve`'));
  });

  test('a serve.json with the wrong secret: WARN', () async {
    final rig = await serving();
    File('$home/.perch/serve.json').writeAsStringSync(
      '{"port": ${rig.server.controlPort}, "secret": "wrong"}',
    );
    final (_, text) = await doctor(home);
    expect(line(text)!.substring(0, 4), 'WARN');
    expect(hint(text), isNotNull);
  });

  test('a broken serve.json is the same as none', () async {
    File('$home/.perch/serve.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('not json');
    final (_, text) = await doctor(home);
    expect(line(text), isNull);
  });

  test('it comes after the seven checks', () async {
    final rig = await serving();
    await rig.pair();
    final (_, withWifi) = await doctor(home);
    final lines = withWifi.split('\n');
    final wifi = lines.indexWhere((l) => l.contains('Wi-Fi: '));
    final android = lines.indexWhere((l) => l.contains('Android SDK: '));
    expect(android, greaterThan(-1));
    expect(wifi, greaterThan(android));

    expect(line(withWifi)!.substring(0, 4), isNot('FAIL'));
  });

  test('never prints a token or the secret', () async {
    final rig = await serving();
    final token = await rig.pair();
    final (_, text) = await doctor(home);
    expect(text, isNot(contains(token)));
    expect(text, isNot(contains(rig.server.controlSecret)));
  });

  test('a paired phone with a status is still just named', () async {
    final rig = await serving();
    final token = await rig.pair();
    await rig.postStatus(
      token,
      const DeviceStatus(projectId: 'p', rev: 1, state: DeviceState.launcher),
    );
    final (_, text) = await doctor(home);
    expect(line(text)!.substring(0, 4), 'PASS');
  });
}
