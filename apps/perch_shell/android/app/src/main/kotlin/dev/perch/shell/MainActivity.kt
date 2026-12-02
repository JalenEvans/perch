package dev.perch.shell

import android.content.Context
import android.os.Bundle
import android.util.Log
import io.flutter.embedding.android.FlutterActivity

class MainActivity : FlutterActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        // super.onCreate creates the engine and runs Dart, so the pushed kernel
        // and asset overlay (if any) must already be in place before it is
        // called.
        // Project assets only make sense with the project's kernel: a shell
        // running its own app must never see a project's AssetManifest or
        // shaders.
        if (KernelSwap.apply(this, intent)) {
            AssetOverlay.apply(resources, filesDir)
        } else {
            Log.i("Perch", "No asset overlay (pushed kernel not in use)")
        }
        super.onCreate(savedInstanceState)
    }

    /**
     * FlutterEngine reads assets through createPackageContext(ownPackage)
     * .getAssets(). The platform's ContextImpl.createPackageContextAsUser
     * builds that context's Resources with a null resourcesLoader, so it
     * would not see the overlay AssetOverlay added to this activity's
     * Resources. Returning this activity for our own package keeps the
     * engine on the overlaid AssetManager. The flags are ignored for our own
     * package, which is fine for a context the engine only reads assets from.
     */
    override fun createPackageContext(packageName: String, flags: Int): Context {
        if (packageName == this.packageName) return this
        return super.createPackageContext(packageName, flags)
    }
}
