package com.example.fixture.kotlin_app

import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "fixture/native")
            .setMethodCallHandler { call, result ->
                if (call.method == "greeting") {
                    result.success("Hello from Kotlin")
                } else {
                    result.notImplemented()
                }
            }
    }
}
