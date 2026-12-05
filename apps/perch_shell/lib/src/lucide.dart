import 'package:flutter/widgets.dart';

/// Lucide icons (https://lucide.dev, ISC license; some derived from Feather,
/// MIT): the official 24 x 24 outlines, stroked with round caps and joins and
/// no fill. Each icon is a list of SVG path data, resolved to absolute
/// `M L C Q A Z` commands with plain decimals, which is all [LucideIcon]
/// understands. See assets/brand/ATTRIBUTION.md.
class LucideData {
  LucideData._();

  /// Lucide `settings`.
  static const List<String> settings = <String>[
    'M 9.671 4.136 A 2.34 2.34 0 0 1 14.33 4.136 A 2.34 2.34 0 0 0 17.649 6.051 A 2.34 2.34 0 0 1 19.979 10.084 A 2.34 2.34 0 0 0 19.979 13.915 A 2.34 2.34 0 0 1 17.649 17.948 A 2.34 2.34 0 0 0 14.33 19.863 A 2.34 2.34 0 0 1 9.671 19.863 A 2.34 2.34 0 0 0 6.351 17.948 A 2.34 2.34 0 0 1 4.021 13.915 A 2.34 2.34 0 0 0 4.021 10.084 A 2.34 2.34 0 0 1 6.35 6.051 A 2.34 2.34 0 0 0 9.669 4.136',
    'M 9 12 A 3 3 0 1 0 15 12 A 3 3 0 1 0 9 12 Z',
  ];

  /// Lucide `arrow-left`.
  static const List<String> arrowLeft = <String>[
    'M 12 19 L 5 12 L 12 5',
    'M 19 12 L 5 12',
  ];

  /// Lucide `chevron-right`.
  static const List<String> chevronRight = <String>[
    'M 9 18 L 15 12 L 9 6',
  ];

  /// Lucide `laptop`.
  static const List<String> laptop = <String>[
    'M 18 5 A 2 2 0 0 1 20 7 L 20 15.526 A 2 2 0 0 0 20.212 16.423 L 21.28 18.55 A 1 1 0 0 1 20.38 20 L 3.62 20 A 1 1 0 0 1 2.72 18.55 L 3.788 16.423 A 2 2 0 0 0 4 15.526 L 4 7 A 2 2 0 0 1 6 5 Z',
    'M 20.054 15.987 L 3.946 15.987',
  ];

  /// Lucide `smartphone`.
  static const List<String> smartphone = <String>[
    'M 8 2 L 16 2 A 2 2 0 0 1 18 4 L 18 20 A 2 2 0 0 1 16 22 L 8 22 A 2 2 0 0 1 6 20 L 6 4 A 2 2 0 0 1 8 2 Z',
    'M 12 18 L 12.01 18',
  ];

  /// Lucide `wifi`.
  static const List<String> wifi = <String>[
    'M 12 20 L 12.01 20',
    'M 2 8.82 A 15 15 0 0 1 22 8.82',
    'M 5 12.859 A 10 10 0 0 1 19 12.859',
    'M 8.5 16.429 A 5 5 0 0 1 15.5 16.429',
  ];

  /// Lucide `qr-code`.
  static const List<String> qrCode = <String>[
    'M 4 3 L 7 3 A 1 1 0 0 1 8 4 L 8 7 A 1 1 0 0 1 7 8 L 4 8 A 1 1 0 0 1 3 7 L 3 4 A 1 1 0 0 1 4 3 Z',
    'M 17 3 L 20 3 A 1 1 0 0 1 21 4 L 21 7 A 1 1 0 0 1 20 8 L 17 8 A 1 1 0 0 1 16 7 L 16 4 A 1 1 0 0 1 17 3 Z',
    'M 4 16 L 7 16 A 1 1 0 0 1 8 17 L 8 20 A 1 1 0 0 1 7 21 L 4 21 A 1 1 0 0 1 3 20 L 3 17 A 1 1 0 0 1 4 16 Z',
    'M 21 16 L 18 16 A 2 2 0 0 0 16 18 L 16 21',
    'M 21 21 L 21 21.01',
    'M 12 7 L 12 10 A 2 2 0 0 1 10 12 L 7 12',
    'M 3 12 L 3.01 12',
    'M 12 3 L 12.01 3',
    'M 12 16 L 12 16.01',
    'M 16 12 L 17 12',
    'M 21 12 L 21 12.01',
    'M 12 21 L 12 20',
  ];

  /// Lucide `trash`.
  static const List<String> trash = <String>[
    'M 10 11 L 10 17',
    'M 14 11 L 14 17',
    'M 19 6 L 19 20 A 2 2 0 0 1 17 22 L 7 22 A 2 2 0 0 1 5 20 L 5 6',
    'M 3 6 L 21 6',
    'M 8 6 L 8 4 A 2 2 0 0 1 10 2 L 14 2 A 2 2 0 0 1 16 4 L 16 6',
  ];

  /// Lucide `info`.
  static const List<String> info = <String>[
    'M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z',
    'M 12 16 L 12 12',
    'M 12 8 L 12.01 8',
  ];

