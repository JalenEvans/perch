import 'package:flutter/widgets.dart';

import 'brand.dart';
import 'idle_header.dart';

/// Placeholder screen shown while Perch waits for a connection: the idle
/// visual (a breathing disc with ripples behind it, and cycling dots) centred
/// on the dark background.
class WaitingScreen extends StatelessWidget {
  const WaitingScreen({required this.platformLabel, super.key});

  /// Human-readable platform name, injected so it is testable.
  final String platformLabel;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: PerchColors.background,
      child: SafeArea(
        child: Center(child: IdleHeader(platformLabel: platformLabel)),
      ),
    );
  }
}
