package dev.perch.loader

import android.app.Activity
import android.app.Application
import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import android.view.WindowManager
import dev.perch.shell.wifi.BootPlan
import dev.perch.shell.wifi.LaunchFlags
import dev.perch.shell.wifi.NetworkGate
import dev.perch.shell.wifi.ProjectSessionLoop
import dev.perch.shell.wifi.ProjectStore
import dev.perch.shell.wifi.ScreenAwakePolicy
import dev.perch.shell.wifi.SessionStore
import dev.perch.shell.wifi.ShakeDetector
import dev.perch.shell.wifi.FileSwapMarker
import dev.perch.shell.wifi.engineArgsFor
import dev.perch.shell.wifi.VmServiceUriCache
import dev.perch.shell.wifi.resolveBootPlan
import dev.perch.shell.wifi.performSwap
import dev.perch.shell.wifi.vmServiceEngineArgs
import io.flutter.FlutterInjector
import io.flutter.util.PathUtils
import java.io.File
import java.net.NetworkInterface
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/**
 * The Wi-Fi part of the Perch loader, in a project shell of an app that
 * compiles Kotlin. PerchProvider calls [boot] by reflection (a Java-only app
 * has no such class and keeps the adb-only loader).
 *
 * [boot] decides what the engine runs ([resolveBootPlan]: the adb kernel, the
 * Wi-Fi project or the app's own build), swaps the extracted kernel with
 * [performSwap] (the marker holds the kernel id, or `pending` while the file
 * is being replaced), passes the VM service binding for Wi-Fi only when the
 * Wi-Fi project really boots ([engineArgsFor]), and then registers the
 * activity callbacks that run a [ProjectSessionLoop] while the app's Flutter
 * activity is in the foreground.
 */
object PerchProjectWifi {
    private const val TAG = "Perch"
    private const val KERNEL = "kernel_blob.bin"
    private const val SWAPPED_MARKER = ".perch_kernel_swapped"

    // How long boot waits for Flutter to finish extracting the APK's kernel
    // (the first start after an install copies it).
    private const val EXTRACTION_MS = 5_000L

    /**
     * Called on the main thread when the user shakes the phone while a Wi-Fi
     * project is in front; [boot] points it at the dev menu.
     */
    @JvmStatic
    @Volatile
    var onShake: ((Activity) -> Unit)? = null

    @Volatile private var registered = false

    /**
     * Prepares the engine for this process. Returns the asset overlay root to
     * add when the swapped-in kernel runs with one, else null.
     */
    @JvmStatic
    fun boot(context: Context): String? {
        val app = context.applicationContext ?: context
        val root = File(app.filesDir, "perch")
        val version = PerchProjectApp.versionName(app) ?: ""
        val installedAt = PerchProjectApp.installedAt(app)
        // A one-shot request (the dev menu) to run the app's own build.
        val ownBuild = try {
            LaunchFlags(root).takeLauncherRequest()
        } catch (e: Exception) {
            false
        }
        val plan = try {
            if (version.isEmpty()) BootPlan(dev.perch.shell.wifi.BootSource.OwnBuild, null, null, null)
            else resolveBootPlan(root, version, ownBuild, installedAt)
        } catch (e: Exception) {
            Log.e(TAG, "Could not resolve what to boot; running the app's own build", e)
            BootPlan(dev.perch.shell.wifi.BootSource.OwnBuild, null, null, null)
        }
        Log.i(TAG, "Wanted: ${plan.source}")

        // The order matters. startInitialization extracts the APK's kernel in
        // the background; the swap must come after that (an extraction after
        // it would put the APK's kernel back under a marker that names
        // ours). The engine args are fixed by ensureInitializationComplete
        // and must come from the plan that really boots (a failed Wi-Fi swap
        // must not bind the VM service to Wi-Fi), so the swap also comes
        // before it. No FlutterEngine exists yet: this provider runs before
        // the Application and every activity.
        val loader = FlutterInjector.instance().flutterLoader()
        loader.startInitialization(app)
        val assetsDirName = loader.findAppBundlePath()
        val dataDir = File(PathUtils.getDataDirectory(app))
        val target = File(dataDir, "$assetsDirName/$KERNEL")
        val booted = if (!awaitExtraction(dataDir, installedAt) || !target.isFile) {
            // Only debug (JIT) builds extract a kernel; and without a finished
            // extraction nothing may be touched.
            Log.i(TAG, "No extracted kernel at ${target.path}; not swapping")
            ownBuildPlan
        } else {
            performSwap(
                plan,
                FileSwapMarker(File(target.parentFile, SWAPPED_MARKER)),
                copy = { replaceAtomically(target) { tmp -> plan.kernel!!.copyTo(tmp, overwrite = true) } },
                restore = {
                    replaceAtomically(target) { tmp ->
                        app.assets.open("$assetsDirName/$KERNEL").use { input ->
                            tmp.outputStream().use { output -> input.copyTo(output) }
                        }
                    }
                },
            )
        }
        if (booted != plan) Log.w(TAG, "Could not boot ${plan.source}; running the app's own build")
        Log.i(TAG, "Boot: ${booted.source}")

        val args = engineArgsFor(booted, networkInterfaces())
        loader.ensureInitializationComplete(app, if (args.isEmpty()) null else args.toTypedArray())

        // Only now, with what really runs, so nothing claims a project runs
        // when it does not.
        if (onShake == null) onShake = { activity -> showDevMenu(activity, root, version, booted) }
        (app as? Application)?.let { register(it, root, version, booted) }
        // The VM service line is read as soon as it is printed: Android's
        // log rotates.
        if (booted.source is dev.perch.shell.wifi.BootSource.Wifi) startReadingVmService()
        return booted.overlayRoot?.path
    }

