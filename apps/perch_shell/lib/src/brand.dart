import 'package:flutter/painting.dart';

/// The shell's type: Android's system face (other platforms fall back).
const String kFontFamily = 'Roboto';

/// The Perch palette: brand ink and off-white on a dark background.
class PerchColors {
  PerchColors._();

  /// The screen background (also the Android dark splash).
  static const Color background = Color(0xFF121212);

  /// Brand ink, used for cards on the dark background and for the bird.
  static const Color ink = Color(0xFF1B1F2A);

  /// A slightly lighter ink for pressed rows and inputs.
  static const Color inkRaised = Color(0xFF242938);

  /// Brand off-white: the disc, primary text and the primary button.
  static const Color offWhite = Color(0xFFF2F4F8);

  /// Secondary text.
  static const Color muted = Color(0xFF9BA3B4);

  /// Tertiary text and disabled labels.
  static const Color faint = Color(0xFF6B7385);

  /// A hairline: 8% off-white.
  static const Color hairline = Color(0x14F2F4F8);

  /// Field and outline borders.
  static const Color border = Color(0xFF2C3140);

  /// Error text and its card.
  static const Color danger = Color(0xFFFF9A90);
  static const Color dangerSurface = Color(0xFF2B1B1E);
  static const Color dangerBorder = Color(0xFF5A2D32);

  /// A black scrim behind sheets.
  static const Color scrim = Color(0xA6000000);
}