  /// Lucide `circle-x`.
  static const List<String> circleX = <String>[
    'M 2 12 A 10 10 0 1 0 22 12 A 10 10 0 1 0 2 12 Z',
    'M 15 9 L 9 15',
    'M 9 9 L 15 15',
  ];

  /// Lucide `unplug`.
  static const List<String> unplug = <String>[
    'M 19 5 L 22 2',
    'M 2 22 L 5 19',
    'M 6.3 20.3 A 2.4 2.4 0 0 0 9.7 20.3 L 12 18 L 6 12 L 3.7 14.3 A 2.4 2.4 0 0 0 3.7 17.7 Z',
    'M 7.5 13.5 L 10 11',
    'M 10.5 16.5 L 13 14',
    'M 12 6 L 18 12 L 20.3 9.7 A 2.4 2.4 0 0 0 20.3 6.3 L 17.7 3.7 A 2.4 2.4 0 0 0 14.3 3.7 Z',
  ];

  /// Lucide `folder`.
  static const List<String> folder = <String>[
    'M 20 20 A 2 2 0 0 0 22 18 L 22 8 A 2 2 0 0 0 20 6 L 12.1 6 A 2 2 0 0 1 10.41 5.1 L 9.6 3.9 A 2 2 0 0 0 7.93 3 L 4 3 A 2 2 0 0 0 2 5 L 2 18 A 2 2 0 0 0 4 20 Z',
  ];

  /// Lucide `x`.
  static const List<String> x = <String>[
    'M 18 6 L 6 18',
    'M 6 6 L 18 18',
  ];

  /// Lucide `puzzle`.
  static const List<String> puzzle = <String>[
    'M 15.39 4.39 A 1 1 0 0 0 17.07 3.916 A 2.5 2.5 0 1 1 20.084 6.931 A 1 1 0 0 0 19.61 8.611 L 21.293 10.293 A 2.414 2.414 0 0 1 21.293 13.707 L 19.61 15.39 A 1 1 0 0 1 17.93 14.916 A 2.5 2.5 0 1 0 14.916 17.931 A 1 1 0 0 1 15.39 19.611 L 13.707 21.293 A 2.414 2.414 0 0 1 10.293 21.293 L 8.61 19.61 A 1 1 0 0 0 6.93 20.084 A 2.5 2.5 0 1 1 3.916 17.069 A 1 1 0 0 0 4.39 15.389 L 2.707 13.707 A 2.414 2.414 0 0 1 2.707 10.293 L 4.39 8.61 A 1 1 0 0 1 6.07 9.084 A 2.5 2.5 0 1 0 9.084 6.069 A 1 1 0 0 1 8.61 4.389 L 10.293 2.707 A 2.414 2.414 0 0 1 13.707 2.707 Z',
  ];
}

/// A Lucide icon, painted from its path data (no font, no package).
class LucideIcon extends StatelessWidget {
  const LucideIcon(
    this.data, {
    this.size = 24,
    this.color = const Color(0xFFF2F4F8),
    this.strokeWidth = 2,
    super.key,
  });

  /// One of the [LucideData] icons.
  final List<String> data;

  /// The width and height of the icon.
  final double size;
  final Color color;

  /// The stroke width in icon units (24 = the full icon): 2 is Lucide's own,
  /// about 1.75 looks lighter at small sizes.
  final double strokeWidth;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: size,
      height: size,
      child: CustomPaint(painter: _LucidePainter(data, color, strokeWidth)),
    );
  }
}

class _LucidePainter extends CustomPainter {
  _LucidePainter(this.data, this.color, this.strokeWidth);

  final List<String> data;
  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final double scale = size.width / 24;
    canvas.scale(scale);
    final Paint stroke = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..isAntiAlias = true;
    for (final String d in data) {
      canvas.drawPath(_parse(d), stroke);
    }
  }

  static final RegExp _token = RegExp(r'[A-Za-z]|-?\d+(?:\.\d+)?');

  static Path _parse(String d) {
    final Path path = Path();
    final List<String> t =
        _token.allMatches(d).map((Match m) => m.group(0)!).toList();
    int i = 0;
    double next() => double.parse(t[i++]);
    while (i < t.length) {
      final String cmd = t[i++];
      switch (cmd) {
        case 'M':
          path.moveTo(next(), next());
        case 'L':
          path.lineTo(next(), next());
        case 'C':
          path.cubicTo(next(), next(), next(), next(), next(), next());
        case 'Q':
          path.quadraticBezierTo(next(), next(), next(), next());
        case 'A':
          final double rx = next();
          final double ry = next();
          final double rotation = next();
          final bool large = next() == 1;
          final bool sweep = next() == 1;
          path.arcToPoint(
            Offset(next(), next()),
            radius: Radius.elliptical(rx, ry),
            rotation: rotation,
            largeArc: large,
            clockwise: sweep,
          );
        case 'Z':
          path.close();
        default:
          throw FormatException('Unsupported path command', cmd);
      }
    }
    return path;
  }

  @override
  bool shouldRepaint(_LucidePainter old) =>
      old.data != data || old.color != color || old.strokeWidth != strokeWidth;
}
