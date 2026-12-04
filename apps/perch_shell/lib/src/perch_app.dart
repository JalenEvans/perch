import 'package:flutter/foundation.dart'
    show TargetPlatform, defaultTargetPlatform;
import 'package:flutter/widgets.dart';

import 'brand.dart';
import 'launcher.dart';
import 'launcher_client.dart';

/// Root widget of the Perch shell: the launcher.
class PerchApp extends StatelessWidget {
  const PerchApp({this.platformLabel, this.client, this.now, super.key});

  /// Overrides the label derived from [defaultTargetPlatform].
  final String? platformLabel;

  /// The native host's channel; the real one if null (tests pass a fake).
  final LauncherClient? client;

  /// The clock for the "last used" labels; [DateTime.now] if null.
  final DateTime Function()? now;

  @override
  Widget build(BuildContext context) {
    final String label = platformLabel ?? _labelFor(defaultTargetPlatform);
    return WidgetsApp(
      color: PerchColors.background,
      debugShowCheckedModeBanner: false,
      pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) =>
          perchRoute<T>(builder, settings: settings),
      home: Launcher(platformLabel: label, client: client, now: now),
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
