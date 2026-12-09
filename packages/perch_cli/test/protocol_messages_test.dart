import 'dart:convert';
import 'dart:io';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

/// PR1: the messages of the Perch protocol (version 1).
///
/// API (`lib/src/protocol/protocol.dart`, which also exports the codes,
/// tokens and links of protocol_codes_test.dart):
/// - `const int protocolVersion = 1`;
/// - `ProtocolException` (`message`; an `Exception`), thrown by every
///   `fromJson` for anything that is not a valid message;
/// - value classes with `toJson()`, `fromJson(Object? json)` and `==`:
///   `DeviceInfo({model, androidSdk, shellVersionName, installId?})` (`installId`:
///   a random id the shell makes once and keeps in its private files, 16..64
///   characters of `A-Za-z0-9_-`, optional on the wire: absent or JSON null is
///   null and left out of `toJson`; anything else invalid is an error naming
///   `installId`; part of the equality),
///   `PairRequest({code, attemptId, device})` (`attemptId`: the phone's own
///   random id of one pairing attempt, 16..64 characters of `A-Za-z0-9_-`;
///   see `isValidAttemptId`), `PairResponse({token, serverName})`,
///   `FileDigest({sha256, size})`, `AssetEntry({path, sha256, size})`,
///   `SessionManifest({rev, projectId, projectName, engineRev, shellKey?, kernel,
///   assets})`, `DeviceStatus({projectId, rev, state, vmServiceUri, message})`
///   with `enum DeviceState { launcher, syncing, running, error }`;
/// - every JSON object carries `"protocolVersion": 1` first; optional fields
///   that are null are left out (not `null`); unknown fields are ignored; a
///   missing, non-int or other `protocolVersion` is an error naming
///   `protocolVersion`;
/// - the golden files of `test/fixtures/protocol/*.json` are the contract the
///   Kotlin client follows too: `toJson()` equals them, `fromJson()` reads them.
const String sha1 =
    '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';

Map<String, Object?> golden(String name) =>
    jsonDecode(File('test/fixtures/protocol/$name.json').readAsStringSync())
        as Map<String, Object?>;

Map<String, Object?> copy(Map<String, Object?> json) =>
    jsonDecode(jsonEncode(json)) as Map<String, Object?>;

/// The `fromJson` of every message, by name, for the shared negative tests.
final Map<String, Object? Function(Object? json)> readers =
    <String, Object? Function(Object? json)>{
  'pair_request': PairRequest.fromJson,
  'pair_response': PairResponse.fromJson,
  'session_manifest': SessionManifest.fromJson,
  'device_status_running': DeviceStatus.fromJson,
};

Matcher protocolError([Matcher? message]) => throwsA(
      isA<ProtocolException>().having(
        (e) => e.message,
        'message',
        message ?? isNotEmpty,
      ),
    );

final SessionManifest manifest = SessionManifest(
  rev: 3,
  projectId: '3f9a1c2b',
  projectName: 'hello_app',
  engineRev: '371f77202a73',
  shellKey: 'a1b2c3d4',
  kernel: const FileDigest(
    sha256: 'a3f5c1e2b4d6978081726354a3f5c1e2b4d6978081726354a3f5c1e2b4d69780',
    size: 33554432,
  ),
  assets: const <AssetEntry>[
    AssetEntry(path: 'AssetManifest.bin', sha256: sha1, size: 812),
    AssetEntry(
      path: 'fonts/Roboto-Regular.ttf',
      sha256:
          'fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210',
      size: 168260,
    ),
    AssetEntry(
      path: 'images/logo.png',
      sha256:
          '00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff',
      size: 9034,
    ),
  ],
);