    private val ownBuildPlan = BootPlan(dev.perch.shell.wifi.BootSource.OwnBuild, null, null, null)

    /**
     * Waits (up to [EXTRACTION_MS]) until Flutter's ResourceExtractor is done
     * with this install: it writes `res_timestamp-<versionCode>-<lastUpdateTime>`
     * in [dataDir] after extracting (and leaves an existing one alone when
     * nothing changed). True when it is there; false at once when
     * [installedAt] is unknown (<= 0), and after a logged timeout.
     */
    private fun awaitExtraction(dataDir: File, installedAt: Long): Boolean {
        // Without the install time the file can't be recognised: don't wait.
        if (installedAt <= 0L) {
            Log.w(TAG, "The app's install time is unknown; not swapping the kernel")
            return false
        }
        val suffix = "-$installedAt"
        fun done() = dataDir.list()?.any { it.startsWith("res_timestamp-") && it.endsWith(suffix) } == true
        val deadline = System.currentTimeMillis() + EXTRACTION_MS
        while (!done()) {
            if (System.currentTimeMillis() > deadline) {
                // Named, so a renamed file in a future engine is obvious.
                Log.w(
                    TAG,
                    "Flutter's extraction did not finish within $EXTRACTION_MS ms: no " +
                        "res_timestamp-*-$installedAt in ${dataDir.path}; not swapping the kernel",
                )
                return false
            }
            try {
                Thread.sleep(10)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
                return false
            }
        }
        return true
    }

    @Volatile private var menuShowing = false

    private fun showDevMenu(activity: Activity, root: File, version: String, plan: BootPlan) {
        if (menuShowing || activity.isFinishing) return
        try {
            val sessions = SessionStore(root)
            val store = ProjectStore(root)
            // None when perch serve forgot this phone: the menu still opens,
            // so the user can get back to the app's own build.
            val session = sessions.session()
            // The app's own name first (what the user sees on the phone),
            // the synced project's name only when the app has no label.
            val project = activity.applicationInfo.loadLabel(activity.packageManager).toString()
                .ifEmpty { null }
                ?: (plan.source as? dev.perch.shell.wifi.BootSource.Wifi)
                    ?.let { store.manifest(it.projectId)?.projectName }
            val model = PerchDevMenuSheet.Model(
                projectName = project,
                serverName = session?.serverName,
                serverAddress = session?.let { "${it.host}:${it.port}" },
                shellVersion = version,
            )
            // The one-shot request beats a pushed adb kernel too; forgetting
            // the Wi-Fi project alone would boot that kernel.
            fun ownBuild() {
                store.clearCurrent()
                LaunchFlags(root).requestLauncher()
                PerchProjectApp.restart(activity)
            }
            val actions = PerchDevMenuSheet.Actions(
                restartProject = { PerchProjectApp.restart(activity) },
                runOwnBuild = { ownBuild() },
                disconnect = {
                    sessions.clear()
                    ownBuild()
                },
            )
            menuShowing = true
            PerchDevMenuSheet(activity, model, actions).show { menuShowing = false }
        } catch (e: Exception) {
            // A debug aid must never take the app down.
            menuShowing = false
            Log.w(TAG, "Could not show the Perch menu", e)
        }
    }

    private fun replaceAtomically(target: File, write: (File) -> Unit) {
        val tmp = File(target.parentFile, "$KERNEL.perch-tmp")
        try {
            write(tmp)
            Files.move(
                tmp.toPath(), target.toPath(),
                StandardCopyOption.REPLACE_EXISTING, StandardCopyOption.ATOMIC_MOVE,
            )
        } finally {
            tmp.delete()
        }
    }

