package dev.perch.shell

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.Log
import dev.perch.shell.wifi.LaunchFlags
import dev.perch.shell.wifi.Mode
import dev.perch.shell.wifi.ModeResolver
import dev.perch.shell.wifi.ProjectStore
import dev.perch.shell.wifi.resolveStartMode
import dev.perch.shell.wifi.vmServiceEngineArgs
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import java.io.File
import java.net.NetworkInterface

class MainActivity : FlutterActivity() {
    private var wifi: WifiController? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // super.onCreate creates the engine and runs Dart, so the kernel and
        // the asset overlay (if any) must already be in place before it is
        // called. Project assets only make sense with the project's kernel: a
        // shell running its own app (the launcher) must never see a project's
        // AssetManifest or shaders.
        val root = File(filesDir, "perch")
        val shellVersion = versionName(this) ?: ""
        val flags = LaunchFlags(root)
        // Read before booting: a perch://connect (or landing) link that
        // started the app means the user scanned a code to pair, which the
        // launcher does, even when adb or a Wi-Fi project would boot.
        // The pending link is always consumed, so a stale one (from a warm
        // scan's interrupted restart) never outlives this start.
        val pending = flags.takePendingLink()
        // A re-creation from recents/history (or after a process death)
        // replays the old intent: its link was already used.
        val fromHistory = savedInstanceState != null ||
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        val intentLink = if (fromHistory) null else WifiController.linkOf(intent)
        // Used once: a later re-creation must not read it again.
        if (intentLink != null) setIntent(Intent(intent).setData(null))
        val link = intentLink ?: pending
        val launcherRequested = flags.takeLauncherRequest()
        val resolved = if (launcherRequested) Mode.Launcher else resolveMode(root, shellVersion)
        var mode = resolveStartMode(resolved, link, launcherRequested)
        Log.i(TAG, "Mode: $mode")

        when (val m = mode) {
            Mode.Adb -> {
                // The adb path, as before: the pushed kernel and assets.
                if (KernelSwap.apply(this, intent, File(root, KERNEL))) {
                    AssetOverlay.apply(resources, File(root, "res"))
                } else {
                    Log.i(TAG, "No asset overlay (pushed kernel not in use)")
                }
            }
            is Mode.Wifi -> {
                val store = ProjectStore(root)
                val args = vmServiceEngineArgs(networkInterfaces())
                if (KernelSwap.apply(this, intent, store.kernelFile(m.projectId), args)) {
                    AssetOverlay.apply(resources, store.assetsRoot(m.projectId))
                } else {
                    Log.i(TAG, "The Wi-Fi project could not be booted; showing the launcher")
                    mode = Mode.Launcher
                }
            }
            Mode.Launcher -> KernelSwap.apply(this, intent, null)
        }

        wifi = WifiController(this, mode, shellVersion, root, link)
        super.onCreate(savedInstanceState)
    }

    /** What [ModeResolver] says to boot (the launcher when it cannot tell). */
    private fun resolveMode(root: File, shellVersion: String): Mode {
        // A shell without a version name can't vouch for any kernel.
        if (shellVersion.isEmpty()) return Mode.Launcher
        return try {
            ModeResolver(root, shellVersion).resolve()
        } catch (e: Exception) {
            Log.e(TAG, "Could not resolve the mode; showing the launcher", e)
            Mode.Launcher
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        wifi?.attach(flutterEngine.dartExecutor.binaryMessenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        wifi?.detach()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        wifi?.onNewIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        wifi?.onResume()
    }

    override fun onPause() {
        wifi?.onPause()
        super.onPause()
    }

    override fun onDestroy() {
        wifi?.onDestroy()
        super.onDestroy()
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

    private companion object {
        const val TAG = "Perch"
        const val KERNEL = "kernel_blob.bin"

        /** The interfaces and their addresses, for the VM service binding. */
        fun networkInterfaces(): Map<String, List<String>> = try {
            val out = LinkedHashMap<String, List<String>>()
            NetworkInterface.getNetworkInterfaces()?.toList()?.forEach { nic ->
                if (nic.isUp) {
                    out[nic.name] = nic.inetAddresses.toList().mapNotNull { it.hostAddress }
                }
            }
            out
        } catch (e: Exception) {
            emptyMap()
        }

        /** This APK's versionName, e.g. `3.50.0-perch-371f77202a73-t3a7727b3`. */
        // getPackageInfo(String, Int) is deprecated on API 33+, but its
        // replacement doesn't exist on our minSdk (30).
        @Suppress("DEPRECATION")
        fun versionName(context: Context): String? =
            context.packageManager.getPackageInfo(context.packageName, 0).versionName
    }
}
