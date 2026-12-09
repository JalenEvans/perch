package dev.perch.shell

import android.app.Activity
import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.ConnectivityManager
import android.net.Network
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Process
import android.util.Log
import android.view.WindowManager
import dev.perch.shell.wifi.Backoff
import dev.perch.shell.wifi.DeviceInfo
import dev.perch.shell.wifi.VmServiceUriCache
import dev.perch.shell.wifi.StatusAnnouncer
import dev.perch.shell.wifi.ClientIdentity
import dev.perch.shell.wifi.InstallIdStore
import dev.perch.shell.wifi.DeviceState
import dev.perch.shell.wifi.DeviceStatus
import dev.perch.shell.wifi.LaunchFlags
import dev.perch.shell.wifi.Mode
import dev.perch.shell.wifi.NetworkGate
import dev.perch.shell.wifi.PairOutcome
import dev.perch.shell.wifi.PairedSession
import dev.perch.shell.wifi.PerchHttp
import dev.perch.shell.wifi.ProjectStore
import dev.perch.shell.wifi.ScreenAwakePolicy
import dev.perch.shell.wifi.SessionManifest
import dev.perch.shell.wifi.SessionPoll
import dev.perch.shell.wifi.SessionStore
import dev.perch.shell.wifi.ShakeDetector
import dev.perch.shell.wifi.ShellKind
import dev.perch.shell.wifi.TakeResult
import dev.perch.shell.wifi.takeSession
import dev.perch.shell.wifi.incompatibleProjectMessage
import dev.perch.shell.wifi.isSafeProjectId
import dev.perch.shell.wifi.launcherStateMap
import dev.perch.shell.wifi.newAttemptId
import dev.perch.shell.wifi.pair
import dev.perch.shell.wifi.pollSession
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.security.SecureRandom
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors

/**
 * The Wi-Fi launcher's Android side, for one [activity] running in [mode]:
 * - in [Mode.Launcher], the `dev.perch/launcher` channel the Dart launcher UI
 *   talks to (getState, pair, openProject, forget, clearCache, disconnect;
 *   onState and onLink back);
 * - in [Mode.Launcher] and [Mode.Wifi], while the activity is resumed and the
 *   phone is paired: the session worker (long polls `perch serve`, syncs a new
 *   session and restarts into it, reports the status) and FLAG_KEEP_SCREEN_ON;
 * - in [Mode.Wifi], shake for the dev menu.
 * [Mode.Adb] gets none of it: the adb path is as it was.
 *
 * Never logs the token.
 */
