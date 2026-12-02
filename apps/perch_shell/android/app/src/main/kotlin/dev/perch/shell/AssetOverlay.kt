package dev.perch.shell

import android.content.res.Resources
import android.content.res.loader.ResourcesLoader
import android.content.res.loader.ResourcesProvider
import android.util.Log
import java.io.File

/**
 * Spike: serves the project's pushed Flutter assets on top of the shell's.
 *
 * The CLI pushes the project's assets to `filesDir/perch/res/assets/
 * flutter_assets/...`. A ResourcesLoader backed by a directory provider
 * (API 30) treats `<dir>/assets/...` like an APK's assets, so after
 * [Resources.addLoaders] the activity's AssetManager finds the pushed files
 * first and falls back to the APK for everything else. addLoaders changes
 * the existing AssetManager in place, so it must run before the engine is
 * created (before FlutterActivity.onCreate).
 */
object AssetOverlay {
    private const val TAG = "Perch"

    /** Must run on the main thread before FlutterActivity.onCreate. */
    fun apply(resources: Resources, filesDir: File) {
        val root = File(filesDir, "perch/res")
        val flutterAssets = File(root, "assets/flutter_assets")
        try {
            if (!flutterAssets.isDirectory) {
                Log.i(TAG, "No asset overlay")
                return
            }
            val loader = ResourcesLoader()
            // null AssetsProvider: the directory itself is the source.
            loader.addProvider(ResourcesProvider.loadFromDirectory(root.path, null))
            resources.addLoaders(loader)
            Log.i(TAG, "Asset overlay: ${root.path}")
        } catch (e: Exception) {
            // The shell must still boot, with the APK's own assets.
            Log.e(TAG, "Asset overlay failed; using the APK's assets", e)
        }
    }
}
