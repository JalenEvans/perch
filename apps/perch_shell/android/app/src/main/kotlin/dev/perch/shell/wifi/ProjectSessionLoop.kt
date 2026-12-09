package dev.perch.shell.wifi

import java.io.IOException

/**
 * A project shell's talk with `perch serve` for one stretch in the
 * foreground, without Android: [run] blocks until the app is paused
 * ([isResumed] false), unpaired, or restarting into a new session.
 *
 * - Nothing is sent unless resumed and paired; an answer that arrives after a
 *   pause is not acted on.
 * - First a status: for a Wi-Fi [plan], `running` with the stored project's
 *   id and rev and [vmServiceUri] (none while that is null); otherwise
 *   `launcher` (the app's own build or an adb kernel, waiting for a session).
 *   Sent again after a network error.
 * - Then long polls `since=<lastRev>`. 401/403 clear the pairing and end the
 *   run. A manifest this build cannot run gets an `error` status
 *   ([incompatibleProjectMessage]) and its rev marked: nothing is fetched and
 *   it is not retried. A compatible one is synced ([SyncEngine]) and its rev
 *   marked before [restart]; a failed sync is retried after a backoff.
 * - Failed polls and network errors back off ([Backoff]: 1 s, 2 s, 4 s, ...),
 *   reset by a successful poll.
 * - [awake] follows the pairing and every exchange ([ScreenAwakePolicy.contact]
 *   or [ScreenAwakePolicy.failure]); [onAwakeChanged] runs after each change.
 *
 * Never logs or reports the token.
 */