class WifiController(
    private val activity: Activity,
    private val mode: Mode,
    private val shellVersion: String,
    root: File,
    private val launchLink: String?,
) {
    private val store = ProjectStore(root)
    private val sessions = SessionStore(root)

    // Sent with every pairing: perch serve replaces this phone's entry
    // instead of adding another one.
    private val installIds = InstallIdStore(root)
    private val flags = LaunchFlags(root)
    private val main = Handler(Looper.getMainLooper())
    private val calls: ExecutorService = Executors.newSingleThreadExecutor()

    private var channel: MethodChannel? = null

    @Volatile private var lastError: String? = null
    @Volatile private var resumed = false

    // Each started worker gets a generation; an older one stops at its next
    // check, so a quick pause/resume never runs two.
    @Volatile private var generation = 0

    // The default network and whether this app may use it (Android blocks an
    // app for a moment, e.g. right after it restarted itself). Written by the
    // ConnectivityManager callback, read by the gate.
    @Volatile private var defaultNetwork: Network? = null
    @Volatile private var blockedKnown = false
    @Volatile private var blocked = true
    private var networkCallback: ConnectivityManager.NetworkCallback? = null

    /** Requests start only when the activity is resumed and the network usable. */
    private val gate = NetworkGate(
        isResumed = { resumed },
        isNetworkAvailable = { defaultNetwork != null && blockedKnown && !blocked },
    )

    private var sensorListener: SensorEventListener? = null

    init {
        if (usesWifi) trackNetwork()
        // Read the VM service line right away: Android's log rotates.
        if (mode is Mode.Wifi) startReadingVmService()
    }

    /** Follows the default network and its blocked status (API 29+). */
    private fun trackNetwork() {
        val manager = activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager
            ?: return
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                defaultNetwork = network
                // onBlockedStatusChanged follows at once; until then, unknown.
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
            // Without the callback the gate never opens; better to not gate.
            Log.w(TAG, "Could not follow the network state", e)
            defaultNetwork = null
        }
    }

    private fun stopTrackingNetwork() {
        val callback = networkCallback ?: return
        networkCallback = null
        try {
            (activity.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager)
                ?.unregisterNetworkCallback(callback)
        } catch (e: RuntimeException) {
            // Already gone.
        }
    }

    /** The gate when network state is followed; null (no gating) otherwise. */
    private fun gateOrNull(): NetworkGate? = if (networkCallback != null) gate else null

    /**
     * Waits (up to [GATE_MS]) until a request may start, logging the wait
     * (never a token or attempt id). True when it may.
     */
    private fun awaitNetwork(what: String): Boolean {
        val g = gateOrNull() ?: return true
        if (g.canStart()) return true
        Log.i(TAG, "Waiting for the network before $what")
        val started = System.currentTimeMillis()
        val ready = g.awaitReady(GATE_MS)
        val waited = System.currentTimeMillis() - started
        Log.i(TAG, if (ready) "Network ready for $what after $waited ms" else "No network for $what after $waited ms")
        return ready
    }
    private var menuShowing = false

    private val usesWifi get() = mode != Mode.Adb

    // -- the launcher channel ------------------------------------------------

    /** Installs the launcher channel (only the launcher's own Dart uses it). */
    fun attach(messenger: BinaryMessenger) {
        if (mode != Mode.Launcher) return
        channel = MethodChannel(messenger, CHANNEL).also { ch ->
            ch.setMethodCallHandler { call, result -> handle(call, result) }
        }
    }

    fun detach() {
        channel?.setMethodCallHandler(null)
        channel = null
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getState" -> background(result) { state() }
            "pair" -> {
                val host = call.argument<String>("host")
                val port = call.argument<Number>("port")?.toInt()
                val code = call.argument<String>("code")
                if (host.isNullOrBlank() || port == null || port !in 1..65535 || code == null) {
                    result.error("bad_arguments", "pair needs host, port and code", null)
                    return
                }
                background(result) { pairWith(host.trim(), port, code) }
            }
            "openProject" -> {
                val id = call.argument<String>("id")
                if (id == null || !isSafeProjectId(id)) {
                    result.error("bad_arguments", "openProject needs a project id", null)
                    return
                }
                background(result) { openProject(id) }
            }
            "forget" -> {
                val id = call.argument<String>("id")
                if (id == null || !isSafeProjectId(id)) {
                    result.error("bad_arguments", "forget needs a project id", null)
                    return
                }
                background(result) {
                    store.forget(id)
                    pushState()
                    null
                }
            }
            "clearCache" -> background(result) {
                File(store.root, "cache").deleteRecursively()
                File(store.root, "tmp").deleteRecursively()
                null
            }
            "disconnect" -> background(result) {
                disconnect()
                null
            }
            else -> result.notImplemented()
        }
    }

    /** Runs [work] off the main thread and answers [result] on it. */
    private fun background(result: MethodChannel.Result, work: () -> Any?) {
        calls.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: LauncherError) {
                main.post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                Log.e(TAG, "Launcher call failed", e)
                main.post { result.error("failed", e.message ?: e.javaClass.simpleName, null) }
            }
        }
    }

    private class LauncherError(val code: String, message: String) : Exception(message)

    private fun state(): Map<String, Any?> {
        val recents = store.recents()
        val manifests = recents.associate { it.id to store.manifest(it.id) }
        return launcherStateMap(
            paired = sessions.session() != null,
            server = sessions.lastServer(),
            recents = recents,
            shellVersion = shellVersion,
            lastError = lastError,
            link = launchLink,
            // Each recent is judged by the engine and shell key of its stored
            // manifest, as openProject judges it.
            projectShellKeys = manifests.mapValues { it.value?.shellKey },
            projectEngineRevs = manifests.mapValues { it.value?.engineRev },
            projectShellKinds = manifests.mapValues { it.value?.shellKind ?: ShellKind.GENERIC },
        )
    }

    private fun pushState() {
        val state = state()
        main.post { channel?.invokeMethod("onState", state) }
    }

    private fun pairWith(host: String, port: Int, code: String): Map<String, Any?> {
        // Off the main thread (pairing blocks on the network): reading or
        // making the install id touches a file.
        val device = DeviceInfo(
            Build.MODEL ?: "Android",
            Build.VERSION.SDK_INT,
            shellVersion,
            installId = installIds.get(),
        )
        // One attempt id for this user (or deep-link) pairing attempt: every
        // retry inside pair() sends it, so a lost answer comes back.
        val attemptId = newAttemptId(SecureRandom())
        // The deep link pairs right after a (re)start: wait for the network
        // first instead of firing into a blocked one.
        awaitNetwork("pairing")
        val outcome = pair(
            host, port, code, device, attemptId,
            gate = gateOrNull(),
            gateTimeoutMs = GATE_MS,
        )
        return when (outcome) {
            is PairOutcome.Paired -> {
                sessions.save(outcome.session)
                lastError = null
                notePaired(true)
                Log.i(TAG, "Paired with ${outcome.session.serverName} at $host:$port")
                main.post {
                    if (resumed) startSession()
                }
                mapOf("ok" to true, "error" to null)
            }
            is PairOutcome.Failed -> {
                Log.i(TAG, "Pairing with $host:$port failed: ${outcome.error}")
                mapOf("ok" to false, "error" to outcome.error)
            }
        }
    }

    private fun openProject(id: String): Any? {
        val manifest = store.manifest(id)
            ?: throw LauncherError("unavailable", "This project is no longer on this phone.")
        // Another engine, or another generic shell (other native plugins):
        // it would not run (ClassNotFoundException). The same judgement as
        // the launcher's badge (launcherStateMap).
        incompatibleProjectMessage(
            manifest.engineRev, manifest.shellKey, shellVersion, manifest.shellKind, manifest.flavor,
        )?.let {
            throw LauncherError("unavailable", it)
        }
        if (!store.kernelFile(id).isFile) {
            throw LauncherError("unavailable", "This project is no longer on this phone.")
        }
        val recent = store.recents().firstOrNull { it.id == id }
        store.touch(id, recent?.name ?: manifest.projectName, recent?.server ?: "")
        store.setCurrent(id)
        restart()
        return null
    }

    private fun disconnect() {
        sessions.clear()
        generation++
        lastError = null
        notePaired(false)
        pushState()
    }

    // -- deep links ----------------------------------------------------------

    /** A `perch://connect` link while the shell runs. */
    fun onNewIntent(intent: Intent) {
        val url = linkOf(intent) ?: return
        when (mode) {
            Mode.Launcher -> channel?.invokeMethod("onLink", mapOf("url" to url))
            else -> {
                // A project runs: show the launcher, which pairs with the link.
                flags.savePendingLink(url)
                flags.requestLauncher()
                restart()
            }
        }
    }

    // -- lifecycle -----------------------------------------------------------

    fun onResume() {
        resumed = true
        if (!usesWifi) return
        val paired = sessions.session() != null
        awake.setPaired(paired)
        if (paired) startSession()
        refreshScreen()
        if (mode is Mode.Wifi) startShake()
    }

    fun onPause() {
        resumed = false
        generation++
        stopShake()
    }

    fun onDestroy() {
        generation++
        main.removeCallbacks(recheckScreen)
        calls.shutdown()
        stopTrackingNetwork()
        detach()
    }

    // The screen stays on only while in contact with perch serve: paired, and
    // a successful exchange within the policy's window.
    private val awake = ScreenAwakePolicy(System::currentTimeMillis)
    private val recheckScreen = Runnable { refreshScreen() }

    /** Sets FLAG_KEEP_SCREEN_ON from [awake], and looks again when it lapses. Main thread. */
    private fun refreshScreen() {
        if (!usesWifi) return
        main.removeCallbacks(recheckScreen)
        val left = awake.awakeForMs()
        if (left != null) {
            activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            main.postDelayed(recheckScreen, left + 1)
        } else {
            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    /** A successful exchange with perch serve (a poll answer, a status, a sync). */
    private fun noteContact() {
        awake.contact()
        main.post { refreshScreen() }
    }

    /** A network error or an unexpected answer: not a contact. */
    private fun noteFailure() {
        awake.failure()
        main.post { refreshScreen() }
    }

    private fun notePaired(paired: Boolean) {
        awake.setPaired(paired)
        main.post { refreshScreen() }
    }

    // -- the session worker --------------------------------------------------

    private fun startSession() {
        refreshScreen()
        val mine = ++generation
        Thread({ runSession(mine) }, "perch-session").apply { isDaemon = true }.start()
    }

    private fun current(gen: Int) = gen == generation && resumed

    private fun runSession(gen: Int) {
        val backoff = Backoff()
        var http: PerchHttp? = null
        // Tried every round until it can be sent (the VM service URI may not
        // be in the log yet), then once more after each network error.
        val announcer = StatusAnnouncer({ currentStatus() }) { postStatus(http!!, it) }
        var awaited = false
        // The rev last taken: one that comes straight back again (a serve that
        // keeps answering with it) is waited for with the normal backoff,
        // never taken in a tight loop.
        var lastTaken: Long? = null
        while (current(gen)) {
            val session = sessions.session() ?: break
            // The first requests after a (re)start, or after a failure, wait
            // for the network instead of firing into a blocked one.
            if (!awaited && !awaitNetwork("talking to ${session.serverName}")) {
                sleep(backoff.nextDelayMs())
                continue
            }
            awaited = true
            val client = PerchHttp(
                session.host, session.port, session.token, CONNECT_MS, POLL_READ_MS,
                identity = { ClientIdentity(shellVersion, activity.packageName) },
            )
            http = client
            try {
                val sent = announcer.announce()
                // While the status is unsent, a short poll, so it is tried
                // again soon.
                val wait = if (sent) null else UNSENT_WAIT_S
                when (val poll = pollSession(client, session.lastRev, POLL_READ_MS, wait)) {
                    is SessionPoll.NoChange -> {
                        noteContact()
                        backoff.reset()
                    }
                    is SessionPoll.Changed -> {
                        noteContact()
                        val rev = poll.manifest.rev
                        if (rev == lastTaken) {
                            Log.w(TAG, "Rev $rev came straight back; waiting before taking it again")
                            sleep(backoff.nextDelayMs())
                        } else {
                            backoff.reset()
                        }
                        if (!current(gen)) break
                        if (take(poll.manifest, client, session)) {
                            lastTaken = rev
                        } else {
                            lastTaken = null
                            sleep(backoff.nextDelayMs())
                        }
                    }
                    is SessionPoll.Unauthorized -> {
                        Log.i(TAG, "perch serve at ${session.host}:${session.port} no longer knows this phone")
                        sessions.clear()
                        lastError = "${session.serverName} no longer knows this phone " +
                            "(perch serve was restarted?). Connect again."
                        notePaired(false)
                        pushState()
                        break
                    }
                    is SessionPoll.Failed -> {
                        Log.w(TAG, poll.message)
                        noteFailure()
                        sleep(backoff.nextDelayMs())
                    }
                }
            } catch (e: IOException) {
                // Not reachable now (a locked phone, another network): just
                // try again later, without telling anyone.
                noteFailure()
                announcer.reset()
                awaited = false
                sleep(backoff.nextDelayMs())
            }
        }
    }

    /** Syncs [manifest] (and restarts into it); false after a failure. */
    /**
     * [takeSession] (shared with the project shell); a refusal or a failed
     * sync is shown in the launcher. False after a failure (back off).
     */
    private fun take(manifest: SessionManifest, http: PerchHttp, session: PairedSession): Boolean {
        Log.i(TAG, "Taking ${manifest.projectName} rev ${manifest.rev}")
        val outcome = takeSession(manifest, shellVersion, sessions, store, http, session.serverName) {
            restart()
        }
        when (outcome.result) {
            TakeResult.RESTARTED -> return true
            TakeResult.DONE -> {
                noteContact()
                outcome.message?.let {
                    Log.w(TAG, "Refused rev ${manifest.rev}: $it")
                    lastError = it
                    pushState()
                }
                return true
            }
            TakeResult.FAILED -> {
                noteFailure()
                Log.w(TAG, "Sync failed: ${outcome.message}")
                lastError = outcome.message
                pushState()
                return false
            }
        }
    }

    /** The status of this process: the launcher, or the running project. */
    /**
     * The status of this process: the Wi-Fi project running (null until its
     * VM service URI is in the log), or the launcher.
     */
    private fun currentStatus(): DeviceStatus? = when (mode) {
        is Mode.Wifi -> {
            val manifest = store.manifest(mode.projectId)
            val uri = vmServiceUris.get()
            if (manifest == null || uri == null) {
                null
            } else {
                DeviceStatus(manifest.projectId, manifest.rev, DeviceState.RUNNING, vmServiceUri = uri)
            }
        }
        else -> DeviceStatus(LAUNCHER_PROJECT, 0, DeviceState.LAUNCHER)
    }

    /** Posts [status]; a network error propagates (the status is sent again). */
    private fun postStatus(http: PerchHttp, status: DeviceStatus) {
        val response = http.postJson("/v1/status", status.toJson().toString())
        if (response.status in 200..299) noteContact() else noteFailure()
    }

    private fun post(http: PerchHttp, status: DeviceStatus) {
        try {
            val response = http.postJson("/v1/status", status.toJson().toString())
            if (response.status in 200..299) noteContact() else noteFailure()
        } catch (e: IOException) {
            // The next status (after a reconnect) will tell.
            noteFailure()
        }
    }

    /** Primes [vmServiceUris] while the "listening on" line is in the log. */
    private fun startReadingVmService() {
        Thread({
            repeat(VM_TRIES) {
                if (vmServiceUris.get() != null) return@Thread
                sleep(VM_RETRY_MS)
            }
            Log.w(TAG, "No VM service URI in this process's log")
        }, "perch-vm-service").apply { isDaemon = true }.start()
    }

    private fun sleep(ms: Long) {
        try {
            Thread.sleep(ms)
        } catch (e: InterruptedException) {
            Thread.currentThread().interrupt()
        }
    }

    // -- the dev menu --------------------------------------------------------

    private fun startShake() {
        val manager = activity.getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
        val sensor = manager.getDefaultSensor(Sensor.TYPE_ACCELEROMETER) ?: return
        val detector = ShakeDetector()
        val listener = object : SensorEventListener {
            override fun onSensorChanged(event: SensorEvent) {
                val v = event.values
                if (detector.onSample(v[0], v[1], v[2], event.timestamp)) showDevMenu()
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

    private fun showDevMenu() {
        if (menuShowing || activity.isFinishing) return
        menuShowing = true
        val session = sessions.session()
        val project = try {
            store.current()?.let { store.manifest(it)?.projectName }
        } catch (e: Exception) {
            null
        }
        val model = DevMenuSheet.Model(
            projectName = project ?: activity.getString(R.string.perch_menu_unknown_project),
            serverName = session?.serverName,
            serverAddress = session?.let { "${it.host}:${it.port}" },
            shellVersion = shellVersion,
        )
        val actions = DevMenuSheet.Actions(
            // The same three actions as before; only the presentation changed.
            restartProject = { restart() },
            backToPerch = {
                store.clearCurrent()
                flags.requestLauncher()
                restart()
            },
            disconnect = {
                sessions.clear()
                store.clearCurrent()
                flags.requestLauncher()
                restart()
            },
        )
        DevMenuSheet(activity, model, actions).show { menuShowing = false }
    }

    // -- restart ---------------------------------------------------------------

    /**
     * A fresh process from the launch intent (the next start resolves the mode).
     *
     * Call it only while the activity is resumed: Android blocks activity
     * starts from the background, so a restart then would just kill the
     * process. Today the network gate guarantees it (the session worker and
     * syncs only run between onResume and onPause; onPause bumps
     * [generation]); keep that true for any new caller.
     */
    private fun restart() {
        Log.i(TAG, "Restarting")
        val intent = activity.packageManager.getLaunchIntentForPackage(activity.packageName)
        if (intent != null) {
            intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
            activity.startActivity(intent)
        }
        Process.killProcess(Process.myPid())
    }

    companion object {
        private const val TAG = "Perch"
        const val CHANNEL = "dev.perch/launcher"

        // The projectId of a launcher status (no project runs).
        private const val LAUNCHER_PROJECT = "launcher"

        private const val CONNECT_MS = 5_000

        // How long a request waits for the network after a (re)start.
        private const val GATE_MS = 15_000L

        // perch serve holds a session poll up to 25 s.
        private const val POLL_READ_MS = 35_000
        private const val VM_TRIES = 60
        private const val VM_RETRY_MS = 500L

        // The poll's hold while the status is still unsent.
        private const val UNSENT_WAIT_S = 2

        /** This process's VM service URI, read from its own log once found. */
        private val vmServiceUris = VmServiceUriCache {
            val process = ProcessBuilder("logcat", "-v", "raw", "-d", "--pid=${Process.myPid()}")
                .redirectErrorStream(true).start()
            val lines = process.inputStream.bufferedReader().readLines()
            process.waitFor()
            lines
        }

        /** The `perch://` link of [intent], if it carries one. */
        fun linkOf(intent: Intent?): String? {
            if (intent?.action != Intent.ACTION_VIEW) return null
            val data = intent.dataString ?: return null
            return if (data.startsWith("perch:")) data else null
        }
    }
}
