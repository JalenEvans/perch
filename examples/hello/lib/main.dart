import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';

void main() {
  runApp(const HelloApp());
}

/// Widgets-only demo (no material/cupertino) for observing hot reload vs
/// restart: edit the greeting and watch whether the counter resets.
class HelloApp extends StatefulWidget {
  const HelloApp({super.key});

  @override
  State<HelloApp> createState() => _HelloAppState();
}

class _HelloAppState extends State<HelloApp> {
  int _count = 0;

  @override
  Widget build(BuildContext context) {
    return WidgetsApp(
      color: const Color(0xFF0B3D91),
      pageRouteBuilder: <T>(RouteSettings settings, WidgetBuilder builder) {
        return PageRouteBuilder<T>(
          settings: settings,
          pageBuilder: (context, _, __) => builder(context),
        );
      },
      home: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: () => setState(() => _count++),
        child: ColoredBox(
          color: const Color(0xFFFFFFFF),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Semantics(
                  label: 'perch asset',
                  image: true,
                  child: Image.asset(
                    'assets/perch.png',
                    width: 128,
                    height: 128,
                  ),
                ),
                const SizedBox(height: 24),
                const Text(
                  'Hello from Perch v1',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 40,
                    fontWeight: FontWeight.bold,
                    color: Color(0xFF000000),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'Taps: $_count',
                  style: const TextStyle(
                    fontSize: 28,
                    color: Color(0xFF000000),
                  ),
                ),
                const SizedBox(height: 24),
                Text(
                  'Platform: ${Platform.operatingSystem} / '
                  'isAndroid=${Platform.isAndroid}',
                  style: const TextStyle(
                    fontSize: 18,
                    color: Color(0xFF000000),
                  ),
                ),
                Text(
                  'defaultTargetPlatform: ${defaultTargetPlatform.name}',
                  style: const TextStyle(
                    fontSize: 18,
                    color: Color(0xFF000000),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
