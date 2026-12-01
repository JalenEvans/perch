import 'package:perch_protocol/perch_protocol.dart';
import 'package:test/test.dart';

Map<String, Object?> validJson() => <String, Object?>{
      'protocolVersion': 1,
      'platform': 'android',
      'shellMode': 'jit',
      'flutterVersion': '3.50.0',
      'shellVersion': '0.1.0',
    };

Hello hello({
  int protocolVersion = 1,
  DevicePlatform platform = DevicePlatform.android,
  ShellMode shellMode = ShellMode.jit,
  String flutterVersion = '3.50.0',
  String shellVersion = '0.1.0',
}) =>
    Hello(
      protocolVersion: protocolVersion,
      platform: platform,
      shellMode: shellMode,
      flutterVersion: flutterVersion,
      shellVersion: shellVersion,
    );

Matcher protocolErrorOn(String field) => throwsA(
      isA<ProtocolException>().having((e) => e.field, 'field', field),
    );

void main() {
  test('kProtocolVersion is 1', () {
    expect(kProtocolVersion, 1);
  });

  group('P1 round trip', () {
    for (final platform in DevicePlatform.values) {
      test('${platform.name} survives toJson/fromJson with equality', () {
        final original =
            hello(platform: platform, shellMode: ShellMode.interpreter);
        final copy = Hello.fromJson(original.toJson());
        expect(copy, original);
        expect(copy.hashCode, original.hashCode);
      });
    }
  });

  group('P2 toJson', () {
    test('emits the exact literal map', () {
      expect(hello().toJson(), validJson());
    });

    test('ios + interpreter wire names', () {
      expect(
        hello(platform: DevicePlatform.ios, shellMode: ShellMode.interpreter)
            .toJson(),
        <String, Object?>{
          ...validJson(),
          'platform': 'ios',
          'shellMode': 'interpreter',
        },
      );
    });
  });

  group('P3 missing field', () {
    for (final key in validJson().keys) {
      test('missing $key', () {
        final json = validJson()..remove(key);
        expect(() => Hello.fromJson(json), protocolErrorOn(key));
      });
    }
  });

  group('P4 wrong type', () {
    final cases = <String, Object?>{
      'protocolVersion': '1',
      'platform': 5,
      'shellMode': true,
      'flutterVersion': 3,
      'shellVersion': null,
    };
    cases.forEach((key, bad) {
      test('$key = $bad', () {
        final json = validJson()..[key] = bad;
        expect(() => Hello.fromJson(json), protocolErrorOn(key));
      });
    });
  });

  group('P4b VM number and unknown-key edge cases', () {
    test('protocolVersion 1.0 (a double) is rejected', () {
      final json = validJson()..['protocolVersion'] = 1.0;
      expect(() => Hello.fromJson(json), protocolErrorOn('protocolVersion'));
    });

    test('unknown extra keys are ignored', () {
      final json = validJson()
        ..['futureField'] = 'x'
        ..['another'] = <String, Object?>{'a': 1};
      expect(Hello.fromJson(json), hello());
    });
  });

  group('P5 platform', () {
    test('unknown platform rejected', () {
      final json = validJson()..['platform'] = 'windows';
      expect(() => Hello.fromJson(json), protocolErrorOn('platform'));
    });
    test('ios accepted', () {
      final json = validJson()..['platform'] = 'ios';
      expect(Hello.fromJson(json).platform, DevicePlatform.ios);
    });
  });

  group('P6 shellMode', () {
    test('unknown shellMode rejected', () {
      final json = validJson()..['shellMode'] = 'aot';
      expect(() => Hello.fromJson(json), protocolErrorOn('shellMode'));
    });
    test('interpreter accepted', () {
      final json = validJson()..['shellMode'] = 'interpreter';
      expect(Hello.fromJson(json).shellMode, ShellMode.interpreter);
    });
  });

  group('ProtocolException', () {
    test('carries a message', () {
      final json = validJson()..remove('platform');
      expect(
        () => Hello.fromJson(json),
        throwsA(isA<ProtocolException>()
            .having((e) => e.message, 'message', isNotEmpty)),
      );
    });
  });

  group('P7 isCompatible', () {
    final table = <List<Object>>[
      // [a, b, expected]
      [hello(), hello(), true],
      [hello(protocolVersion: 1), hello(protocolVersion: 2), false],
      [
        hello(),
        hello(
          platform: DevicePlatform.ios,
          shellMode: ShellMode.interpreter,
          flutterVersion: '9.9.9',
          shellVersion: '7.7.7',
        ),
        true,
      ],
      [
        hello(protocolVersion: 2),
        hello(
          protocolVersion: 3,
          platform: DevicePlatform.ios,
        ),
        false,
      ],
    ];

    for (var i = 0; i < table.length; i++) {
      final a = table[i][0] as Hello;
      final b = table[i][1] as Hello;
      final expected = table[i][2] as bool;
      test('case $i: $expected (both orders)', () {
        expect(isCompatible(a, b), expected);
        expect(isCompatible(b, a), expected);
      });
    }
  });
}
