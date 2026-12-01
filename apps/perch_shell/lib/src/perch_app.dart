import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import 'waiting_screen.dart';

/// Root widget of the Perch shell.
class PerchApp extends StatelessWidget {
  const PerchApp({this.platformLabel, super.key});

  /// Overrides the label derived from [defaultTargetPlatform].
  final String? platformLabel;

  @override
  Widget build(BuildContext context) {
    final String label = platformLabel ?? _labelFor(defaultTargetPlatform);
    return WidgetsApp(
      color: const Color(0xFF121212),
      builder: (BuildContext context, Widget? child) =>
          WaitingScreen(platformLabel: label),
    );
  }
}

String _labelFor(TargetPlatform platform) {
  switch (platform) {
    case TargetPlatform.android:
      return 'Android';
    case TargetPlatform.iOS:
      return 'iOS';
    default:
      return platform.name;
  }
}