    private fun register(app: Application, root: File, version: String, plan: BootPlan) {
        if (registered) return
        registered = true
        app.registerActivityLifecycleCallbacks(object : Application.ActivityLifecycleCallbacks {
            private var driver: SessionDriver? = null

            private fun isFlutter(a: Activity) =
                a is PerchFlutterActivity || a is PerchFlutterFragmentActivity

            override fun onActivityCreated(activity: Activity, savedInstanceState: Bundle?) {
                if (!isFlutter(activity)) return
                driver?.destroy()
                driver = SessionDriver(activity, root, version, plan)
            }

            override fun onActivityResumed(activity: Activity) {
                driver?.takeIf { it.activity === activity }?.resume()
            }

            override fun onActivityPaused(activity: Activity) {
                driver?.takeIf { it.activity === activity }?.pause()
            }

            override fun onActivityDestroyed(activity: Activity) {
                val d = driver ?: return
                if (d.activity !== activity) return
                d.destroy()
                driver = null
            }

            override fun onActivityStarted(activity: Activity) {}
            override fun onActivityStopped(activity: Activity) {}
            override fun onActivitySaveInstanceState(activity: Activity, outState: Bundle) {}
        })
    }

    private fun networkInterfaces(): Map<String, List<String>> = try {
        val out = LinkedHashMap<String, List<String>>()
        NetworkInterface.getNetworkInterfaces()?.toList()?.forEach { nic ->
            if (nic.isUp) out[nic.name] = nic.inetAddresses.toList().mapNotNull { it.hostAddress }
        }
        out
    } catch (e: Exception) {
        emptyMap()
    }

