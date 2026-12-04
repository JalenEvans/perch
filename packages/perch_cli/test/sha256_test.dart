import 'dart:convert';
import 'dart:typed_data';

import 'package:perch_cli/src/serve/sha256.dart';
import 'package:test/test.dart';

/// `sha256Hex(List<int>)` of `lib/src/serve/sha256.dart`: 64 lowercase hex
/// characters. The expected values below are published vectors (FIPS 180-4 /
/// NIST) or were computed with the system `shasum -a 256`; the test never
/// calls a tool. There is no streaming API, so none is tested.
List<int> ascii(String text) => utf8.encode(text);

List<int> as_(int n) => List<int>.filled(n, 0x61);

void main() {
  group('published vectors', () {
    final vectors = <String, List<Object>>{
      'the empty string': [
        <int>[],
        'e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855',
      ],
      '"abc"': [
        ascii('abc'),
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad',
      ],
      'the 448-bit message': [
        ascii('abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq'),
        '248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1',
      ],
      'the 896-bit message': [
        ascii('abcdefghbcdefghicdefghijdefghijkefghijklfghijklmghijklmn'
            'hijklmnoijklmnopjklmnopqklmnopqrlmnopqrsmnopqrstnopqrstu'),
        'cf5b16a778af8380036ce59e7b0492370b249b11e8f07a51afac45037afee9d1',
      ],
      'one million "a"': [
        as_(1000000),
        'cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0',
      ],
      '"hello"': [
        ascii('hello'),
        '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824',
      ],
      'non-ASCII text, as UTF-8': [
        utf8.encode('héllo wörld ✓'),
        'c2a59c71097b678dc5af2eb1f98ddc575b63948b0fa6740071a945673aaada4d',
      ],
      'every byte value once': [
        List<int>.generate(256, (i) => i),
        '40aff2e9d2d8922e47afd4648e6967497158785fbd1da870e7110266bf944880',
      ],
    };
    vectors.forEach((name, v) {
      test(name, () => expect(sha256Hex(v[0] as List<int>), v[1]));
    });
  });

  group('padding boundaries (n times "a")', () {
    const expected = <int, String>{
      55: '9f4390f8d30c2dd92ec9f095b65e2b9ae9b0a925a5258e241c9f1e910f734318',
      56: 'b35439a4ac6f0948b6d6f9e3c6af0f5f590ce20f1bde7090ef7970686ec6738a',
      63: '7d3e74a05d7db15bce4ad9ec0658ea98e3f06eeecf16b4c6fff2da457ddc2f34',
      64: 'ffe054fe7ae0cb6dc65c3af9b61d5209f439851db43d0ba5997337df154668eb',
      65: '635361c48bb9eab14198e76ea8ab7f1a41685d6ad62aa9146d301d4f17eb0ae0',
      119: '31eba51c313a5c08226adf18d4a359cfdfd8d2e816b13f4af952f7ea6584dcfb',
      120: '2f3d335432c70b580af0e8e1b3674a7c020d683aa5f73aaaedfdc55af904c21c',
      127: 'c57e9278af78fa3cab38667bef4ce29d783787a2f731d4e12200270f0c32320a',
      128: '6836cf13bac400e9105071cd6af47084dfacad4e5e302c94bfed24e013afb73e',
    };
    expected.forEach((n, hex) {
      test('$n bytes', () => expect(sha256Hex(as_(n)), hex));
    });
  });

  group('input types', () {
    const abc =
        'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad';

    test('a Uint8List, a growable list and a fixed-length list agree', () {
      expect(sha256Hex(Uint8List.fromList(ascii('abc'))), abc);
      expect(sha256Hex(<int>[0x61, 0x62, 0x63]), abc);
      expect(sha256Hex(List<int>.of(ascii('abc'), growable: false)), abc);
    });

    test('a view into a larger buffer uses only its own bytes', () {
      final buffer = Uint8List.fromList(ascii('xxabcyy'));
      expect(sha256Hex(Uint8List.view(buffer.buffer, 2, 3)), abc);
      expect(sha256Hex(buffer.sublist(2, 5)), abc);
    });

    test('the input is not modified', () {
      final data = Uint8List.fromList(ascii('abc'));
      sha256Hex(data);
      expect(data, ascii('abc'));
    });

    test('the output is 64 lowercase hex characters', () {
      expect(sha256Hex(ascii('x')), matches(RegExp(r'^[0-9a-f]{64}$')));
    });

    test('calls do not share state', () {
      final first = sha256Hex(ascii('abc'));
      sha256Hex(as_(1000));
      expect(sha256Hex(ascii('abc')), first);
    });
  });

  group('a large file', () {
    test(
      '32 MiB of deterministic bytes',
      () {
        const size = 32 * 1024 * 1024;
        final data = Uint8List(size);
        for (var i = 0; i < size; i++) {
          data[i] = (i * 31 + (i >> 8)) & 0xff;
        }
        expect(
          sha256Hex(data),
          '74d7da637465e432fce7ec657c74e32dc903cd03a29f21da257e6ea44b74a002',
        );
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );
  });
}
