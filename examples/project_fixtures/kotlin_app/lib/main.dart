import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

const MethodChannel _channel = MethodChannel('fixture/native');

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final prefs = await SharedPreferences.getInstance();
  final launches = (prefs.getInt('launches') ?? 0) + 1;
  await prefs.setInt('launches', launches);
  final greeting = await _channel.invokeMethod<String>('greeting');
  runApp(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Center(child: Text('$greeting, launch $launches')),
    ),
  );
}
