import 'dart:io' show Platform;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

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
  String _prefs = 'prefs ...';
  String _docs = 'docs ...';
  String _canLaunch = 'canLaunch ...';

  @override
  void initState() {
    super.initState();
    _probePlugins();
  }

  // Plugin spike: shows each result, or `ERR <type>: <msg>` (for example a
  // MissingPluginException when the native half isn't in the shell).
  Future<void> _probePlugins() async {
    String err(Object e) => 'ERR ${e.runtimeType}: $e';
    try {
      final prefs = await SharedPreferences.getInstance();
      final launches = (prefs.getInt('launches') ?? 0) + 1;
      await prefs.setInt('launches', launches);
      _set(() => _prefs = 'prefs launches=$launches');
    } catch (e) {
      _set(() => _prefs = err(e));
    }
    try {
      final dir = await getApplicationDocumentsDirectory();
      _set(() => _docs = 'docs=${dir.path}');
    } catch (e) {
      _set(() => _docs = err(e));
    }
    try {
      final ok = await canLaunchUrl(Uri.parse('https://flutter.dev'));
      _set(() => _canLaunch = 'canLaunch=$ok');
    } catch (e) {
      _set(() => _canLaunch = err(e));
    }
  }

  void _set(VoidCallback fn) {
    if (mounted) setState(fn);
  }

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
                for (final line in [_prefs, _docs, _canLaunch])
                  Text(
                    line,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      fontSize: 14,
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
