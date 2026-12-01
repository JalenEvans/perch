import 'package:flutter/widgets.dart';

/// Placeholder screen shown while Perch waits for a connection.
class WaitingScreen extends StatelessWidget {
  const WaitingScreen({required this.platformLabel, super.key});

  /// Human-readable platform name, injected so it is testable.
  final String platformLabel;

  static const Color _background = Color(0xFF121212);
  static const Color _foreground = Color(0xFFEEEEEE);

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: _background,
      child: SafeArea(
        child: Center(
          child: Semantics(
            container: true,
            label: 'Perch on $platformLabel: waiting for connection',
            child: ExcludeSemantics(
              child: DefaultTextStyle(
                style: const TextStyle(color: _foreground, fontSize: 18),
                textAlign: TextAlign.center,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Text(
                      'Perch',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w600,
                        letterSpacing: 2,
                      ),
                    ),
                    const SizedBox(height: 16),
                    const Text(
                      'Waiting for connection',
                      style: TextStyle(fontSize: 24),
                    ),
                    const SizedBox(height: 8),
                    Text(platformLabel),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
