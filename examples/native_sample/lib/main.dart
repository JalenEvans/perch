// A Perch sample with native code: an app-owned MethodChannel, a plugin that
// needs FlutterFragmentActivity (local_auth) and a bundled asset.
//
// Widgets only (no Material) so it looks the same on every Flutter version.
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:local_auth/local_auth.dart';

void main() => runApp(const SampleApp());

const MethodChannel _echo = MethodChannel('native_sample/echo');

class SampleApp extends StatefulWidget {
  const SampleApp({super.key});

  @override
  State<SampleApp> createState() => _SampleAppState();
}

class _SampleAppState extends State<SampleApp> {
  String _channel = 'channel: …';
  String _localAuth = 'local_auth: …';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    String channel;
    try {
      final version = await _echo.invokeMethod<String>('platformVersion');
      channel = 'channel: $version';
    } catch (e) {
      channel = 'channel error: $e';
    }
    String localAuth;
    try {
      final supported = await LocalAuthentication().isDeviceSupported();
      localAuth = 'local_auth isDeviceSupported: $supported';
    } catch (e) {
      localAuth = 'local_auth error: $e';
    }
    if (!mounted) return;
    setState(() {
      _channel = channel;
      _localAuth = localAuth;
    });
  }

  @override
  Widget build(BuildContext context) {
    const style = TextStyle(color: Color(0xFF000000), fontSize: 18);
    return Directionality(
      textDirection: TextDirection.ltr,
      child: ColoredBox(
        color: const Color(0xFFFFFFFF),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              const Text(
                'Sample v1',
                style: TextStyle(color: Color(0xFF000000), fontSize: 28),
              ),
              const SizedBox(height: 16),
              Image.asset(
                'assets/sample.png',
                width: 64,
                height: 64,
                errorBuilder: (context, error, stack) =>
                    Text('asset error: $error', style: style),
              ),
              const SizedBox(height: 16),
              Text(_channel, style: style),
              const SizedBox(height: 8),
              Text(_localAuth, style: style),
            ],
          ),
        ),
      ),
    );
  }
}
