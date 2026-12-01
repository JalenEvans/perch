package dev.perch.shell

import android.content.Context
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.util.PathUtils
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * Spike: boots a kernel pushed over adb instead of the shell's own Dart.
 *
 * How the debug engine finds its Dart code (Flutter 3.50.0 engine sources):
 * - FlutterLoader.startInitialization extracts `flutter_assets/kernel_blob.bin`
 *   from the APK into `PathUtils.getDataDirectory(ctx)` (= app_flutter/) via
 *   ResourceExtractor. Extraction only re-runs when the APK's version code or
 *   lastUpdateTime changes; existing files are never overwritten.
 * - FlutterLoader.ensureInitializationComplete hands that path to the engine as
 *   the kernel, and the engine maps the file only when it runs the Dart
 *   entrypoint.
 *
 * So once both loader calls have returned, and before FlutterActivity creates
 * its engine, we can replace the extracted file and the engine boots our kernel.
 */
object KernelSwap {
    private const val TAG = "Perch"
    private const val KERNEL = "kernel_blob.bin"

    // Marks the extracted kernel as replaced, so a later launch without a
    // pushed kernel knows to put the APK's own kernel back. ResourceExtractor
    // won't restore it because the file already exists.
    private const val SWAPPED_MARKER = ".perch_kernel_swapped"

    /** Must run on the main thread before FlutterActivity.onCreate. */
    fun apply(context: Context) {
        val appContext = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()

        // Run the loader now (later calls are no-ops) so extraction is
        // finished before we touch the file. Because we initialize first with
        // null args, any engine flags carried by the launch intent are
        // currently ignored (the engine's own later call is a no-op).
        // TODO: pass the intent's engine flags here once launches carry them.
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, null)

        // findAppBundlePath() is the assets dir name ("flutter_assets").
        val assetsDirName = loader.findAppBundlePath()
        val assetsDir = File(PathUtils.getDataDirectory(appContext), assetsDirName)
        val target = File(assetsDir, KERNEL)
        val marker = File(assetsDir, SWAPPED_MARKER)

        if (!target.exists()) {
            // Only debug/JIT builds extract a kernel. Nothing to swap.
            Log.i(TAG, "No extracted kernel at ${target.path}; not swapping")
            return
        }

        // The CLI pushes to /data/local/tmp, then `run-as dev.perch.shell cp`s
        // it here, because adb shell can't write the app's external files dir
        // on API 30. Resolves to /data/user/0/dev.perch.shell/files.
        val pushed = File(appContext.filesDir, "perch/$KERNEL")

        try {
            if (pushed.isFile) {
                // Marker first: if we die after it but before the swap, the
                // next launch just does a harmless restore. The other order
                // could leave a swapped kernel with no marker to undo it.
                marker.createNewFile()
                replaceAtomically(target) { tmp -> pushed.copyTo(tmp, overwrite = true) }
                Log.i(TAG, "Swapped kernel: ${pushed.path} -> ${target.path}")
            } else if (marker.exists()) {
                // A previous launch swapped the kernel; restore the APK's copy.
                replaceAtomically(target) { tmp ->
                    appContext.assets.open("$assetsDirName/$KERNEL").use { input ->
                        tmp.outputStream().use { output -> input.copyTo(output) }
                    }
                }
                marker.delete()
                Log.i(TAG, "No pushed kernel at ${pushed.path}; restored APK kernel at ${target.path}")
            } else {
                Log.i(TAG, "No pushed kernel at ${pushed.path}; booting APK kernel at ${target.path}")
            }
        } catch (e: Exception) {
            // Whatever the copy did, the target is either fully old or fully
            // new, so we can still boot.
            Log.e(TAG, "Kernel swap failed; booting ${target.path} as is", e)
        }
    }

    /** Writes [target] through a temp file in the same dir, then renames it. */
    private fun replaceAtomically(target: File, write: (File) -> Unit) {
        val tmp = File(target.parentFile, "$KERNEL.perch-tmp")
        try {
            write(tmp)
            Files.move(
                tmp.toPath(),
                target.toPath(),
                StandardCopyOption.REPLACE_EXISTING,
                StandardCopyOption.ATOMIC_MOVE,
            )
        } finally {
            tmp.delete()
        }
    }
}
