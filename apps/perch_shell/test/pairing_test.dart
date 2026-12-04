import 'package:flutter_test/flutter_test.dart';
import 'package:perch_shell/src/pairing.dart';

/// Pairing codes and links, on the phone's side (`lib/src/pairing.dart`; pure
/// Dart, no packages: the shell cannot import perch_cli). The same rules as the
/// CLI's `protocol_codes_test.dart` and the Kotlin `ConnectLinkTest`.
///
/// Pinned API:
/// - `const String kPairingAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789'` and
///   `const int kPairingCodeLength = 6`;
/// - `String? normalizePairingCode(String input)`: trims, ignores spaces and
///   hyphens, upper-cases; null unless that is six alphabet characters;
/// - `String formatPairingCode(String code)`: `K7M-Q3X`;
/// - `String formatCodeInput(String raw)`: what the code field shows while the
///   user types or pastes: upper case, every character that is not in the
///   alphabet dropped (so `0 O 1 I L`, spaces and hyphens too), at most six
///   characters, and a hyphen after the third when there is a fourth:
///   `k7` -> `K7`, `k7m` -> `K7M`, `k7mq` -> `K7M-Q`, `k7mq3xzz` -> `K7M-Q3X`;
/// - `class ConnectLink` (`host`, `port`, `code`, value equality, const
///   constructor with named required parameters) and
///   `ConnectLink? parseConnectLink(String text)`: the text trimmed, then
///   `perch://connect?host=<h>&port=<p>&code=<c>` (any query order, extra
///   parameters ignored) or the landing URL `http://<h>:<p>/c/<CODE>`; a host
///   is letters, numbers, dots and hyphens, a port is 1..65535, the code goes
///   through `normalizePairingCode`; anything else is null, never an exception.
void main() {
  group('the alphabet', () {
    test('is the 31 unambiguous characters', () {
      expect(kPairingAlphabet, 'ABCDEFGHJKMNPQRSTUVWXYZ23456789');
      expect(kPairingAlphabet.length, 31);
      expect(kPairingAlphabet.split('').toSet().length, 31);
      expect(kPairingCodeLength, 6);
      for (final c in '0O1IL'.split('')) {
        expect(kPairingAlphabet.contains(c), isFalse, reason: c);
      }
    });
  });

  group('normalizePairingCode', () {
    test('a code as shown', () {
      expect(normalizePairingCode('K7MQ3X'), 'K7MQ3X');
      expect(normalizePairingCode('K7M-Q3X'), 'K7MQ3X');
    });

    test('lower case, spaces, hyphens and surrounding white space', () {
      expect(normalizePairingCode('k7mq3x'), 'K7MQ3X');
      expect(normalizePairingCode('K7M Q3X'), 'K7MQ3X');
      expect(normalizePairingCode('  k7m-q3x \n'), 'K7MQ3X');
    });

    test('what is not a code is null', () {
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
        expect(normalizePairingCode(bad), isNull, reason: '"$bad"');
      }
    });

    test('every alphabet character is accepted', () {
      for (final c in kPairingAlphabet.split('')) {
        expect(normalizePairingCode(c * 6), c * 6);
      }
    });
  });

  group('formatPairingCode', () {
    test('puts a hyphen in the middle, and parses back', () {
      expect(formatPairingCode('K7MQ3X'), 'K7M-Q3X');
      expect(normalizePairingCode(formatPairingCode('K7MQ3X')), 'K7MQ3X');
    });
  });

  group('formatCodeInput', () {
    test('grows as the user types', () {
      expect(formatCodeInput(''), '');
      expect(formatCodeInput('k'), 'K');
      expect(formatCodeInput('k7'), 'K7');
      expect(formatCodeInput('k7m'), 'K7M');
      expect(formatCodeInput('k7mq'), 'K7M-Q');
      expect(formatCodeInput('k7mq3'), 'K7M-Q3');
      expect(formatCodeInput('k7mq3x'), 'K7M-Q3X');
    });

    test('stops at six characters', () {
      expect(formatCodeInput('k7mq3xzz'), 'K7M-Q3X');
      expect(formatCodeInput('K7MQ3XABCDEF'), 'K7M-Q3X');
    });

    test('drops what is not in the alphabet', () {
      expect(formatCodeInput('o0l1i'), '');
      expect(formatCodeInput('k0o7l1m'), 'K7M');
      expect(formatCodeInput('k7!m@q#3\$x'), 'K7M-Q3X');
      expect(formatCodeInput('k7é'), 'K7');
    });

    test('takes a shown code, with or without its hyphen and spaces', () {
      expect(formatCodeInput('K7M-Q3X'), 'K7M-Q3X');
      expect(formatCodeInput(' k7m q3x '), 'K7M-Q3X');
      expect(formatCodeInput('K7M-'), 'K7M');
    });

    test('is idempotent', () {
      for (final raw in <String>['k7mq3x', 'k7', 'zzzzzzzzz', 'a-b-c-d']) {
        final once = formatCodeInput(raw);
        expect(formatCodeInput(once), once, reason: raw);
      }
    });

    test('a full result always parses', () {
      expect(normalizePairingCode(formatCodeInput('k7mq3x')), 'K7MQ3X');
    });
  });

  group('parseConnectLink', () {
    const link = ConnectLink(host: '192.168.1.50', port: 8787, code: 'K7MQ3X');

    test('the connect link', () {
      expect(
        parseConnectLink(
            'perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X'),
        link,
      );
    });

    test('in any query order, with a lower-case code', () {
      expect(
        parseConnectLink('perch://connect?code=k7mq3x&port=8787&host=10.0.0.2'),
        const ConnectLink(host: '10.0.0.2', port: 8787, code: 'K7MQ3X'),
      );
    });

    test('extra parameters are ignored', () {
      expect(
        parseConnectLink(
            'perch://connect?host=10.0.0.2&port=8787&code=K7MQ3X&utm=x'),
        isNotNull,
      );
    });

    test('the landing URL', () {
      expect(parseConnectLink('http://192.168.1.50:8787/c/K7MQ3X'), link);
      expect(
        parseConnectLink('http://dev-laptop.local:8787/c/k7mq3x'),
        const ConnectLink(host: 'dev-laptop.local', port: 8787, code: 'K7MQ3X'),
      );
    });

    test('the text is trimmed', () {
      expect(parseConnectLink('  http://192.168.1.50:8787/c/K7MQ3X \n'), link);
    });

    test('ports at the edges', () {
      expect(
        parseConnectLink('perch://connect?host=h&port=1&code=K7MQ3X')?.port,
        1,
      );
      expect(
        parseConnectLink('perch://connect?host=h&port=65535&code=K7MQ3X')?.port,
        65535,
      );
    });

    test('bad links are null', () {
      for (final bad in <String>[
        '',
        '   ',
        'nonsense',
        'K7MQ3X',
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
        'http://connect?host=h&port=1&code=K7MQ3X',
        'perch://other?host=h&port=1&code=K7MQ3X',
        'perch://connect',
        'perch://connect?host=h&port=1',
        'perch://connect?host=h&code=K7MQ3X',
        'perch://connect?port=1&code=K7MQ3X',
        'perch://connect?host=h&port=0&code=K7MQ3X',
        'perch://connect?host=h&port=65536&code=K7MQ3X',
        'perch://connect?host=h&port=x&code=K7MQ3X',
        'perch://connect?host=&port=1&code=K7MQ3X',
        'perch://connect?host=h&port=1&code=SHORT',
        'perch://connect?host=h&port=1&code=K7MQ30',
        'perch://connect?host=a/b&port=1&code=K7MQ3X',
        'perch://connect?host=h%20x&port=1&code=K7MQ3X',
      ]) {
        expect(parseConnectLink(bad), isNull, reason: '"$bad"');
      }
    });

    test('a link has value equality', () {
      expect(
        const ConnectLink(host: 'h', port: 1, code: 'K7MQ3X'),
        const ConnectLink(host: 'h', port: 1, code: 'K7MQ3X'),
      );
      expect(
        const ConnectLink(host: 'h', port: 1, code: 'K7MQ3X').hashCode,
        const ConnectLink(host: 'h', port: 1, code: 'K7MQ3X').hashCode,
      );
      expect(
        const ConnectLink(host: 'h', port: 1, code: 'K7MQ3X'),
        isNot(const ConnectLink(host: 'h', port: 2, code: 'K7MQ3X')),
      );
    });
  });
}
