/// The QR code `perch serve` prints in the terminal: a small QR encoder
/// (ISO/IEC 18004: byte mode, error correction level L, versions 1 to 10)
/// and a renderer with Unicode half blocks.
library;

import 'dart:convert';

/// The QR symbol of [data] (UTF-8, byte mode, error correction level L, the
/// smallest version that fits, at most version 10): `modules[row][column]`,
/// true for a dark module, without a quiet zone.
///
/// Throws [ArgumentError] for empty data or data that does not fit version
/// 10 (271 bytes).
List<List<bool>> qrModules(String data) {
  if (data.isEmpty) {
    throw ArgumentError.value(data, 'data', 'must not be empty');
  }
  final bytes = utf8.encode(data);
  int? version;
  for (var v = 1; v <= _maxVersion; v++) {
    if (4 + _countBits(v) + bytes.length * 8 <= _dataCodewords(v) * 8) {
      version = v;
      break;
    }
  }
  if (version == null) {
    throw ArgumentError(
      'The data is ${bytes.length} bytes; a QR code of version $_maxVersion '
      'holds at most 271.',
    );
  }
  final symbol = _Symbol(version);
  symbol.drawFunctionPatterns();
  symbol.drawCodewords(_interleaved(version, _dataStream(version, bytes)));
  symbol.applyBestMask();
  return <List<bool>>[
    for (final row in symbol.modules) List<bool>.of(row),
  ];
}

/// [qrModules] as text: a 4-module light quiet zone, two module rows per
/// line, dark modules drawn with `█ ▀ ▄` (standard polarity), `(size + 9) ~/
/// 2` lines of `size + 8` characters, no trailing newline.
///
/// With [ansi] (for a terminal) every line is wrapped in white background and
/// black foreground escapes, so the code reads black on white whatever the
/// terminal's colors. Without it, the plain characters (for copy and paste).
String renderQr(String data, {bool ansi = true}) {
  final modules = qrModules(data);
  final size = modules.length;
  const quiet = 4;
  final n = size + 2 * quiet;
  bool dark(int r, int c) {
    final rr = r - quiet;
    final cc = c - quiet;
    return rr >= 0 && cc >= 0 && rr < size && cc < size && modules[rr][cc];
  }

  final lines = <String>[];
  for (var r = 0; r < n; r += 2) {
    final line = StringBuffer();
    if (ansi) line.write('\x1b[47m\x1b[30m');
    for (var c = 0; c < n; c++) {
      final top = dark(r, c);
      final bottom = r + 1 < n && dark(r + 1, c);
      line.write(
        top ? (bottom ? '█' : '▀') : (bottom ? '▄' : ' '),
      );
    }
    if (ansi) line.write('\x1b[0m');
    lines.add(line.toString());
  }
  return lines.join('\n');
}

// ---------------------------------------------------------------------------
// Capacity (level L)
// ---------------------------------------------------------------------------

const int _maxVersion = 10;

/// Error-correction codewords per block, level L, versions 1..10.
const List<int> _eccPerBlock = <int>[7, 10, 15, 20, 26, 18, 20, 24, 30, 18];

/// Error-correction blocks, level L, versions 1..10.
const List<int> _blocks = <int>[1, 1, 1, 1, 1, 2, 2, 2, 2, 4];

/// Alignment pattern centers, versions 1..10.
const List<List<int>> _alignment = <List<int>>[
  <int>[],
  <int>[6, 18],
  <int>[6, 22],
  <int>[6, 26],
  <int>[6, 30],
  <int>[6, 34],
  <int>[6, 22, 38],
  <int>[6, 24, 42],
  <int>[6, 26, 46],
  <int>[6, 28, 50],
];

int _size(int version) => 17 + 4 * version;

/// The byte-mode character count indicator width.
int _countBits(int version) => version < 10 ? 8 : 16;

