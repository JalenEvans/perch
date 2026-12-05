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
 * Boots a project's kernel (pushed over adb, or synced over Wi-Fi) instead of
 * the shell's own Dart.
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
 *
 * Which kernel (if any) is the caller's choice (`wifi.ModeResolver`, which
 * also applies the adb kernel's `kernel.shell` stamp rule).
 */
object KernelSwap {
    private const val TAG = "Perch"
    private const val KERNEL = "kernel_blob.bin"

    // Marks the extracted kernel as replaced, so a later launch without a
    // kernel to swap knows to put the APK's own kernel back. ResourceExtractor
    // won't restore it because the file already exists. It holds the path of
    // the kernel that was swapped in.
    private const val SWAPPED_MARKER = ".perch_kernel_swapped"

    /**
     * Must run on the main thread before FlutterActivity.onCreate.
     *
     * [intent] is the launch intent; its engine flags (as sent by
     * `flutter run`-style launches) are forwarded to the engine, followed by
     * [extraArgs] (the Wi-Fi VM service binding).
     *
     * [kernel] is the kernel to boot, or null for the shell's own app.
     * Returns true when the engine will boot [kernel] (just swapped in, or
     * already in place), false when it boots the shell's own app (no kernel,
     * a restore, or an error).
     */
    fun apply(
        context: Context,
        intent: Intent?,
        kernel: File?,
        extraArgs: List<String> = emptyList(),
    ): Boolean {
        val appContext = context.applicationContext
        val loader = FlutterInjector.instance().flutterLoader()

        // Run the loader now (later calls are no-ops) so extraction is
        // finished before we touch the file. Since our call is the one that
        // counts, we must pass the launch intent's engine flags ourselves;
        // the engine's own later call (with the same flags) is a no-op.
        // TODO: move to the non-deprecated engine-flags API once support for
        // older Flutter versions (no replacement API) is dropped.
        loader.startInitialization(appContext)
        loader.ensureInitializationComplete(appContext, engineArgs(intent, extraArgs))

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

        return try {
            // A local non-null value: smart casts on it work with the older
            // Kotlin of old Flutter templates too.
            val source: File? = kernel?.takeIf { it.isFile }
            if (source != null &&
                marker.exists() &&
                markerSource(marker) == source.path &&
                target.length() == source.length() &&
                target.lastModified() >= source.lastModified()
            ) {
                // Our copy sets the target's mtime to the copy time, so a
                // target at least as new as the kernel (and the same size,
                // copied from the same file) is that file.
                Log.i(TAG, "Kernel unchanged; skipping copy: ${target.path}")
                true
            } else if (source != null) {
                // Marker first: if we die after it but before the swap, the
                // next launch just does a harmless copy or restore. The other
                // order could leave a swapped kernel with no marker to undo it.
                marker.writeText(source.path)
                replaceAtomically(target) { tmp -> source.copyTo(tmp, overwrite = true) }
                Log.i(TAG, "Swapped kernel: ${source.path} -> ${target.path}")
                true
            } else if (marker.exists()) {
                // A previous launch swapped the kernel; restore the APK's copy.
                replaceAtomically(target) { tmp ->
                    appContext.assets.open("$assetsDirName/$KERNEL").use { input ->
                        tmp.outputStream().use { output -> input.copyTo(output) }
                    }
                }
                marker.delete()
                Log.i(TAG, "No kernel to boot; restored APK kernel at ${target.path}")
                false
            } else {
                Log.i(TAG, "No kernel to boot; booting APK kernel at ${target.path}")
                false
            }
        } catch (e: Exception) {
            // Whatever the copy did, the target is either fully old or fully
            // new, so we can still boot. We can't vouch for the swapped
            // kernel here, so report it as not in use.
            Log.e(TAG, "Kernel swap failed; booting ${target.path} as is", e)
            false
        }
    }

    /** The kernel path the marker names ("" for an older, empty marker). */
    private fun markerSource(marker: File): String =
        try {
            marker.readText().trim()
        } catch (e: Exception) {
            ""
        }

    /** The launch intent's engine flags, then [extra]; null when there are none. */
    // FlutterShellArgs is deprecated in Flutter 3.50 but is the only API that
    // exists on every Flutter version the shell supports.
    @Suppress("DEPRECATION")
    private fun engineArgs(intent: Intent?, extra: List<String>): Array<String>? {
        val fromIntent = if (intent == null) null else FlutterShellArgs.fromIntent(intent).toArray()
        if (extra.isEmpty()) return fromIntent
        return (fromIntent ?: emptyArray()) + extra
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
