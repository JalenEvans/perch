import 'package:perch_cli/src/serve/qr.dart';
import 'package:test/test.dart';

import 'support/qr_decode.dart';

/// The terminal QR code of `perch serve` (`lib/src/serve/qr.dart`).
///
/// - `List<List<bool>> qrModules(String data)`: the QR symbol of [data] (UTF-8,
///   byte mode, error correction level L, the smallest version that fits, up
///   to version 10), `modules[row][column]`, true = dark, no quiet zone. The
///   mask is the encoder's choice. [ArgumentError] for empty data or data that
///   does not fit version 10.
/// - `String renderQr(String data, {bool ansi = true})`: [qrModules] with a
///   4-module quiet zone, two module rows per text line, drawn with `█ ▀ ▄`
///   and space in the STANDARD polarity: the DARK modules are the ink. A line
///   character is `█` for (dark above, dark below), `▀` for (dark, light), `▄`
///   for (light, dark) and a space for (light, light). The grid has an odd
///   number of rows (`size + 8`), so the half row below the last one counts as
///   light. Every line has `size + 8` visible characters, there are
///   `(size + 9) ~/ 2` lines, no trailing newline.
///   - with `ansi` (the default, for a terminal): every line is wrapped as
///     `ESC[47m ESC[30m <characters> ESC[0m` (white background, black
///     foreground), so the code is black on white whatever the terminal's
///     colors, quiet zone included. Nothing else is escaped;
///   - with `ansi: false` (output that is not a terminal, or `NO_COLOR`): the
///     same characters with no escapes at all. It is for copy and paste only:
///     on a dark terminal it is inverted and a phone may not read it.
///
/// The decoder in support/qr_decode.dart reads the modules back (format
/// information, Reed-Solomon codewords and all), so the tests prove the code
/// decodes to the data, as a phone would.
const String url = 'http://192.168.1.50:8787/c/K7MQ3X';