/// The modules that carry codewords (data and error correction).
int _rawDataModules(int version) {
  var result = (16 * version + 128) * version + 64;
  if (version >= 2) {
    final align = version ~/ 7 + 2;
    result -= (25 * align - 10) * align - 55;
    if (version >= 7) result -= 36;
  }
  return result;
}

int _dataCodewords(int version) =>
    _rawDataModules(version) ~/ 8 -
    _eccPerBlock[version - 1] * _blocks[version - 1];

// ---------------------------------------------------------------------------
// Codewords
// ---------------------------------------------------------------------------

/// Mode, count, data, terminator and padding, as data codewords.
List<int> _dataStream(int version, List<int> bytes) {
  final bits = <int>[];
  void append(int value, int width) {
    for (var i = width - 1; i >= 0; i--) {
      bits.add((value >> i) & 1);
    }
  }

  append(0x4, 4); // byte mode
  append(bytes.length, _countBits(version));
  for (final b in bytes) {
    append(b, 8);
  }
  final capacity = _dataCodewords(version) * 8;
  final terminator = capacity - bits.length < 4 ? capacity - bits.length : 4;
  append(0, terminator);
  append(0, (8 - bits.length % 8) % 8);
  final out = <int>[];
  for (var i = 0; i < bits.length; i += 8) {
    var value = 0;
    for (var j = 0; j < 8; j++) {
      value = (value << 1) | bits[i + j];
    }
    out.add(value);
  }
  for (var pad = 0xec; out.length < capacity ~/ 8; pad ^= 0xec ^ 0x11) {
    out.add(pad);
  }
  return out;
}

/// The data split into blocks, each with its Reed-Solomon codewords, then
/// interleaved: the data of all blocks, column by column, then the error
/// correction the same way.
List<int> _interleaved(int version, List<int> data) {
  final blocks = _blocks[version - 1];
  final ecc = _eccPerBlock[version - 1];
  final raw = _rawDataModules(version) ~/ 8;
  final short = blocks - raw % blocks;
  final shortLength = raw ~/ blocks;
  final dataBlocks = <List<int>>[];
  final eccBlocks = <List<int>>[];
  var offset = 0;
  for (var i = 0; i < blocks; i++) {
    final length = shortLength - ecc + (i < short ? 0 : 1);
    final block = data.sublist(offset, offset + length);
    offset += length;
    dataBlocks.add(block);
    eccBlocks.add(_reedSolomon(block, ecc));
  }
  final out = <int>[];
  for (var i = 0; i <= shortLength - ecc; i++) {
    for (final block in dataBlocks) {
      if (i < block.length) out.add(block[i]);
    }
  }
  for (var i = 0; i < ecc; i++) {
    for (final block in eccBlocks) {
      out.add(block[i]);
    }
  }
  return out;
}

final List<int> _exp = _expTable();
final List<int> _log = _logTable();

List<int> _expTable() {
  final exp = List<int>.filled(512, 0);
  var x = 1;
  for (var i = 0; i < 255; i++) {
    exp[i] = x;
    x <<= 1;
    if (x & 0x100 != 0) x ^= 0x11d;
  }
  for (var i = 255; i < 512; i++) {
    exp[i] = exp[i - 255];
  }
  return exp;
}

List<int> _logTable() {
  final log = List<int>.filled(256, 0);
  for (var i = 0; i < 255; i++) {
    log[_exp[i]] = i;
  }
  return log;
}

int _multiply(int a, int b) => a == 0 || b == 0 ? 0 : _exp[_log[a] + _log[b]];

/// The [length] Reed-Solomon codewords of [data] (GF(256), polynomial 0x11d,
/// generator roots α^0 .. α^(length-1)).
List<int> _reedSolomon(List<int> data, int length) {
  var generator = <int>[1];
  for (var i = 0; i < length; i++) {
    final next = List<int>.filled(generator.length + 1, 0);
    for (var j = 0; j < generator.length; j++) {
      next[j] ^= generator[j];
      next[j + 1] ^= _multiply(generator[j], _exp[i]);
    }
    generator = next;
  }
  final remainder = List<int>.filled(length, 0);
  for (final byte in data) {
    final factor = byte ^ remainder[0];
    for (var j = 0; j < length - 1; j++) {
      remainder[j] = remainder[j + 1] ^ _multiply(generator[j + 1], factor);
    }
    remainder[length - 1] = _multiply(generator[length], factor);
  }
  return remainder;
}