    /**
     * Runs a [ProjectSessionLoop] for [activity] while it is resumed (one
     * worker per resume; a pause ends it), keeps the screen on while in
     * contact with perch serve, and, for a Wi-Fi project, reports shakes to
     * [onShake].
     */
    private class SessionDriver(
        val activity: Activity,
        root: File,
        private val version: String,
        private val plan: BootPlan,
    ) {
        private val sessions = SessionStore(root)
        private val store = ProjectStore(root)
        private val main = Handler(Looper.getMainLooper())
        private val awake = ScreenAwakePolicy(System::currentTimeMillis)
        private val recheckScreen = Runnable { refreshScreen() }

        @Volatile private var resumed = false
        @Volatile private var generation = 0

        @Volatile private var defaultNetwork: Network? = null
        @Volatile private var blockedKnown = false
        @Volatile private var blocked = true
        private var networkCallback: ConnectivityManager.NetworkCallback? = null
        private var sensorListener: SensorEventListener? = null

        private val gate = NetworkGate(
            isResumed = { resumed },
            isNetworkAvailable = { defaultNetwork != null && blockedKnown && !blocked },
        )

        init {
            trackNetwork()
        }

        fun resume() {
            resumed = true
            val mine = ++generation
            refreshScreen()
            // Only a Wi-Fi project listens: shaking the app's own (or an adb)
            // build, say on a handheld scanner, must do nothing of Perch's.
            if (plan.source is dev.perch.shell.wifi.BootSource.Wifi) startShake()
            Thread({ work(mine) }, "perch-session").apply { isDaemon = true }.start()
        }

        fun pause() {
            resumed = false
            generation++
            stopShake()
        }

        fun destroy() {
            pause()
            main.removeCallbacks(recheckScreen)
            val callback = networkCallback ?: return
            networkCallback = null
            try {
                (activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)
                    ?.unregisterNetworkCallback(callback)
            } catch (e: RuntimeException) {
                // Already gone.
            }
        }

        private fun current(gen: Int) = resumed && gen == generation

        private fun work(gen: Int) {
            if (sessions.session() == null) {
                Log.i(TAG, "Not paired with perch serve: nothing to talk to")
                return
            }
            // Right after a (re)start Android may block the app's network for
            // a moment: wait for it instead of firing into it.
            if (networkCallback == null) {
                Log.i(TAG, "Network state not followed: talking to perch serve at once")
            } else if (!gate.canStart()) {
                Log.i(TAG, "Waiting for the network (up to $GATE_MS ms)")
                val ready = gate.awaitReady(GATE_MS)
                Log.i(
                    TAG,
                    if (ready) {
                        "Network ready"
                    } else {
                        "Network still not ready after $GATE_MS ms (available=" +
                            "${defaultNetwork != null}, blocked=${if (blockedKnown) blocked else "unknown"}); " +
                            "trying anyway"
                    },
                )
            }
            if (!current(gen)) {
                Log.i(TAG, "Paused before talking to perch serve")
                return
            }
            ProjectSessionLoop(
                sessions = sessions,
                store = store,
                plan = plan,
                shellVersionName = version,
                awake = awake,
                isResumed = { current(gen) },
                // Never waits: the loop asks again each round until found.
                vmServiceUri = vmServiceUris::get,
                restart = { restart() },
                sleep = { ms -> sleep(ms) },
                onAwakeChanged = { main.post { refreshScreen() } },
                packageName = activity.packageName,
                log = { Log.i(TAG, it) },
            ).run()
            Log.i(TAG, "Stopped talking to perch serve (paused, unpaired or restarting)")
        }

        private fun trackNetwork() {
            val manager = activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
                ?: return
            val callback = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) {
                    defaultNetwork = network
                    blockedKnown = false
                }

                override fun onBlockedStatusChanged(network: Network, isBlocked: Boolean) {
                    if (network != defaultNetwork) return
                    blocked = isBlocked
                    blockedKnown = true
                    Log.i(TAG, if (isBlocked) "Network blocked for this app" else "Network available")
                }

                override fun onLost(network: Network) {
                    if (network == defaultNetwork) {
                        defaultNetwork = null
                        blockedKnown = false
                        Log.i(TAG, "Network lost")
                    }
                }
            }
            try {
                manager.registerDefaultNetworkCallback(callback)
                networkCallback = callback
            } catch (e: RuntimeException) {
                Log.w(TAG, "Could not follow the network state", e)
            }
        }

        /** FLAG_KEEP_SCREEN_ON while in contact with perch serve. Main thread. */
        private fun refreshScreen() {
            main.removeCallbacks(recheckScreen)
            val left = awake.awakeForMs()
            if (left != null && resumed) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                main.postDelayed(recheckScreen, left + 1)
            } else {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
        }

        private fun startShake() {
            if (sensorListener != null) return
            val manager = activity.getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
            val sensor = manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
            val detector = ShakeDetector()
            val listener = object : SensorEventListener {
                override fun onSensorChanged(event: SensorEvent) {
                    val v = event.values
                    if (detector.onSample(v[0], v[1], v[2], event.timestamp)) {
                        main.post { onShake?.invoke(activity) }
                    }
                }

                override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
            }
            manager.registerListener(listener, sensor, SensorManager.SENSOR_DELAY_GAME)
            sensorListener = listener
        }

        private fun stopShake() {
            val listener = sensorListener ?: return
            (activity.getSystemService(Context.SENSOR_SERVICE) as? SensorManager)?.unregisterListener(listener)
            sensorListener = null
        }

        /**
         * A fresh process from the app's launch intent. Only runs while the
         * activity is resumed (the loop's isResumed): Android blocks activity
         * starts from the background.
         */
        private fun restart() {
            Log.i(TAG, "Restarting")
            PerchProjectApp.restart(activity)
        }

        private fun sleep(ms: Long) {
            try {
                Thread.sleep(ms)
            } catch (e: InterruptedException) {
                Thread.currentThread().interrupt()
            }
        }
    }

    private const val GATE_MS = 15_000L
    private const val VM_TRIES = 60
    private const val VM_RETRY_MS = 500L

    /** This process's VM service URI, read from its own log once found. */
    private val vmServiceUris = VmServiceUriCache {
        val process = ProcessBuilder("logcat", "-v", "raw", "-d", "--pid=${Process.myPid()}")
            .redirectErrorStream(true).start()
        val lines = process.inputStream.bufferedReader().readLines()
        process.waitFor()
        lines
    }

    /** Primes [vmServiceUris] in the background until the line is there. */
    private fun startReadingVmService() {
        Thread({
            repeat(VM_TRIES) {
                if (vmServiceUris.get() != null) return@Thread
                try {
                    Thread.sleep(VM_RETRY_MS)
                } catch (e: InterruptedException) {
                    return@Thread
                }
            }
            Log.w(TAG, "No VM service URI in this process's log")
        }, "perch-vm-service").apply { isDaemon = true }.start()
    }
}

/** What the loader needs to know about the app, and how it restarts it. */
internal object PerchProjectApp {
    @Suppress("DEPRECATION")
    fun versionName(context: Context): String? = try {
        context.packageManager.getPackageInfo(context.packageName, 0).versionName
    } catch (e: Exception) {
        null
    }

    /** `PackageInfo.lastUpdateTime`: an install re-extracts the APK's kernel. */
    @Suppress("DEPRECATION")
    fun installedAt(context: Context): Long = try {
        context.packageManager.getPackageInfo(context.packageName, 0).lastUpdateTime
    } catch (e: Exception) {
        0L
    }

    /**
     * Starts the app afresh from its launch intent and ends this process.
     *
     * Call it only while the app is in the foreground (its activity resumed):
     * Android blocks activity starts from the background, so a restart then
     * would just kill the process. The session loop only restarts while
     * resumed (its isResumed), and the connect activity is in front when it
     * restarts; keep that true for any new caller.
     */
    fun restart(context: Context) {
        val intent = context.packageManager.getLaunchIntentForPackage(context.packageName)
        if (intent != null) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            context.startActivity(intent)
        }
        Process.killProcess(Process.myPid())
    }
}
