import 'dart:math';

import 'package:perch_cli/src/protocol/protocol.dart';
import 'package:test/test.dart';

/// PR2 to PR5: the pairing code, the session token, the links, and the names
/// that become paths. All in `lib/src/protocol/protocol.dart`.
///
/// Pairing code (PR2):
/// - `const String pairingCodeAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'`
///   (31 characters; no `0 O 1 I L`) and `const int pairingCodeLength = 6`;
/// - `String generatePairingCode(Random random)`: six characters, each
///   `pairingCodeAlphabet[random.nextInt(31)]`, drawn in order;
/// - `String? parsePairingCode(String input)`: trims, ignores spaces and
///   hyphens inside, upper-cases; null unless that gives six alphabet
///   characters;
/// - `String formatPairingCode(String code)`: `ABC-234` for display.
///
/// Token (PR3):
/// - `String generateToken(Random random)`: 32 bytes, each `random.nextInt(256)`
///   drawn in order, as unpadded base64url (43 characters);
/// - `bool isWellFormedToken(String)`: exactly such a string;
/// - `bool tokensEqual(String a, String b)`: equal text, compared without
///   stopping at the first difference (not testable; the behaviour is).
///
/// Links (PR5): a host is an IPv4 address or a hostname (letters, digits,
/// dots, hyphens); a port is 1..65535; a code is a valid pairing code.
/// - `class ConnectLink {host, port, code}` (value equality);
/// - `String connectLink({host, port, code})`:
///   `perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X`;
///   `ConnectLink? parseConnectLink(String)`;
/// - `String landingUrl({host, port, code})`:
///   `http://192.168.1.50:8787/c/K7MQ3X`; `ConnectLink? parseLandingUrl(String)`;
/// - the builders throw `ArgumentError` for a bad host, port or code (the code
///   is normalized first: lower case is fine); the parsers return null for
///   anything that is not such a link, and accept a lower-case code.
///
/// Names that become paths (PR1/PR5): `bool isSafeAssetPath(String)`,
/// `bool isSha256Hex(String)`, `bool isSafeProjectId(String)`.
///
/// Shell keys: `bool isValidShellKey(String)`: exactly 8 lower-case hex
/// characters (the key of a generic shell build, `-t<key>` of its version name).
///
/// Install ids: `bool isValidInstallId(String)`: 16..64 characters of
/// `A-Za-z0-9_-` (the random id a shell keeps to be recognised when it pairs
/// again).
///
/// Pairing attempts: `bool isValidAttemptId(String)`: 16..64 characters of
/// `A-Za-z0-9_-` (the id a phone makes once per pairing attempt).
class SeqRandom implements Random {
  SeqRandom(this.values);
  final List<int> values;
  int calls = 0;
  final List<int> asked = <int>[];

  @override
  int nextInt(int max) {
    asked.add(max);
    final value = values[calls++ % values.length];
    return value % max;
  }

  @override
  bool nextBool() => throw UnimplementedError();
  @override
  double nextDouble() => throw UnimplementedError();
}