// ---------------------------------------------------------------------------
// The symbol
// ---------------------------------------------------------------------------

class _Symbol {
  _Symbol(this.version)
      : size = _size(version),
        modules = List<List<bool>>.generate(
          _size(version),
          (_) => List<bool>.filled(_size(version), false),
        ),
        function = List<List<bool>>.generate(
          _size(version),
          (_) => List<bool>.filled(_size(version), false),
        );

  final int version;
  final int size;
  final List<List<bool>> modules;
  final List<List<bool>> function;

  void _set(int row, int column, bool dark) {
    modules[row][column] = dark;
    function[row][column] = true;
  }

  void drawFunctionPatterns() {
    for (var i = 0; i < size; i++) {
      _set(6, i, i.isEven);
      _set(i, 6, i.isEven);
    }
    _finder(3, 3);
    _finder(3, size - 4);
    _finder(size - 4, 3);
    final centers = _alignment[version - 1];
    final last = centers.length - 1;
    for (var i = 0; i < centers.length; i++) {
      for (var j = 0; j < centers.length; j++) {
        final onFinder = (i == 0 && j == 0) ||
            (i == 0 && j == last) ||
            (i == last && j == 0);
        if (!onFinder) _alignmentPattern(centers[i], centers[j]);
      }
    }
    _format(0); // reserves the area; redrawn with the chosen mask
    _version();
  }

  void _finder(int row, int column) {
    for (var dy = -4; dy <= 4; dy++) {
      for (var dx = -4; dx <= 4; dx++) {
        final r = row + dy;
        final c = column + dx;
        if (r < 0 || c < 0 || r >= size || c >= size) continue;
        final distance = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
        _set(r, c, distance != 2 && distance != 4);
      }
    }
  }

  void _alignmentPattern(int row, int column) {
    for (var dy = -2; dy <= 2; dy++) {
      for (var dx = -2; dx <= 2; dx++) {
        final distance = dx.abs() > dy.abs() ? dx.abs() : dy.abs();
        _set(row + dy, column + dx, distance != 1);
      }
    }
  }

  /// The 15 format bits (level L, [mask]), both copies, and the dark module.
  void _format(int mask) {
    final data = (1 << 3) | mask; // level L is 01
    var remainder = data;
    for (var i = 0; i < 10; i++) {
      remainder = (remainder << 1) ^ ((remainder >> 9) * 0x537);
    }
    final bits = ((data << 10) | remainder) ^ 0x5412;
    bool bit(int i) => (bits >> i) & 1 == 1;

    for (var i = 0; i <= 5; i++) {
      _set(i, 8, bit(i));
    }
    _set(7, 8, bit(6));
    _set(8, 8, bit(7));
    _set(8, 7, bit(8));
    for (var i = 9; i < 15; i++) {
      _set(8, 14 - i, bit(i));
    }
    for (var i = 0; i < 8; i++) {
      _set(8, size - 1 - i, bit(i));
    }
    for (var i = 8; i < 15; i++) {
      _set(size - 15 + i, 8, bit(i));
    }
    _set(size - 8, 8, true);
  }

  /// The 18 version bits, both copies (version 7 and up).
  void _version() {
    if (version < 7) return;
    var remainder = version;
    for (var i = 0; i < 12; i++) {
      remainder = (remainder << 1) ^ ((remainder >> 11) * 0x1f25);
    }
    final bits = (version << 12) | remainder;
    for (var i = 0; i < 18; i++) {
      final dark = (bits >> i) & 1 == 1;
      final a = size - 11 + i % 3;
      final b = i ~/ 3;
      _set(b, a, dark);
      _set(a, b, dark);
    }
  }

