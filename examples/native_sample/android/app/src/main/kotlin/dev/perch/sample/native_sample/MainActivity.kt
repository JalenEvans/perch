package dev.perch.sample.native_sample

import android.os.Build
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity, not FlutterActivity: local_auth's biometric prompt
// needs a FragmentActivity.
class MainActivity : FlutterFragmentActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // An app-owned channel (not from a plugin), to prove the project's own
        // native code runs.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "native_sample/echo")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "platformVersion" -> result.success("Android " + Build.VERSION.RELEASE)
                    else -> result.notImplemented()
                }
            }
    }
}
