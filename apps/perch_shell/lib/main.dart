import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import 'src/waiting_screen.dart';

void main() {
  runApp(
    WidgetsApp(
      color: const Color(0xFF121212),
      builder: (BuildContext context, Widget? child) =>
          WaitingScreen(platformLabel: _platformLabel(defaultTargetPlatform)),
    ),
  );
}

String _platformLabel(TargetPlatform platform) {
  switch (platform) {
    case TargetPlatform.android:
      return 'Android';
    case TargetPlatform.iOS:
      return 'iOS';
    default:
      return platform.name;
  }
}