class ProjectSessionLoop(
    private val sessions: SessionStore,
    private val store: ProjectStore,
    private val plan: BootPlan,
    private val shellVersionName: String,
    private val awake: ScreenAwakePolicy,
    private val isResumed: () -> Boolean,
    private val vmServiceUri: () -> String?,
    private val restart: () -> Unit,
    private val sleep: (Long) -> Unit,
    private val onAwakeChanged: () -> Unit = {},
    /** This app's package, sent with the build on every request ([ClientIdentity]). */
    private val packageName: String? = null,
    /**
     * One line per state change (the app logs it): where it talks to, what
     * each poll and status got, each backoff. Never the token.
     */
    private val log: (String) -> Unit = {},
) {
    /** Runs until paused, unpaired or restarting. */
    fun run() {
        if (!isResumed()) return
        val first = sessions.session()
        if (first == null) {
            log("Not paired: no session to talk to")
            return
        }
        log("Talking to ${first.serverName} at ${first.host}:${first.port} (since rev ${first.lastRev})")
        awake.setPaired(true)
        onAwakeChanged()
        val backoff = Backoff()
        var failures = 0
        // The rev last taken (DONE): one that comes straight back again (a
        // serve that keeps answering with it) is waited for with the normal
        // backoff, never taken in a tight loop.
        var lastDone: Long? = null
        var http: PerchHttp? = null
        var waitingLogged = false
        // Tried every round until it can be sent (the VM service URI may not
        // be in the log yet), then once more after each network error.
        val announcer = StatusAnnouncer({ currentStatus() }) { post(http!!, it) }
        while (true) {
            if (!isResumed()) return
            val session = sessions.session() ?: return
            val client = PerchHttp(
                session.host, session.port, session.token, CONNECT_MS, POLL_READ_MS,
                identity = { ClientIdentity(shellVersionName, packageName) },
            )
            http = client
            try {
                val sent = announcer.announce()
                if (!sent && !waitingLogged) {
                    log("Status not sent yet (no VM service URI in the log yet); short polls")
                    waitingLogged = true
                }
                if (!isResumed()) return
                // While the status is unsent, a short poll, so it is tried
                // again soon.
                val poll = pollSession(
                    client, session.lastRev, POLL_READ_MS, if (sent) null else UNSENT_WAIT_S,
                )
                // A pause while the poll was held: whatever came is not acted on.
                if (!isResumed()) return
                when (poll) {
                    is SessionPoll.NoChange -> {
                        if (failures > 0) log("Reached perch serve again")
                        failures = 0
                        contact()
                        backoff.reset()
                    }
                    is SessionPoll.Changed -> {
                        failures = 0
                        contact()
                        val rev = poll.manifest.rev
                        if (rev == lastDone) {
                            backOff(backoff, "rev $rev came straight back")
                            if (!isResumed()) return
                        } else {
                            backoff.reset()
                        }
                        log("New session: ${poll.manifest.projectName} rev $rev")
                        when (take(poll.manifest, client, session)) {
                            Taken.RESTARTED -> return
                            Taken.DONE -> lastDone = rev
                            Taken.FAILED -> {
                                lastDone = null
                                backOff(backoff, "the sync failed")
                            }
                        }
                    }
                    is SessionPoll.Unauthorized -> {
                        log("perch serve no longer knows this phone (401/403): unpaired; scan its QR code again")
                        sessions.clear()
                        awake.setPaired(false)
                        onAwakeChanged()
                        return
                    }
                    is SessionPoll.Failed -> {
                        failures++
                        failure()
                        backOff(backoff, "poll: ${poll.message}")
                    }
                }
            } catch (e: IOException) {
                // Not reachable now: tell the status again once it is.
                failures++
                failure()
                announcer.reset()
                backOff(
                    backoff,
                    "cannot reach perch serve at ${session.host}:${session.port} " +
                        "(${e.message ?: e.javaClass.simpleName}); if its address changed, " +
                        "scan its QR code again",
                )
            }
        }
    }

    private enum class Taken { RESTARTED, DONE, FAILED }

    /** [takeSession], as the generic shell does it, with this loop's bookkeeping. */
    private fun take(manifest: SessionManifest, http: PerchHttp, session: PairedSession): Taken {
        val outcome = takeSession(
            manifest, shellVersionName, sessions, store, http, session.serverName, restart,
        )
        return when (outcome.result) {
            TakeResult.RESTARTED -> Taken.RESTARTED
            TakeResult.DONE -> {
                if (outcome.message != null) {
                    log("Rev ${manifest.rev} cannot run in this build: ${outcome.message}")
                } else {
                    contact() // already current
                }
                Taken.DONE
            }
            TakeResult.FAILED -> {
                log("Rev ${manifest.rev} not taken (will retry): ${outcome.message}")
                failure()
                Taken.FAILED
            }
        }
    }

    /**
     * The status of this process: the Wi-Fi project running (null until its
     * VM service URI is known), or the launcher.
     */
    private fun currentStatus(): DeviceStatus? {
        val source = plan.source
        if (source !is BootSource.Wifi) return DeviceStatus(LAUNCHER_PROJECT, 0, DeviceState.LAUNCHER)
        val manifest = store.manifest(source.projectId) ?: return null
        val uri = vmServiceUri() ?: return null
        return DeviceStatus(manifest.projectId, manifest.rev, DeviceState.RUNNING, vmServiceUri = uri)
    }

    private fun post(http: PerchHttp, status: DeviceStatus) {
        val response = http.postJson("/v1/status", status.toJson().toString())
        log("Status ${status.state.wire} (rev ${status.rev}): HTTP ${response.status}")
        if (response.status in 200..299) contact() else failure()
    }

    /** Sleeps the next backoff delay, saying why. */
    private fun backOff(backoff: Backoff, why: String) {
        val delay = backoff.nextDelayMs()
        log("Retrying in $delay ms: $why")
        sleep(delay)
    }

    private fun contact() {
        awake.contact()
        onAwakeChanged()
    }

    private fun failure() {
        awake.failure()
        onAwakeChanged()
    }

    private companion object {
        const val LAUNCHER_PROJECT = "launcher"
        const val CONNECT_MS = 5_000

        // perch serve holds a session poll up to 25 s.
        const val POLL_READ_MS = 35_000

        // The poll's hold while the status is still unsent.
        const val UNSENT_WAIT_S = 2
    }
}
