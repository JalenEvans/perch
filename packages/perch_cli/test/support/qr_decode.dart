import 'dart:convert';

/// A small, independent QR decoder for the tests of `qrModules`/`renderQr`:
/// it reads a module grid back into text, so "decodes to the URL" is proven
/// without a camera. It knows what perch needs only: error correction level L,
/// byte mode, versions 1 to 5 (one block), and it also verifies everything a
/// real scanner relies on: finder, separator, timing and alignment patterns,
/// the dark module, both copies of the format information (BCH-checked), and
/// the Reed-Solomon error-correction codewords.
///
/// [modules] is a square grid, `modules[row][column]`, true for a dark module,
/// without a quiet zone. Throws [QrDecodeError] naming what is wrong.
class QrDecodeError implements Exception {
  QrDecodeError(this.message);
  final String message;
  @override
  String toString() => 'QrDecodeError: $message';
}

String decodeQr(List<List<bool>> modules) {
  final size = modules.length;
  for (final row in modules) {
    if (row.length != size) throw QrDecodeError('the grid is not square');
  }
  if (size < 21 || (size - 17) % 4 != 0) {
    throw QrDecodeError('$size is not a QR size');
  }
  final version = (size - 17) ~/ 4;
  if (version > 5) {
    throw QrDecodeError('version $version is beyond this test decoder (1-5)');
  }
  bool at(int r, int c) => modules[r][c];

  _checkFinders(modules, size);
  _checkTiming(modules, size);
  if (!at(size - 8, 8)) throw QrDecodeError('the dark module is missing');
  final mask = _readFormat(modules, size);

  final isFunction = _functionMap(size, version);
  final bits = <int>[];
  var upward = true;
  for (var right = size - 1; right >= 1; right -= 2) {
    if (right == 6) right = 5; // the vertical timing column is skipped
    for (var i = 0; i < size; i++) {
      final r = upward ? size - 1 - i : i;
      for (final c in <int>[right, right - 1]) {
        if (isFunction[r][c]) continue;
        final flip = _maskBit(mask, r, c);
        bits.add((at(r, c) ^ flip) ? 1 : 0);
      }
    }
    upward = !upward;
  }

  const total = <int>[26, 44, 70, 100, 134];
  const ecLen = <int>[7, 10, 15, 20, 26];
  final codewords = <int>[];
  for (var i = 0; i < total[version - 1]; i++) {
    var value = 0;
    for (var b = 0; b < 8; b++) {
      value = (value << 1) | bits[i * 8 + b];
    }
    codewords.add(value);
  }
  final dataLen = total[version - 1] - ecLen[version - 1];
  final data = codewords.sublist(0, dataLen);
  final ec = codewords.sublist(dataLen);
  final expected = _reedSolomon(data, ecLen[version - 1]);
  if (!_same(ec, expected)) {
    throw QrDecodeError('the error-correction codewords do not match the data');
  }

  final stream = StringBuffer();
  for (final word in data) {
    stream.write(word.toRadixString(2).padLeft(8, '0'));
  }
  final text = stream.toString();
  if (text.substring(0, 4) != '0100') {
    throw QrDecodeError('not byte mode: ${text.substring(0, 4)}');
  }
  final length = int.parse(text.substring(4, 12), radix: 2);
  final out = <int>[];
  for (var i = 0; i < length; i++) {
    out.add(int.parse(text.substring(12 + i * 8, 20 + i * 8), radix: 2));
  }
  final rest = text.substring(12 + length * 8);
  if (!rest.startsWith('0000') && rest.length >= 4) {
    throw QrDecodeError('no terminator after the data');
  }
  return utf8.decode(out);
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void _checkFinders(List<List<bool>> m, int size) {
  void finder(int top, int left, String name) {
    for (var r = -1; r <= 7; r++) {
      for (var c = -1; c <= 7; c++) {
        final rr = top + r;
        final cc = left + c;
        if (rr < 0 || cc < 0 || rr >= size || cc >= size) continue;
        final inside = r >= 0 && r <= 6 && c >= 0 && c <= 6;
        final ring = r == 0 || r == 6 || c == 0 || c == 6;
        final core = r >= 2 && r <= 4 && c >= 2 && c <= 4;
        final dark = inside && (ring || core);
        if (m[rr][cc] != dark) {
          throw QrDecodeError('the $name finder pattern is wrong at $r,$c');
        }
      }
    }
  }

  finder(0, 0, 'top-left');
  finder(0, size - 7, 'top-right');
  finder(size - 7, 0, 'bottom-left');
}

void _checkTiming(List<List<bool>> m, int size) {
  for (var i = 8; i < size - 8; i++) {
    if (m[6][i] != (i.isEven) || m[i][6] != (i.isEven)) {
      throw QrDecodeError('the timing pattern is wrong at $i');
    }
  }
}

const List<List<int>> _alignment = <List<int>>[
  <int>[],
  <int>[6, 18],
  <int>[6, 22],
  <int>[6, 26],
  <int>[6, 30],
];

List<List<bool>> _functionMap(int size, int version) {
  final f =
      List<List<bool>>.generate(size, (_) => List<bool>.filled(size, false));
  void block(int top, int left, int h, int w) {
    for (var r = top; r < top + h; r++) {
      for (var c = left; c < left + w; c++) {
        if (r >= 0 && c >= 0 && r < size && c < size) f[r][c] = true;
      }
    }
  }

  block(0, 0, 9, 9); // finder, separator, format
  block(0, size - 8, 9, 8);
  block(size - 8, 0, 8, 9);
  block(6, 0, 1, size);
  block(0, 6, size, 1);
  if (version >= 2) {
    final centers = _alignment[version - 1];
    for (final r in centers) {
      for (final c in centers) {
        final onFinder = (r == 6 && c == 6) ||
            (r == 6 && c == centers.last) ||
            (r == centers.last && c == 6);
        if (!onFinder) block(r - 2, c - 2, 5, 5);
      }
    }
  }
  return f;
}

bool _maskBit(int mask, int r, int c) {
  switch (mask) {
    case 0:
      return (r + c) % 2 == 0;
    case 1:
      return r % 2 == 0;
    case 2:
      return c % 3 == 0;
    case 3:
      return (r + c) % 3 == 0;
    case 4:
      return (r ~/ 2 + c ~/ 3) % 2 == 0;
    case 5:
      return (r * c) % 2 + (r * c) % 3 == 0;
    case 6:
      return ((r * c) % 2 + (r * c) % 3) % 2 == 0;
    default:
      return ((r * c) % 3 + (r + c) % 2) % 2 == 0;
  }
}

int _formatBits(int level, int mask) {
  final data = (level << 3) | mask;
  var bch = data << 10;
  const generator = 0x537;
  for (var i = 14; i >= 10; i--) {
    if ((bch >> i) & 1 == 1) bch ^= generator << (i - 10);
  }
  return ((data << 10) | bch) ^ 0x5412;
}

int _readFormat(List<List<bool>> m, int size) {
  int bit(bool v) => v ? 1 : 0;
  var first = 0;
  var second = 0;
  for (var i = 0; i < 15; i++) {
    final vertical = i < 6
        ? m[i][8]
        : i < 8
            ? m[i + 1][8]
            : m[size - 15 + i][8];
    final horizontal = i < 8
        ? m[8][size - i - 1]
        : i < 9
            ? m[8][15 - i]
            : m[8][15 - i - 1];
    first |= bit(vertical) << i;
    second |= bit(horizontal) << i;
  }
  if (first != second) {
    throw QrDecodeError('the two copies of the format information differ');
  }
  for (var mask = 0; mask < 8; mask++) {
    if (_formatBits(1, mask) == first) return mask; // level L is 01
  }
  throw QrDecodeError(
    'the format information is not valid for level L: '
    '${first.toRadixString(2)}',
  );
}

final List<int> _exp = List<int>.filled(512, 0);
final List<int> _log = List<int>.filled(256, 0);

void _initField() {
  if (_exp[1] != 0) return;
  var x = 1;
  for (var i = 0; i < 255; i++) {
    _exp[i] = x;
    _log[x] = i;
    x <<= 1;
    if (x & 0x100 != 0) x ^= 0x11d;
  }
  for (var i = 255; i < 512; i++) {
    _exp[i] = _exp[i - 255];
  }
}

int _mul(int a, int b) => a == 0 || b == 0 ? 0 : _exp[_log[a] + _log[b]];

List<int> _reedSolomon(List<int> data, int ecLen) {
  _initField();
  var generator = <int>[1];
  for (var i = 0; i < ecLen; i++) {
    final next = List<int>.filled(generator.length + 1, 0);
    for (var j = 0; j < generator.length; j++) {
      next[j] ^= generator[j];
      next[j + 1] ^= _mul(generator[j], _exp[i]);
    }
    generator = next;
  }
  final remainder = List<int>.filled(ecLen, 0, growable: true);
  for (final byte in data) {
    final factor = byte ^ remainder.first;
    remainder
      ..removeAt(0)
      ..add(0);
    for (var j = 0; j < ecLen; j++) {
      remainder[j] ^= _mul(generator[j + 1], factor);
    }
  }
  return remainder;
}

/// Reads the text render of `renderQr` (either form) back into modules, with
/// the standard polarity: the ink (`█ ▀ ▄`) is DARK, a space is light. ANSI
/// escapes (`ESC [ ... m`) are stripped first. Checks that the quiet zone and
/// the half row below the code are light. Returns the grid without its quiet
/// zone.
List<List<bool>> modulesFromRender(String render, {int quiet = 4}) {
  final lines = stripAnsi(render).split('\n');
  final width = lines.first.length;
  final rows = <List<bool>>[];
  for (final line in lines) {
    if (line.length != width) throw QrDecodeError('the lines differ in length');
    final top = <bool>[];
    final bottom = <bool>[];
    for (final ch in line.split('')) {
      switch (ch) {
        case '\u2588': // full block: both dark
          top.add(true);
          bottom.add(true);
        case '\u2580': // upper half: top dark, bottom light
          top.add(true);
          bottom.add(false);
        case '\u2584': // lower half: top light, bottom dark
          top.add(false);
          bottom.add(true);
        case ' ': // both light
          top.add(false);
          bottom.add(false);
        default:
          throw QrDecodeError(
              'unexpected character U+${ch.runes.first.toRadixString(16)}');
      }
    }
    rows
      ..add(top)
      ..add(bottom);
  }
  // The odd last row of modules has no row below it: that half is light.
  final moduleRows = width;
  if (rows.length < moduleRows) throw QrDecodeError('too few lines');
  for (var r = moduleRows; r < rows.length; r++) {
    if (rows[r].any((dark) => dark)) {
      throw QrDecodeError('the half row below the code must be light');
    }
  }
  final grid = rows.sublist(0, moduleRows);
  for (var i = 0; i < quiet; i++) {
    for (var j = 0; j < width; j++) {
      if (grid[i][j] ||
          grid[width - 1 - i][j] ||
          grid[j][i] ||
          grid[j][width - 1 - i]) {
        throw QrDecodeError('the quiet zone is not light');
      }
    }
  }
  return <List<bool>>[
    for (var r = quiet; r < width - quiet; r++)
      grid[r].sublist(quiet, width - quiet),
  ];
}

/// [text] without ANSI SGR escapes (`ESC [ <numbers> m`).
String stripAnsi(String text) => text.replaceAll(RegExp('\x1b\\[[0-9;]*m'), '');
