import 'package:flutter/services.dart' show appFlavor;
import 'package:flutter/widgets.dart';

void main() {
  runApp(const FlavorSampleApp());
}

/// Shows which flavor was built. `appFlavor` is set from the
/// FLUTTER_APP_FLAVOR define that `flutter run/build --flavor` passes.
class FlavorSampleApp extends StatelessWidget {
  const FlavorSampleApp({super.key});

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
      home: const ColoredBox(
        color: Color(0xFFFFFFFF),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Flavor sample',
                style: TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF000000),
                ),
              ),
              SizedBox(height: 16),
              Text(
                'flavor=${appFlavor ?? 'none'}',
                style: TextStyle(fontSize: 24, color: Color(0xFF000000)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