void main() {
  group('qrModules', () {
    test('decodes back to the landing URL', () {
      expect(decodeQr(qrModules(url)), url);
    });

    test('a longer landing URL (a long host, a 5 digit port)', () {
      const longer =
          'http://my-very-long-laptop-name.corp.example.com:65535/c/ABC234';
      expect(decodeQr(qrModules(longer)), longer);
    });

    test('the connect link too', () {
      const link = 'perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X';
      expect(decodeQr(qrModules(link)), link);
    });

    test('short and one-character data', () {
      for (final text in <String>['a', 'hello', 'perch']) {
        expect(decodeQr(qrModules(text)), text);
      }
    });

    test('non-ASCII text is UTF-8', () {
      const text = 'café ✓';
      expect(decodeQr(qrModules(text)), text);
    });

    test('many different inputs decode (all masks get used)', () {
      for (var i = 0; i < 60; i++) {
        final text =
            'http://10.0.${i % 7}.${i * 3}:${8000 + i}/c/K7MQ${i % 10 + 2}X';
        expect(decodeQr(qrModules(text)), text, reason: text);
      }
    });

    test('the symbol is square, with a size of 17 + 4 x version', () {
      final modules = qrModules(url);
      expect(modules.length, greaterThanOrEqualTo(21));
      expect((modules.length - 17) % 4, 0);
      for (final row in modules) {
        expect(row.length, modules.length);
      }
    });

    test('the smallest version that fits: a URL needs version 3 or less', () {
      expect(qrModules(url).length, lessThanOrEqualTo(29));
      expect(qrModules('a').length, 21);
    });

    test('more data is never a smaller symbol', () {
      var last = 0;
      for (final n in <int>[1, 10, 20, 30, 60, 100, 150]) {
        final size = qrModules('x' * n).length;
        expect(size, greaterThanOrEqualTo(last), reason: '$n bytes');
        last = size;
      }
    });

    test('is deterministic', () {
      expect(qrModules(url), qrModules(url));
    });

    test('different data gives a different symbol', () {
      expect(qrModules(url), isNot(qrModules('$url?')));
    });

    test('empty data and data beyond version 10 are refused', () {
      expect(() => qrModules(''), throwsArgumentError);
      expect(() => qrModules('x' * 1000), throwsArgumentError);
    });

    test('version 10 holds 271 bytes at level L, and no more', () {
      expect(qrModules('x' * 271).length, 57);
      expect(() => qrModules('x' * 272), throwsArgumentError);
    });
  });

  group('renderQr', () {
    const open = '\x1b[47m\x1b[30m';
    const close = '\x1b[0m';
    final plain = renderQr(url, ansi: false);
    final ansi = renderQr(url);

    test('ansi is the default', () {
      expect(renderQr(url), renderQr(url, ansi: true));
      expect(renderQr(url), isNot(renderQr(url, ansi: false)));
    });

    group('with ansi', () {
      test('every line is white background, black foreground, then reset', () {
        for (final line in ansi.split('\n')) {
          expect(line, startsWith(open));
          expect(line, endsWith(close));
        }
      });

      test('nothing else is escaped', () {
        final inner = ansi
            .split('\n')
            .map((l) => l.substring(open.length, l.length - close.length));
        for (final line in inner) {
          expect(line, isNot(contains('\x1b')));
          expect(line, matches(RegExp('^[█▀▄ ]+\$')));
        }
      });

      test('stripped of the escapes it is the plain form', () {
        expect(stripAnsi(ansi), plain);
      });

      test('has no trailing newline', () {
        expect(ansi.endsWith('\n'), isFalse);
      });

      test('decodes back to the landing URL (standard polarity)', () {
        expect(decodeQr(modulesFromRender(ansi)), url);
      });
    });

    group('without ansi', () {
      test('is not empty, uses only block characters and spaces', () {
        expect(plain, isNotEmpty);
        expect(plain, matches(RegExp('^[█▀▄ \n]+\$')));
        expect(plain, isNot(contains('\x1b')));
      });

      test('has no trailing newline and equal line lengths', () {
        final lines = plain.split('\n');
        final size = qrModules(url).length;
        expect(plain.endsWith('\n'), isFalse);
        expect(lines, hasLength((size + 9) ~/ 2));
        for (final line in lines) {
          expect(line.length, size + 8);
        }
      });

      test('has a light quiet zone of 4 modules all around', () {
        // Spaces: the first and last 4 module rows (2 lines each), and the 4
        // columns at each side, are blank.
        final lines = plain.split('\n');
        for (final line in lines.take(2).followedBy(lines.reversed.take(2))) {
          expect(line.trim(), isEmpty);
        }
        for (final line in lines) {
          expect(line.substring(0, 4).trim(), isEmpty);
          expect(line.substring(line.length - 4).trim(), isEmpty);
        }
      });

      test('is the same symbol as qrModules, module for module', () {
        expect(modulesFromRender(plain), qrModules(url));
      });

      test('decodes back to the landing URL', () {
        expect(decodeQr(modulesFromRender(plain)), url);
      });

      test('the dark modules are the ink: the finders are blocks', () {
        // The top-left finder starts 4 modules in. Module row 4 is a full dark
        // ring row and row 5 is dark at the two ends only, so the first line
        // of the code is: full block, five upper halves, full block.
        final line = plain.split('\n')[2];
        expect(line.substring(4, 11), '█${'▀' * 5}█');
        expect(line.substring(0, 4), '    ');
      });
    });

    test('both forms are the same symbol', () {
      expect(modulesFromRender(ansi), modulesFromRender(plain));
      expect(modulesFromRender(ansi), qrModules(url));
    });

    test('a longer URL decodes in both forms', () {
      const longer =
          'http://my-very-long-laptop-name.corp.example.com:65535/c/ABC234';
      for (final render in <String>[
        renderQr(longer),
        renderQr(longer, ansi: false),
      ]) {
        expect(decodeQr(modulesFromRender(render)), longer);
      }
    });

    test('data that cannot be a QR code is refused like qrModules', () {
      expect(() => renderQr(''), throwsArgumentError);
      expect(() => renderQr('', ansi: false), throwsArgumentError);
    });
  });
}