void main() {
  group('the pairing alphabet', () {
    test('is the 31 characters without the ambiguous ones', () {
      expect(pairingCodeAlphabet, 'ABCDEFGHJKMNPQRSTUVWXYZ23456789');
      expect(pairingCodeAlphabet.length, 31);
      expect(pairingCodeAlphabet.split('').toSet(), hasLength(31));
      expect(pairingCodeLength, 6);
    });

    test('has no 0, O, 1, I, L and no lower case', () {
      for (final bad in '0O1IL'.split('')) {
        expect(pairingCodeAlphabet, isNot(contains(bad)));
      }
      expect(pairingCodeAlphabet, equals(pairingCodeAlphabet.toUpperCase()));
    });
  });

  group('generatePairingCode', () {
    test('six characters from the alphabet', () {
      final code = generatePairingCode(Random(1));
      expect(code, hasLength(6));
      for (final c in code.split('')) {
        expect(pairingCodeAlphabet, contains(c));
      }
    });

    test('draws one nextInt(31) per character, in order', () {
      final random = SeqRandom(<int>[0, 1, 2, 30, 29, 28]);
      expect(generatePairingCode(random), 'ABC' '987');
      expect(random.asked, <int>[31, 31, 31, 31, 31, 31]);
    });

    test('the same random gives the same code', () {
      expect(generatePairingCode(Random(42)), generatePairingCode(Random(42)));
    });

    test('different seeds give different codes (almost always)', () {
      final codes = <String>{
        for (var seed = 0; seed < 50; seed++) generatePairingCode(Random(seed)),
      };
      expect(codes.length, greaterThan(45));
    });

    test('a generated code always parses back to itself', () {
      final random = Random(7);
      for (var i = 0; i < 500; i++) {
        final code = generatePairingCode(random);
        expect(parsePairingCode(code), code);
      }
    });

    test('the secure default is usable', () {
      expect(generatePairingCode(Random.secure()), hasLength(6));
    });
  });

  group('parsePairingCode', () {
    test('a code as generated', () {
      expect(parsePairingCode('K7MQ3X'), 'K7MQ3X');
    });

    test('lower case is accepted and upper-cased', () {
      expect(parsePairingCode('k7mq3x'), 'K7MQ3X');
    });

    test('spaces and hyphens are ignored', () {
      expect(parsePairingCode('K7M-Q3X'), 'K7MQ3X');
      expect(parsePairingCode('K7M Q3X'), 'K7MQ3X');
      expect(parsePairingCode('  k7m-q3x \n'), 'K7MQ3X');
    });

    for (final bad in <String>[
      '',
      'K7MQ3',
      'K7MQ3XA',
      'K7MQ3O',
      'K7MQ30',
      'K7MQ31',
      'K7MQ3I',
      'K7MQ3L',
      'K7MQ3!',
      'K7MQ3é',
      '------',
      'K7M\tQ3X!',
    ]) {
      test('"$bad" is not a code', () {
        expect(parsePairingCode(bad), isNull);
      });
    }

    test('formatPairingCode puts a hyphen in the middle', () {
      expect(formatPairingCode('K7MQ3X'), 'K7M-Q3X');
      expect(parsePairingCode(formatPairingCode('K7MQ3X')), 'K7MQ3X');
    });
  });

  group('tokens', () {
    test('32 bytes as unpadded base64url', () {
      final random = SeqRandom(List<int>.generate(32, (i) => i));
      final token = generateToken(random);
      expect(token, 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8');
      expect(token, hasLength(43));
      expect(random.asked, List<int>.filled(32, 256));
    });

    test('only base64url characters, no padding', () {
      final random = Random(3);
      for (var i = 0; i < 200; i++) {
        final token = generateToken(random);
        expect(token, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
      }
    });

    test('byte values 0 and 255 survive', () {
      expect(generateToken(SeqRandom(<int>[255])), '${'_' * 42}8');
      expect(generateToken(SeqRandom(<int>[0])), 'A' * 43);
    });

    test('two tokens from one random differ', () {
      final random = Random(9);
      expect(generateToken(random), isNot(generateToken(random)));
    });

    test('the secure default is usable', () {
      expect(isWellFormedToken(generateToken(Random.secure())), isTrue);
    });

    test('isWellFormedToken', () {
      expect(isWellFormedToken('AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8'),
          isTrue);
      for (final bad in <String>[
        '',
        'short',
        'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=',
        'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh',
        'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8A',
        'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh+',
        'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh/',
        'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh ',
      ]) {
        expect(isWellFormedToken(bad), isFalse, reason: bad);
      }
    });

    test('tokensEqual', () {
      const a = 'AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8';
      expect(tokensEqual(a, a), isTrue);
      expect(tokensEqual(a, '${a.substring(0, 42)}9'), isFalse);
      expect(tokensEqual(a, '9${a.substring(1)}'), isFalse);
      expect(tokensEqual(a, a.substring(1)), isFalse);
      expect(tokensEqual(a, '${a}x'), isFalse);
      expect(tokensEqual(a, ''), isFalse);
      expect(tokensEqual('', ''), isFalse, reason: 'no token is not a token');
    });
  });

  group('links', () {
    test('the connect link', () {
      expect(
        connectLink(host: '192.168.1.50', port: 8787, code: 'K7MQ3X'),
        'perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X',
      );
    });

    test('the landing URL', () {
      expect(
        landingUrl(host: '192.168.1.50', port: 8787, code: 'K7MQ3X'),
        'http://192.168.1.50:8787/c/K7MQ3X',
      );
    });

    test('a lower-case code is normalized when building', () {
      expect(
        landingUrl(host: '10.0.0.2', port: 1, code: 'k7mq3x'),
        'http://10.0.0.2:1/c/K7MQ3X',
      );
      expect(
        connectLink(host: '10.0.0.2', port: 65535, code: 'k7m-q3x'),
        'perch://connect?host=10.0.0.2&port=65535&code=K7MQ3X',
      );
    });

    test('a hostname works', () {
      expect(
        landingUrl(host: 'dev-laptop.local', port: 8787, code: 'K7MQ3X'),
        'http://dev-laptop.local:8787/c/K7MQ3X',
      );
    });

    test('parsing gives back what was built', () {
      const link =
          ConnectLink(host: '192.168.1.50', port: 8787, code: 'K7MQ3X');
      expect(
        parseConnectLink(
            connectLink(host: link.host, port: link.port, code: link.code)),
        link,
      );
      expect(
        parseLandingUrl(
            landingUrl(host: link.host, port: link.port, code: link.code)),
        link,
      );
    });

    test('a link has value equality', () {
      const a = ConnectLink(host: 'h', port: 1, code: 'K7MQ3X');
      const b = ConnectLink(host: 'h', port: 1, code: 'K7MQ3X');
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(const ConnectLink(host: 'h', port: 2, code: 'K7MQ3X')));
    });

    test('parsers accept a lower-case code, in any query order', () {
      expect(
        parseConnectLink('perch://connect?code=k7mq3x&port=8787&host=10.0.0.2'),
        const ConnectLink(host: '10.0.0.2', port: 8787, code: 'K7MQ3X'),
      );
      expect(
        parseLandingUrl('http://10.0.0.2:8787/c/k7mq3x'),
        const ConnectLink(host: '10.0.0.2', port: 8787, code: 'K7MQ3X'),
      );
    });

    test('parsers ignore extra query parameters', () {
      expect(
        parseConnectLink(
          'perch://connect?host=10.0.0.2&port=8787&code=K7MQ3X&utm=x',
        ),
        isNotNull,
      );
    });

    for (final bad in <String>[
      '',
      'nonsense',
      'http://connect?host=h&port=1&code=K7MQ3X',
      'perch://other?host=h&port=1&code=K7MQ3X',
      'perch://connect',
      'perch://connect?host=h&port=1',
      'perch://connect?host=h&code=K7MQ3X',
      'perch://connect?port=1&code=K7MQ3X',
      'perch://connect?host=h&port=0&code=K7MQ3X',
      'perch://connect?host=h&port=65536&code=K7MQ3X',
      'perch://connect?host=h&port=x&code=K7MQ3X',
      'perch://connect?host=h&port=-1&code=K7MQ3X',
      'perch://connect?host=&port=1&code=K7MQ3X',
      'perch://connect?host=h&port=1&code=SHORT',
      'perch://connect?host=h&port=1&code=K7MQ30',
      'perch://connect?host=a/b&port=1&code=K7MQ3X',
      'perch://connect?host=h%20x&port=1&code=K7MQ3X',
    ]) {
      test('parseConnectLink: "$bad" is null', () {
        expect(parseConnectLink(bad), isNull);
      });
    }

    for (final bad in <String>[
      '',
      'nonsense',
      'https://10.0.0.2:8787/c/K7MQ3X',
      'http://10.0.0.2/c/K7MQ3X',
      'http://10.0.0.2:8787/c/',
      'http://10.0.0.2:8787/c/SHORT',
      'http://10.0.0.2:8787/x/K7MQ3X',
      'http://10.0.0.2:8787/c/K7MQ3X/extra',
      'http://10.0.0.2:0/c/K7MQ3X',
      'http://10.0.0.2:99999/c/K7MQ3X',
      'http://:8787/c/K7MQ3X',
      'http://user@10.0.0.2:8787/c/K7MQ3X',
      'perch://connect?host=h&port=1&code=K7MQ3X',
    ]) {
      test('parseLandingUrl: "$bad" is null', () {
        expect(parseLandingUrl(bad), isNull);
      });
    }

    test('the builders refuse a bad host, port or code', () {
      for (final host in <String>[
        '',
        'a b',
        'a/b',
        'a:b',
        'a?b',
        'a#b',
        'é',
        'a@b'
      ]) {
        expect(
          () => landingUrl(host: host, port: 1, code: 'K7MQ3X'),
          throwsArgumentError,
          reason: 'host "$host"',
        );
        expect(
          () => connectLink(host: host, port: 1, code: 'K7MQ3X'),
          throwsArgumentError,
        );
      }
      for (final port in <int>[0, -1, 65536, 100000]) {
        expect(
          () => landingUrl(host: 'h', port: port, code: 'K7MQ3X'),
          throwsArgumentError,
          reason: 'port $port',
        );
      }
      for (final code in <String>['', 'SHORT', 'K7MQ30', 'K7MQ3XA']) {
        expect(
          () => landingUrl(host: 'h', port: 1, code: code),
          throwsArgumentError,
          reason: 'code "$code"',
        );
        expect(
          () => connectLink(host: 'h', port: 1, code: code),
          throwsArgumentError,
        );
      }
    });
  });

  group('isSafeAssetPath', () {
    test('relative paths with / separators', () {
      for (final path in <String>[
        'a',
        'AssetManifest.bin',
        'fonts/Roboto-Regular.ttf',
        'a/b/c/d.txt',
        'a dir/file name.png',
        'a/.hidden',
        '.hidden',
        'a/b.c.d',
        'ünï/ç.png',
        '...',
        'a/...',
      ]) {
        expect(isSafeAssetPath(path), isTrue, reason: path);
      }
    });

    test('everything that could leave the directory is refused', () {
      for (final path in <String>[
        '',
        '.',
        '..',
        '../a',
        'a/..',
        'a/../b',
        '/a',
        '//a',
        r'\a',
        r'a\b',
        r'..\a',
        'C:/a',
        r'C:\a',
        'c:a',
        'a//b',
        'a/',
        './a',
        'a/./b',
        'a\u0000b',
        'a\nb',
        'a\tb',
        'a\rb',
      ]) {
        expect(isSafeAssetPath(path), isFalse,
            reason: path.replaceAll('\n', r'\n'));
      }
    });

    test('a very long path is refused', () {
      expect(isSafeAssetPath('a' * 1025), isFalse);
      expect(isSafeAssetPath('a' * 200), isTrue);
    });

    test('a percent sign is just a character', () {
      expect(isSafeAssetPath('100%.png'), isTrue);
      expect(isSafeAssetPath('%2e%2e/a'), isTrue,
          reason: 'literal text; it is never decoded as a path');
    });
  });

  group('isSha256Hex and isSafeProjectId', () {
    test('sha256: 64 lowercase hex digits', () {
      const ok =
          '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef';
      expect(isSha256Hex(ok), isTrue);
      for (final bad in <String>[
        '',
        ok.substring(1),
        '${ok}0',
        ok.toUpperCase(),
        'g${ok.substring(1)}',
        ' $ok',
        '$ok\n',
        '../${ok.substring(3)}',
      ]) {
        expect(isSha256Hex(bad), isFalse, reason: bad);
      }
    });

    test('project ids: 1..64 of letters, digits, dot, underscore, hyphen', () {
      for (final id in <String>[
        '3f9a1c2b',
        'my_app-1.0',
        'A',
        'a' * 64,
        '.a',
        'a.'
      ]) {
        expect(isSafeProjectId(id), isTrue, reason: id);
      }
      for (final id in <String>[
        '',
        '.',
        '..',
        'a/b',
        r'a\b',
        'a b',
        'a' * 65,
        'é',
        'a\u0000',
        '../x',
        '...',
      ]) {
        expect(isSafeProjectId(id), isFalse, reason: id);
      }
    });
  });

  group('isValidAttemptId', () {
    test('16 to 64 characters of letters, numbers, underscore and hyphen', () {
      for (final id in <String>[
        'a' * 16,
        'a' * 64,
        'AbC_dEf-0123456789',
        'x7Qk2v9LmN0pRtUwYz_-Ab',
        '0' * 20,
        '-' * 16,
        '_' * 16,
      ]) {
        expect(isValidAttemptId(id), isTrue, reason: id);
      }
    });

    test('nothing else', () {
      for (final id in <String>[
        '',
        'a',
        'a' * 15,
        'a' * 65,
        '${'a' * 63} ',
        ' ${'a' * 16}',
        '${'a' * 15}.',
        '${'a' * 15}/',
        '${'a' * 15}=',
        '${'a' * 15}+',
        '${'a' * 15}\n',
        '${'a' * 15}\u00e9',
        '${'a' * 15}\u0000',
      ]) {
        expect(isValidAttemptId(id), isFalse,
            reason: id.replaceAll('\n', r'\n'));
      }
    });
  });

  group('isValidShellKey', () {
    test('8 lower-case hex characters', () {
      for (final key in <String>[
        '49e1d99b',
        '00000000',
        'ffffffff',
        'a1b2c3d4'
      ]) {
        expect(isValidShellKey(key), isTrue, reason: key);
      }
    });

    test('nothing else', () {
      for (final key in <String>[
        '',
        'a1b2c3d',
        'a1b2c3d45',
        'A1B2C3D4',
        'g1b2c3d4',
        ' a1b2c3d4',
        'a1b2c3d4\n',
        't49e1d99b',
        '49e1d99b49e1d99b',
        'deadbeeg',
      ]) {
        expect(isValidShellKey(key), isFalse,
            reason: key.replaceAll('\n', r'\n'));
      }
    });
  });

  group('isValidInstallId', () {
    test('16..64 of letters, digits, _ and -', () {
      for (final id in <String>[
        'a' * 16,
        'a' * 64,
        'install-0123456789abcdef',
        'Install_ID-0123456789',
        '0123456789012345',
      ]) {
        expect(isValidInstallId(id), isTrue, reason: id);
      }
    });

    test('nothing else', () {
      for (final id in <String>[
        '',
        'a' * 15,
        'a' * 65,
        'install id 0123456789',
        'install/0123456789abc',
        'install.0123456789abc',
        'install-0123456789ab\n',
        ' install-0123456789ab',
        'installé-0123456789ab',
      ]) {
        expect(isValidInstallId(id), isFalse,
            reason: id.replaceAll('\n', r'\n'));
      }
    });
  });
}
