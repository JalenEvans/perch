package dev.perch.shell

import android.content.Context
import android.content.Intent
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterShellArgs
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

    // Written by the CLI next to the pushed kernel: the versionName of the
    // shell the kernel was pushed for.
    private const val KERNEL_STAMP = "kernel.shell"

    // Marks the extracted kernel as replaced, so a later launch without a
    // pushed kernel knows to put the APK's own kernel back. ResourceExtractor
    // won't restore it because the file already exists.
    private const val SWAPPED_MARKER = ".perch_kernel_swapped"

    /**
     * Must run on the main thread before FlutterActivity.onCreate.
     *
     * [intent] is the launch intent; its engine flags (as sent by
     * `flutter run`-style launches) are forwarded to the engine.
     *
     * Returns true when the engine will boot the pushed kernel (just swapped
     * in, or already in place), false when it boots the shell's own app (no
     * pushed kernel, a stale stamp, a restore, or an error).
     */
    fun apply(context: Context, intent: Intent?): Boolean {
        val appContext = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()

        // Run the loader now (later calls are no-ops) so extraction is
        // finished before we touch the file. Since our call is the one that
        // counts, we must pass the launch intent's engine flags ourselves;
        // the engine's own later call (with the same flags) is a no-op.
        // TODO: move to the non-deprecated engine-flags API once support for
        // older Flutter versions (no replacement API) is dropped.
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, shellArgs(intent))

        // findAppBundlePath() is the assets dir name ("flutter_assets").
        val assetsDirName = loader.findAppBundlePath()
        val assetsDir = File(PathUtils.getDataDirectory(appContext), assetsDirName)
        val target = File(assetsDir, KERNEL)
        val marker = File(assetsDir, SWAPPED_MARKER)

        if (!target.exists()) {
            // Only debug/JIT builds extract a kernel. Nothing to swap.
            Log.i(TAG, "No extracted kernel at ${target.path}; not swapping")
            return false
        }

        // The CLI pushes to /data/local/tmp, then `run-as dev.perch.shell cp`s
        // it here, because adb shell can't write the app's external files dir
        // on API 30. Resolves to /data/user/0/dev.perch.shell/files.
        val pushed = File(appContext.filesDir, "perch/$KERNEL")

        return try {
            var usePushed = pushed.isFile

            // The CLI writes the shell versionName it pushed the kernel for
            // next to it. A kernel stamped for another shell (or not stamped)
            // was built for a different engine; booting it would likely crash.
            // Treat it as absent (so a swapped kernel gets restored) but leave
            // the file. (Comparing mtimes with the install time misfired: a
            // push right after an install can land in the same second.)
            if (usePushed) {
                val stampFile = File(appContext.filesDir, "perch/$KERNEL_STAMP")
                val stamp = if (stampFile.isFile) stampFile.readText().trim() else null
                val shellVersion = versionName(appContext)
                if (stamp == null || stamp != shellVersion) {
                    Log.i(
                        TAG,
                        "Ignoring pushed kernel stamped for ${stamp ?: "missing"} " +
                            "(shell is $shellVersion)",
                    )
                    usePushed = false
                }
            }

            if (usePushed &&
                marker.exists() &&
                target.length() == pushed.length() &&
                target.lastModified() >= pushed.lastModified()
            ) {
                // Our copy sets the target's mtime to the copy time, so a
                // target at least as new as the pushed file (and the same
                // size) is that file. The marker check makes sure the target
                // is a swapped kernel, not the APK's own; the marker stays.
                Log.i(TAG, "Kernel unchanged; skipping copy: ${target.path}")
                true
            } else if (usePushed) {
                // Marker first: if we die after it but before the swap, the
                // next launch just does a harmless restore. The other order
                // could leave a swapped kernel with no marker to undo it.
                marker.createNewFile()
                replaceAtomically(target) { tmp -> pushed.copyTo(tmp, overwrite = true) }
                Log.i(TAG, "Swapped kernel: ${pushed.path} -> ${target.path}")
                true
            } else if (marker.exists()) {
                // A previous launch swapped the kernel; restore the APK's copy.
                replaceAtomically(target) { tmp ->
                    appContext.assets.open("$assetsDirName/$KERNEL").use { input ->
                        tmp.outputStream().use { output -> input.copyTo(output) }
                    }
                }
                marker.delete()
                Log.i(TAG, "No pushed kernel at ${pushed.path}; restored APK kernel at ${target.path}")
                false
            } else {
                Log.i(TAG, "No pushed kernel at ${pushed.path}; booting APK kernel at ${target.path}")
                false
            }
        } catch (e: Exception) {
            // Whatever the copy did, the target is either fully old or fully
            // new, so we can still boot. We can't vouch for a pushed kernel
            // here, so report it as not in use.
            Log.e(TAG, "Kernel swap failed; booting ${target.path} as is", e)
            false
        }
    }

    /** The launch intent's engine flags, or null when there is no intent. */
    // FlutterShellArgs is deprecated in Flutter 3.50 but is the only API that
    // exists on every Flutter version the shell supports.
    @Suppress("DEPRECATION")
    private fun shellArgs(intent: Intent?): Array<String>? =
        if (intent == null) null else FlutterShellArgs.fromIntent(intent).toArray()

    /** This APK's versionName, e.g. `3.50.0-perch-371f77202a73-t3a7727b3`. */
    // getPackageInfo(String, Int) is deprecated on API 33+, but its
    // replacement doesn't exist on our minSdk (30).
    @Suppress("DEPRECATION")
    private fun versionName(context: Context): String? =
        context.packageManager.getPackageInfo(context.packageName, 0).versionName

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