void main() {
  test('the protocol version is 1', () {
    expect(protocolVersion, 1);
  });

  group('golden files: toJson gives them, fromJson reads them', () {
    test('pair_request', () {
      final message = PairRequest(
        code: 'K7MQ3X',
        attemptId: 'attempt-0123456789ab',
        device: const DeviceInfo(
          model: 'SM-S936U',
          androidSdk: 36,
          shellVersionName: '3.50.0-perch-371f77202a73-t65d7b7ea',
          installId: 'install-0123456789abcdef',
        ),
      );
      expect(message.toJson(), golden('pair_request'));
      expect(PairRequest.fromJson(golden('pair_request')), message);
    });

    test('pair_response', () {
      const message = PairResponse(
        token: 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8',
        serverName: 'dev-laptop',
      );
      expect(message.toJson(), golden('pair_response'));
      expect(PairResponse.fromJson(golden('pair_response')), message);
    });

    test('session_manifest', () {
      expect(manifest.toJson(), golden('session_manifest'));
      expect(SessionManifest.fromJson(golden('session_manifest')), manifest);
    });

    for (final entry in <String, DeviceStatus>{
      'device_status_launcher': const DeviceStatus(
        projectId: '3f9a1c2b',
        rev: 0,
        state: DeviceState.launcher,
      ),
      'device_status_syncing': const DeviceStatus(
        projectId: '3f9a1c2b',
        rev: 3,
        state: DeviceState.syncing,
        message: 'Downloading 12 of 40 files',
      ),
      'device_status_running': const DeviceStatus(
        projectId: '3f9a1c2b',
        rev: 3,
        state: DeviceState.running,
        vmServiceUri: 'http://192.168.1.50:41234/AbC123dEf4g=/',
      ),
      'device_status_error': const DeviceStatus(
        projectId: '3f9a1c2b',
        rev: 3,
        state: DeviceState.error,
        message: 'Download failed: connection reset',
      ),
    }.entries) {
      test(entry.key, () {
        expect(entry.value.toJson(), golden(entry.key));
        expect(DeviceStatus.fromJson(golden(entry.key)), entry.value);
      });
    }

    test('the optional fields of a status are left out, not null', () {
      final json = const DeviceStatus(
        projectId: 'p',
        rev: 1,
        state: DeviceState.launcher,
      ).toJson();
      expect(json.containsKey('vmServiceUri'), isFalse);
      expect(json.containsKey('message'), isFalse);
    });

    test('protocolVersion comes first in every object', () {
      for (final json in <Map<String, Object?>>[
        golden('pair_request'),
        manifest.toJson(),
        const DeviceStatus(projectId: 'p', rev: 1, state: DeviceState.running)
            .toJson(),
      ]) {
        expect(json.keys.first, 'protocolVersion');
      }
    });

    test('the encoded text is plain JSON', () {
      expect(jsonDecode(jsonEncode(manifest.toJson())), manifest.toJson());
    });

    test('every golden file is LF and ends with a newline', () {
      for (final file
          in Directory('test/fixtures/protocol').listSync().whereType<File>()) {
        final text = file.readAsStringSync();
        expect(text, isNot(contains('\r')), reason: file.path);
        expect(text.endsWith('\n'), isTrue, reason: file.path);
      }
    });
  });

  group('the kind of shell a manifest needs', () {
    // `SessionManifest.shellKind` is 'generic' (the default; absent or null on
    // the wire, and left out of toJson) or 'project' (a project shell: its key
    // is the `-p` fingerprint). `flavor` (String?, 1..64 of A-Za-z0-9_-) is the
    // project shell's flavor, left out when null.
    Map<String, Object?> project() => golden('session_manifest_project');

    test('the project golden file round-trips', () {
      final parsed = SessionManifest.fromJson(project());
      expect(parsed.shellKind, 'project');
      expect(parsed.flavor, 'dev');
      expect(parsed.shellKey, 'a1b2c3d4');
      expect(parsed.toJson(), project());
    });

    test('a generic manifest writes neither field', () {
      final parsed = SessionManifest.fromJson(golden('session_manifest'));
      expect(parsed.shellKind, 'generic');
      expect(parsed.flavor, isNull);
      expect(parsed.toJson(), golden('session_manifest'));
      for (final value in <Object?>[null, 'generic']) {
        final json = copy(golden('session_manifest'))..['shellKind'] = value;
        final again = SessionManifest.fromJson(json);
        expect(again.shellKind, 'generic', reason: '$value');
        expect(again.toJson().containsKey('shellKind'), isFalse);
      }
    });

    test('an unknown kind or a bad flavor is an error naming the field', () {
      for (final value in <Object?>['', 'Project', 'other', 1, true]) {
        expect(
          () => SessionManifest.fromJson(project()..['shellKind'] = value),
          protocolError(contains('shellKind')),
          reason: '$value',
        );
      }
      for (final value in <Object?>['', 'a b', 'a;rm', '`x`', 'a' * 65, 3]) {
        expect(
          () => SessionManifest.fromJson(project()..['flavor'] = value),
          protocolError(contains('flavor')),
          reason: '$value',
        );
      }
    });

    test('appId: the project app, optional, project manifests only', () {
      final parsed = SessionManifest.fromJson(
          project()..['appId'] = 'com.example.app.dev');
      expect(parsed.appId, 'com.example.app.dev');
      expect(parsed.toJson()['appId'], 'com.example.app.dev');
      expect(SessionManifest.fromJson(project()).appId, isNull);
      expect(SessionManifest.fromJson(project()).toJson().containsKey('appId'),
          isFalse);
      expect(parsed, isNot(SessionManifest.fromJson(project())));
    });

    test('an appId that is not an Android package is an error', () {
      for (final value in <Object?>[
        '',
        'app',
        'com..app',
        '.com.app',
        'com.app.',
        'com.1app',
        'com.ex-ample',
        'com.app;end',
        'com.app com',
        'com.a${'a' * 260}',
        7,
      ]) {
        expect(
          () => SessionManifest.fromJson(project()..['appId'] = value),
          protocolError(contains('appId')),
          reason: '$value',
        );
      }
      expect(
        () => SessionManifest.fromJson(
            copy(golden('session_manifest'))..['appId'] = 'com.example.app'),
        protocolError(contains('appId')),
      );
    });

    test('kind and flavor are part of the equality', () {
      final a = SessionManifest.fromJson(project());
      expect(
          SessionManifest.fromJson(project()..remove('shellKind')), isNot(a));
      expect(SessionManifest.fromJson(project()..remove('flavor')), isNot(a));
    });
  });

  group('revisions above 2^31 (epoch milliseconds)', () {
    test('a manifest and a status round-trip them, small ones still parse', () {
      for (final rev in <int>[
        1,
        2147483647,
        2147483648,
        1796722200000,
        9007199254740991,
      ]) {
        final m = SessionManifest.fromJson(
            copy(golden('session_manifest'))..['rev'] = rev);
        expect(m.rev, rev);
        expect(m.toJson()['rev'], rev);
        final s = DeviceStatus.fromJson(
            copy(golden('device_status_running'))..['rev'] = rev);
        expect(s.rev, rev);
        expect(s.toJson()['rev'], rev);
      }
    });

    test('a manifest rev is still an integer of at least 1', () {
      for (final bad in <Object?>[0, -1, 1.5, '1796722200000']) {
        expect(
          () => SessionManifest.fromJson(
              copy(golden('session_manifest'))..['rev'] = bad),
          protocolError(contains('rev')),
        );
      }
    });
  });

  group('value equality', () {
    test('equal messages are equal, with equal hash codes', () {
      final a = SessionManifest.fromJson(golden('session_manifest'));
      final b = SessionManifest.fromJson(golden('session_manifest'));
      expect(a, b);
      expect(a.hashCode, b.hashCode);
    });

    test('a different field is a different message', () {
      final json = copy(golden('session_manifest'))..['rev'] = 4;
      expect(SessionManifest.fromJson(json), isNot(manifest));
      final other = copy(golden('session_manifest'));
      ((other['assets']! as List).first as Map<String, Object?>)['size'] = 1;
      expect(SessionManifest.fromJson(other), isNot(manifest));
    });

    test('the order of the assets matters', () {
      final json = copy(golden('session_manifest'));
      final assets = (json['assets']! as List).reversed.toList();
      json['assets'] = assets;
      expect(SessionManifest.fromJson(json), isNot(manifest));
    });
  });

  group('protocolVersion', () {
    for (final name in readers.keys) {
      final read = readers[name]!;
      test('$name: missing is an error naming it', () {
        final json = copy(golden(name))..remove('protocolVersion');
        expect(() => read(json), protocolError(contains('protocolVersion')));
      });

      for (final bad in <Object?>[0, 2, 99, -1, '1', 1.5, null, true]) {
        test('$name: $bad is an error', () {
          final json = copy(golden(name))..['protocolVersion'] = bad;
          expect(() => read(json), protocolError(contains('protocolVersion')));
        });
      }

      test('$name: not an object is an error', () {
        for (final bad in <Object?>[null, 1, 'x', <Object?>[], true]) {
          expect(() => read(bad), protocolError(), reason: '$bad');
        }
      });

      test('$name: unknown fields are ignored', () {
        final json = copy(golden(name))..['somethingNew'] = <String>['x'];
        expect(() => read(json), returnsNormally);
      });
    }

    test('an unsupported version says which', () {
      final json = copy(golden('pair_request'))..['protocolVersion'] = 7;
      expect(() => PairRequest.fromJson(json), protocolError(contains('7')));
    });
  });

  group('PairRequest and PairResponse', () {
    test('a missing or mistyped field is an error naming it', () {
      for (final field in <String>['code', 'attemptId', 'device']) {
        final json = copy(golden('pair_request'))..remove(field);
        expect(
            () => PairRequest.fromJson(json), protocolError(contains(field)));
      }
      for (final field in <String>['model', 'androidSdk', 'shellVersionName']) {
        final json = copy(golden('pair_request'));
        (json['device']! as Map<String, Object?>).remove(field);
        expect(
            () => PairRequest.fromJson(json), protocolError(contains(field)));
      }
      for (final field in <String>['token', 'serverName']) {
        final json = copy(golden('pair_response'))..remove(field);
        expect(
          () => PairResponse.fromJson(json),
          protocolError(contains(field)),
        );
      }
    });

    test('installId is optional: absent or null is unknown, and left out', () {
      for (final edit in <void Function(Map<String, Object?>)>[
        (device) => device.remove('installId'),
        (device) => device['installId'] = null,
      ]) {
        final json = copy(golden('pair_request'));
        edit(json['device']! as Map<String, Object?>);
        final parsed = PairRequest.fromJson(json);
        expect(parsed.device.installId, isNull);
        expect(
          (parsed.toJson()['device']! as Map<String, Object?>)
              .containsKey('installId'),
          isFalse,
        );
        expect(parsed.device.model, 'SM-S936U');
      }
    });

    test('installId must be 16..64 of A-Za-z0-9_- when present', () {
      for (final value in <Object?>[
        '',
        'short',
        'a' * 15,
        'a' * 65,
        'install id 0123456789',
        'install/0123456789abc',
        'install.0123456789abc',
        'install-0123456789ab\n',
        'installé-0123456789ab',
        7,
        true,
        <String>['install-0123456789abcdef'],
      ]) {
        final json = copy(golden('pair_request'));
        (json['device']! as Map<String, Object?>)['installId'] = value;
        expect(() => PairRequest.fromJson(json),
            protocolError(contains('installId')),
            reason: '$value');
      }
      for (final good in <String>[
        'a' * 16,
        'a' * 64,
        'Install_ID-0123456789'
      ]) {
        final json = copy(golden('pair_request'));
        (json['device']! as Map<String, Object?>)['installId'] = good;
        expect(PairRequest.fromJson(json).device.installId, good);
      }
    });

    test('a different installId is a different request', () {
      final a = PairRequest.fromJson(golden('pair_request'));
      final json = copy(golden('pair_request'));
      (json['device']! as Map<String, Object?>)['installId'] =
          'another-install-id-0001';
      expect(PairRequest.fromJson(json), isNot(a));
      final none = copy(golden('pair_request'));
      (none['device']! as Map<String, Object?>).remove('installId');
      expect(PairRequest.fromJson(none), isNot(a));
    });

    test('the types are checked', () {
      expect(
        () => PairRequest.fromJson(copy(golden('pair_request'))..['code'] = 7),
        protocolError(contains('code')),
      );
      final sdk = copy(golden('pair_request'));
      (sdk['device']! as Map<String, Object?>)['androidSdk'] = '36';
      expect(() => PairRequest.fromJson(sdk),
          protocolError(contains('androidSdk')));
      expect(
        () => PairResponse.fromJson(
          copy(golden('pair_response'))..['token'] = <String>[],
        ),
        protocolError(contains('token')),
      );
    });

    test('attemptId must be a string', () {
      for (final value in <Object?>[
        7,
        null,
        true,
        <String>['x'],
        1.5
      ]) {
        expect(
          () => PairRequest.fromJson(
              copy(golden('pair_request'))..['attemptId'] = value),
          protocolError(contains('attemptId')),
          reason: '$value',
        );
      }
    });

    test('attemptId is 16 to 64 characters of letters, numbers, _ and -', () {
      for (final bad in <String>[
        '',
        'short',
        'a' * 15,
        'a' * 65,
        'attempt 0123456789ab',
        'attempt/0123456789ab',
        'attempt.0123456789ab',
        'attempt=0123456789ab',
        'attempt-0123456789\u00e9',
        'attempt-0123456789a\n',
        '../../../../etc/passwd',
      ]) {
        expect(
          () => PairRequest.fromJson(
              copy(golden('pair_request'))..['attemptId'] = bad),
          protocolError(contains('attemptId')),
          reason: '"$bad"',
        );
      }
      for (final good in <String>[
        'a' * 16,
        'a' * 64,
        'AbC_dEf-0123456789',
        'Zz9_-Zz9_-Zz9_-Zz9_-',
        'x7Qk2v9LmN0pRtUwYz_-Ab',
      ]) {
        expect(
          PairRequest.fromJson(
                  copy(golden('pair_request'))..['attemptId'] = good)
              .attemptId,
          good,
        );
      }
    });

    test('the attempt id is in the JSON, as given', () {
      const message = PairRequest(
        code: 'K7MQ3X',
        attemptId: 'AbC_dEf-0123456789',
        device: DeviceInfo(model: 'm', androidSdk: 30, shellVersionName: 'v'),
      );
      expect(message.toJson()['attemptId'], 'AbC_dEf-0123456789');
    });

    test('a different attempt id is a different request', () {
      final a = PairRequest.fromJson(golden('pair_request'));
      final b = PairRequest.fromJson(
          copy(golden('pair_request'))..['attemptId'] = 'another-attempt-0001');
      expect(a, isNot(b));
    });

    test('an empty code, token or server name is an error', () {
      expect(
        () => PairRequest.fromJson(copy(golden('pair_request'))..['code'] = ''),
        protocolError(contains('code')),
      );
      expect(
        () => PairResponse.fromJson(
            copy(golden('pair_response'))..['token'] = ''),
        protocolError(contains('token')),
      );
    });

    test('the code is not judged by the message: the server decides', () {
      final json = copy(golden('pair_request'))..['code'] = 'not a code';
      expect(PairRequest.fromJson(json).code, 'not a code');
    });
  });

  group('SessionManifest', () {
    SessionManifest read(void Function(Map<String, Object?> json) edit) {
      final json = copy(golden('session_manifest'));
      edit(json);
      return SessionManifest.fromJson(json);
    }

    Matcher bad(String field) => protocolError(contains(field));

    test('shellKey: the 8-hex key of the generic shell the project needs', () {
      // Golden file has it; manifests stored before it was added have none.
      expect(manifest.shellKey, 'a1b2c3d4');
      expect(SessionManifest.fromJson(golden('session_manifest')).shellKey,
          'a1b2c3d4');
      expect(manifest.toJson()['shellKey'], 'a1b2c3d4');
    });

    test('shellKey may be absent or null: unknown, and left out again', () {
      for (final edit in <void Function(Map<String, Object?>)>[
        (j) => j.remove('shellKey'),
        (j) => j['shellKey'] = null,
      ]) {
        final parsed = read(edit);
        expect(parsed.shellKey, isNull);
        expect(parsed.toJson().containsKey('shellKey'), isFalse);
        expect(parsed.rev, 3, reason: 'the rest is read as always');
      }
    });

    test('shellKey must be 8 lower-case hex characters when present', () {
      for (final value in <Object?>[
        '',
        'abc',
        'a1b2c3d',
        'a1b2c3d45',
        'A1B2C3D4',
        'g1b2c3d4',
        'a1b2c3d ',
        7,
        true,
        <String>['a1b2c3d4'],
      ]) {
        expect(() => read((j) => j['shellKey'] = value), bad('shellKey'),
            reason: '$value');
      }
      for (final good in <String>['00000000', 'ffffffff', '49e1d99b']) {
        expect(read((j) => j['shellKey'] = good).shellKey, good);
      }
    });

    test('a different shellKey is a different manifest', () {
      final a = SessionManifest.fromJson(golden('session_manifest'));
      final b = read((j) => j['shellKey'] = 'deadbeef');
      expect(a, isNot(b));
      expect(read((j) => j.remove('shellKey')), isNot(a));
    });

    test('required fields', () {
      for (final field in <String>[
        'rev',
        'projectId',
        'projectName',
        'engineRev',
        'kernel',
        'assets',
      ]) {
        expect(() => read((j) => j.remove(field)), bad(field), reason: field);
      }
    });

    test('rev is an int of at least 1', () {
      for (final value in <Object?>[0, -3, '3', 3.5, null]) {
        expect(() => read((j) => j['rev'] = value), bad('rev'),
            reason: '$value');
      }
      expect(read((j) => j['rev'] = 1).rev, 1);
    });

    test('names are not empty', () {
      for (final field in <String>['projectId', 'projectName', 'engineRev']) {
        expect(() => read((j) => j[field] = ''), bad(field), reason: field);
        expect(() => read((j) => j[field] = 4), bad(field), reason: field);
      }
    });

    test('a project id is a safe name (it becomes a directory)', () {
      for (final id in <String>[
        '..',
        '.',
        'a/b',
        r'a\b',
        '../x',
        ' ',
        'a b',
        'x' * 65,
      ]) {
        expect(() => read((j) => j['projectId'] = id), bad('projectId'),
            reason: id);
      }
      for (final id in <String>['3f9a1c2b', 'my_app-1.0', 'A']) {
        expect(read((j) => j['projectId'] = id).projectId, id);
      }
    });

    test('the kernel digest', () {
      for (final value in <Object?>[null, 'x', <String>[]]) {
        expect(() => read((j) => j['kernel'] = value), bad('kernel'));
      }
      expect(
        () => read((j) => j['kernel'] = <String, Object?>{}),
        protocolError(),
      );
      expect(
        () => read(
            (j) => (j['kernel']! as Map<String, Object?>)['sha256'] = 'abc'),
        bad('sha256'),
      );
      expect(
        () => read((j) => (j['kernel']! as Map<String, Object?>)['size'] = -1),
        bad('size'),
      );
    });

    test('sha256 is 64 lowercase hex digits', () {
      for (final digest in <String>[
        '',
        'abc',
        '${sha1}0',
        sha1.substring(1),
        sha1.toUpperCase(),
        'g${sha1.substring(1)}',
      ]) {
        expect(
          () => read((j) => ((j['assets']! as List).first
              as Map<String, Object?>)['sha256'] = digest),
          bad('sha256'),
          reason: digest,
        );
      }
    });

    test('sizes are non-negative ints', () {
      for (final size in <Object?>[-1, 1.5, '3', null]) {
        expect(
          () => read((j) => ((j['assets']! as List).first
              as Map<String, Object?>)['size'] = size),
          bad('size'),
          reason: '$size',
        );
      }
      expect(
        read((j) => ((j['assets']! as List).first
            as Map<String, Object?>)['size'] = 0).assets.first.size,
        0,
      );
    });

    test('assets must be a list of objects', () {
      for (final value in <Object?>[
        null,
        'x',
        3,
        <Object?>[1],
        <Object?>['a']
      ]) {
        expect(() => read((j) => j['assets'] = value), bad('assets'));
      }
    });

    test('no assets is fine', () {
      expect(read((j) => j['assets'] = <Object?>[]).assets, isEmpty);
    });

    test('unsafe asset paths are refused', () {
      for (final path in <String>[
        '',
        '../x',
        'a/../x',
        '/etc/passwd',
        r'a\b',
        r'C:\x',
        'C:/x',
        'a//b',
        'a/./b',
        './a',
        'a/',
        'a\u0000b',
        'a\nb',
      ]) {
        expect(
          () => read((j) => ((j['assets']! as List).first
              as Map<String, Object?>)['path'] = path),
          protocolError(contains('path')),
          reason: path,
        );
      }
    });

    test('two assets with one path are refused', () {
      expect(
        () => read((j) {
          final assets = j['assets']! as List;
          (assets[1] as Map<String, Object?>)['path'] = 'AssetManifest.bin';
        }),
        protocolError(contains('AssetManifest.bin')),
      );
    });

    test('paths may have spaces, dots in names and unicode', () {
      final m = read((j) => ((j['assets']! as List).first
          as Map<String, Object?>)['path'] = 'a dir/file.name.v2/ünï.png');
      expect(m.assets.first.path, 'a dir/file.name.v2/ünï.png');
    });
  });

  group('DeviceStatus', () {
    DeviceStatus read(void Function(Map<String, Object?> json) edit) {
      final json = copy(golden('device_status_running'));
      edit(json);
      return DeviceStatus.fromJson(json);
    }

    test('every state, by name', () {
      for (final state in DeviceState.values) {
        expect(read((j) => j['state'] = state.name).state, state);
      }
      expect(
        DeviceState.values.map((s) => s.name),
        <String>['launcher', 'syncing', 'running', 'error'],
      );
    });

    test('an unknown or mistyped state is an error', () {
      for (final value in <Object?>['stopped', 'RUNNING', '', 1, null]) {
        expect(() => read((j) => j['state'] = value),
            protocolError(contains('state')),
            reason: '$value');
      }
    });

    test('required fields', () {
      for (final field in <String>['projectId', 'rev', 'state']) {
        expect(
            () => read((j) => j.remove(field)), protocolError(contains(field)));
      }
    });

    test('rev is a non-negative int (0: no session yet)', () {
      expect(read((j) => j['rev'] = 0).rev, 0);
      for (final value in <Object?>[-1, '3', 1.5, null]) {
        expect(() => read((j) => j['rev'] = value),
            protocolError(contains('rev')));
      }
    });

    test('vmServiceUri is an http(s) or ws(s) URL', () {
      for (final uri in <String>[
        'http://192.168.1.50:41234/AbC=/',
        'https://host/x/',
        'ws://192.168.1.50:41234/AbC=/ws',
        'wss://host/x/ws',
      ]) {
        expect(read((j) => j['vmServiceUri'] = uri).vmServiceUri, uri);
      }
      for (final uri in <Object?>[
        '',
        'not a url',
        'ftp://host/',
        'file:///x',
        '/relative/path',
        5,
      ]) {
        expect(() => read((j) => j['vmServiceUri'] = uri),
            protocolError(contains('vmServiceUri')),
            reason: '$uri');
      }
    });

    test('message is a string when present', () {
      expect(read((j) => j['message'] = 'hi').message, 'hi');
      expect(() => read((j) => j['message'] = 4),
          protocolError(contains('message')));
    });

    test('an explicit null is the same as absent', () {
      final status = read((j) {
        j['message'] = null;
        j['vmServiceUri'] = null;
      });
      expect(status.message, isNull);
      expect(status.vmServiceUri, isNull);
    });
  });

  group('ProtocolException', () {
    test('is an Exception whose text carries the message', () {
      try {
        PairRequest.fromJson('nope');
        fail('should have thrown');
      } on ProtocolException catch (e) {
        expect(e, isA<Exception>());
        expect(e.toString(), contains(e.message));
      }
    });
  });
}