  /// Places [codewords] in the zigzag order, two columns at a time from the
  /// right, skipping the vertical timing column.
  void drawCodewords(List<int> codewords) {
    final total = codewords.length * 8;
    var i = 0;
    var upward = true;
    for (var right = size - 1; right >= 1; right -= 2) {
      if (right == 6) right = 5;
      for (var v = 0; v < size; v++) {
        final r = upward ? size - 1 - v : v;
        for (final c in <int>[right, right - 1]) {
          if (function[r][c]) continue;
          if (i < total) {
            modules[r][c] = (codewords[i >> 3] >> (7 - (i & 7))) & 1 == 1;
            i++;
          }
          // The remainder bits stay light (before masking).
        }
      }
      upward = !upward;
    }
  }

  void _applyMask(int mask) {
    for (var r = 0; r < size; r++) {
      for (var c = 0; c < size; c++) {
        if (!function[r][c] && _maskBit(mask, r, c)) {
          modules[r][c] = !modules[r][c];
        }
      }
    }
  }

  /// Tries the eight masks and keeps the one with the lowest penalty.
  void applyBestMask() {
    var best = 0;
    var bestPenalty = -1;
    for (var mask = 0; mask < 8; mask++) {
      _applyMask(mask);
      _format(mask);
      final penalty = _penalty();
      if (bestPenalty < 0 || penalty < bestPenalty) {
        best = mask;
        bestPenalty = penalty;
      }
      _applyMask(mask); // undo (XOR)
    }
    _applyMask(best);
    _format(best);
  }

  int _penalty() {
    var result = 0;
    List<bool> column(int c) => <bool>[for (final row in modules) row[c]];
    final lines = <List<bool>>[
      ...modules,
      for (var c = 0; c < size; c++) column(c),
    ];
    for (final line in lines) {
      // N1: runs of five or more of one color.
      var run = 1;
      for (var i = 1; i <= line.length; i++) {
        if (i < line.length && line[i] == line[i - 1]) {
          run++;
        } else {
          if (run >= 5) result += 3 + (run - 5);
          run = 1;
        }
      }
      // N3: 1:1:3:1:1 finder look-alikes with four light modules on a side.
      final padded = <bool>[
        ...List<bool>.filled(4, false),
        ...line,
        ...List<bool>.filled(4, false),
      ];
      for (var i = 0; i + 11 <= padded.length; i++) {
        if (_matches(padded, i, _finderLikeAfter) ||
            _matches(padded, i, _finderLikeBefore)) {
          result += 40;
        }
      }
    }
    // N2: 2x2 blocks of one color.
    for (var r = 0; r + 1 < size; r++) {
      for (var c = 0; c + 1 < size; c++) {
        final m = modules[r][c];
        if (m == modules[r][c + 1] &&
            m == modules[r + 1][c] &&
            m == modules[r + 1][c + 1]) {
          result += 3;
        }
      }
    }
    // N4: how far the share of dark modules is from half.
    var dark = 0;
    for (final row in modules) {
      for (final m in row) {
        if (m) dark++;
      }
    }
    final total = size * size;
    final k = ((dark * 20 - total * 10).abs() + total - 1) ~/ total - 1;
    return result + k * 10;
  }
}

const List<bool> _finderLikeAfter = <bool>[
  true, false, true, true, true, false, true, false, false, false, false, //
];

const List<bool> _finderLikeBefore = <bool>[
  false, false, false, false, true, false, true, true, true, false, true, //
];

bool _matches(List<bool> line, int at, List<bool> pattern) {
  for (var i = 0; i < pattern.length; i++) {
    if (line[at + i] != pattern[i]) return false;
  }
  return true;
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
      return ((r + c) % 2 + (r * c) % 3) % 2 == 0;
  }
}
