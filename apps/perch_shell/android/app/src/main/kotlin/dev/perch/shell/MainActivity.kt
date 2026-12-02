package dev.perch.shell

import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // super.onCreate creates the engine and runs Dart, so the pushed kernel
        // (if any) must already be in place before it is called.
        KernelSwap.apply(this, intent)
        super.onCreate(savedInstanceState)
    }
}
