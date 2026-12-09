package dev.perch.shell.wifi

import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.rules.Timeout

/**
 * The project app's talk with `perch serve` (T-4), without Android:
 * `class ProjectSessionLoop(sessions: SessionStore, store: ProjectStore,
 * plan: BootPlan, shellVersionName: String, awake: ScreenAwakePolicy,
 * isResumed: () -> Boolean, vmServiceUri: () -> String?, restart: () -> Unit,
 * sleep: (Long) -> Unit, onAwakeChanged: () -> Unit = {})` with `fun run()`,
 * blocking, for one stretch in the foreground.
 *
 * - it sends nothing unless resumed and paired, and returns as soon as either
 *   stops (an answer that arrives after a pause is not acted on);
 * - first a status: Wi-Fi source: `running` with the stored project's id and
 *   rev and `vmServiceUri()` (no status when that is null); otherwise
 *   `launcher`, project `launcher`, rev 0. Sent again after a network error;
 * - then long polls `since=<lastRev>`;
 * - 401/403 clear the pairing and end the run;
 * - a manifest this build cannot run: an `error` status with
 *   `incompatibleProjectMessage(...)`, the rev marked, nothing fetched, no
 *   restart, no backoff;
 * - a compatible one is synced (`SyncEngine`), its rev marked before
 *   `restart()`, and the run ends; a failed sync is not marked and is retried
 *   after a backoff;
 * - failed polls and network errors back off 1 s, 2 s, 4 s ... (`Backoff`),
 *   reset by a successful poll;
 * - it sets the pairing on `awake`, calls `contact()` for successful exchanges
 *   and `failure()` otherwise, and `onAwakeChanged()` after them.
 */
class ProjectSessionLoopTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @get:Rule
    val timeout: Timeout = Timeout.seconds(20)

    private val shell = "3.50.0-perch-371f77202a73-p49e1d99b"
    private lateinit var root: File
    private lateinit var store: ProjectStore
    private lateinit var sessions: SessionStore
    private val servers = mutableListOf<FakeHttpServer>()
    private val sleeps = mutableListOf<Long>()
    private var restarts = 0
    private var revAtRestart = -1L
    private var time = 1_000_000L
    private val awake = ScreenAwakePolicy({ time })
    private var awakeChanges = 0

    @Volatile private var resumed = true

    @Before
    fun setUp() {
        root = File(tmp.root, "perch")
        store = ProjectStore(root)
        sessions = SessionStore(root)
    }

    @After
    fun tearDown() = servers.forEach { it.close() }

    private fun manifest(
        rev: Long = 1,
        key: String? = "49e1d99b",
        kind: ShellKind = ShellKind.PROJECT,
        engine: String = "371f77202a73",
        kernel: String = "kernel-$rev",
    ) = SessionManifest(
        rev = rev, projectId = "proj1", projectName = "app", engineRev = engine, shellKey = key,
        kernel = FileDigest(sha256Hex(kernel), kernel.length.toLong()), assets = emptyList(),
        shellKind = kind, flavor = "dev",
    )

    private fun noContent() = Reply.Plain(204, contentLength = false)
    private fun ok(m: SessionManifest) = Reply.Plain(200, m.toJson().toString().toByteArray())

    /** [polls] answers each session poll in turn; after the last one, pause. */
    private fun serve(
        vararg polls: Reply,
        files: Map<String, String> = emptyMap(),
        onPoll: (Int) -> Unit = {},
    ): FakeHttpServer {
        var n = 0
        val server = FakeHttpServer { req ->
            when {
                req.path == "/v1/status" -> noContent()
                req.path == "/v1/session" -> {
                    onPoll(n)
                    if (n >= polls.size) {
                        resumed = false
                        noContent()
                    } else {
                        polls[n++]
                    }
                }
                req.path.startsWith("/v1/files/") ->
                    files[req.path.removePrefix("/v1/files/")]?.let { Reply.Plain(200, it.toByteArray()) }
                        ?: Reply.Plain(404, reason = "Not Found")
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }
        servers.add(server)
        sessions.save(PairedSession("127.0.0.1", server.port, "tok", "dev-laptop"))
        return server
    }

    private fun run(
        plan: BootPlan = BootPlan(BootSource.OwnBuild, null, null, null),
        uri: String? = "http://192.168.1.20:40000/abc=/",
    ) = ProjectSessionLoop(
        sessions = sessions,
        store = store,
        plan = plan,
        shellVersionName = shell,
        awake = awake,
        isResumed = { resumed },
        vmServiceUri = { uri },
        restart = {
            restarts++
            revAtRestart = sessions.session()?.lastRev ?: -1L
        },
        sleep = { sleeps.add(it) },
        onAwakeChanged = { awakeChanges++ },
    ).run()

    private fun polls(s: FakeHttpServer) = s.requests.filter { it.path == "/v1/session" }
    private fun statuses(s: FakeHttpServer) =
        s.requests.filter { it.path == "/v1/status" }.map { DeviceStatus.fromJson(it.bodyText) }

    // A perch serve that was restarted: its revisions start at 1 again, below
    // the rev this phone saw before (5). It answers like the real one: a poll
    // whose `since` is not the current rev gets the session at once.
    private fun restartedServe(currentRev: Int, m: SessionManifest, pausesAfterPolls: Int): FakeHttpServer {
        var polls = 0
        val server = FakeHttpServer { req ->
            when {
                req.path == "/v1/status" -> noContent()
                req.path == "/v1/session" -> {
                    val since = req.query.removePrefix("since=").substringBefore('&').toInt()
                    if (++polls >= pausesAfterPolls) resumed = false
                    if (since != currentRev) ok(m) else noContent()
                }
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }
        servers.add(server)
        sessions.save(PairedSession("127.0.0.1", server.port, "tok", "dev-laptop", lastRev = 5))
        return server
    }

    @Test
    fun aRestartedServeIsTakenOnceAndNotSpunOn() {
        val s = restartedServe(1, manifest(1, key = "deadbeef"), pausesAfterPolls = 3)
        run()
        assertEquals(listOf("since=5", "since=1", "since=1"), polls(s).map { it.query })
        assertEquals(1, statuses(s).count { it.state == DeviceState.ERROR })
        assertEquals(1, sessions.session()!!.lastRev)
        assertTrue(sleeps.isEmpty())
        assertEquals(0, restarts)
    }

    @Test
    fun aRestartedServeWithACompatibleSessionRestartsOnce() {
        val m = manifest(1)
        val s = restartedServe(1, m, pausesAfterPolls = 5)
        run(plan = BootPlan(BootSource.OwnBuild, null, null, null))
        // The kernel is not on this fake server: the sync fails and is retried
        // after a backoff, not in a tight loop.
        assertTrue(polls(s).size <= 5)
        assertEquals(polls(s).size - 1, sleeps.size)
    }

    // The safeguard behind it: whatever makes the same rev come straight back
    // (here the stored rev is put back to 5 right after each take, as if
    // recording it had been lost: `log` runs after the take), it is never taken
    // twice without a growing wait that nothing resets.
    @Test
    fun aRevThatComesStraightBackIsWaitedForWithAGrowingBackoff() {
        var polls = 0
        val m = manifest(1, key = "deadbeef")
        val server = FakeHttpServer { req ->
            when {
                req.path == "/v1/status" -> noContent()
                req.path == "/v1/session" -> {
                    if (++polls >= 6) resumed = false
                    ok(m)
                }
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }
        servers.add(server)
        sessions.save(PairedSession("127.0.0.1", server.port, "tok", "dev-laptop", lastRev = 5))
        ProjectSessionLoop(
            sessions = sessions, store = store, plan = BootPlan(BootSource.OwnBuild, null, null, null),
            shellVersionName = shell, awake = awake, isResumed = { resumed }, vmServiceUri = { null },
            restart = {}, sleep = { sleeps.add(it) },
            log = { if (it.contains("cannot run in this build")) sessions.recordRev(5) },
        ).run()
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 8_000L), sleeps)
        // One report per take, and a wait before every take but the first.
        val reports = server.requests.filter { it.path == "/v1/status" }
            .count { DeviceStatus.fromJson(it.bodyText).state == DeviceState.ERROR }
        assertEquals(sleeps.size + 1, reports)
    }

    // A restarted perch serve: its revisions are epoch milliseconds, far above
    // the 1 this phone kept from the run before. It answers like the real one:
    // the session at once while `since` is not its rev, else a pause.
    @Test
    fun aPhoneAtRev1TakesARestartedServesFirstSessionAtOnce() {
        val big = 1_796_722_200_000L
        val m = manifest(rev = big)
        var polls = 0
        val server = FakeHttpServer { req ->
            when {
                req.path == "/v1/status" -> noContent()
                req.path == "/v1/session" -> {
                    val since = req.query.removePrefix("since=").substringBefore('&').toLong()
                    if (++polls >= 3) resumed = false
                    if (since != big) ok(m) else noContent()
                }
                req.path.startsWith("/v1/files/") ->
                    if (req.path.endsWith(m.kernel.sha256)) Reply.Plain(200, "kernel-$big".toByteArray())
                    else Reply.Plain(404, reason = "Not Found")
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }
        servers.add(server)
        sessions.save(PairedSession("127.0.0.1", server.port, "tok", "dev-laptop", lastRev = 1))
        run()
        assertEquals(listOf("since=1"), polls(server).map { it.query }.take(1))
        assertEquals(1, restarts)
        assertEquals(big, revAtRestart)
        assertEquals(big, sessions.session()!!.lastRev)
        assertEquals("proj1", store.current())
        assertTrue(sleeps.isEmpty())
    }

    @Test
    fun aRefusedBigRevIsRecordedAndNotSpunOn() {
        val big = 1_796_722_200_000L
        val m = manifest(rev = big, key = "deadbeef")
        var polls = 0
        val server = FakeHttpServer { req ->
            when {
                req.path == "/v1/status" -> noContent()
                req.path == "/v1/session" -> {
                    val since = req.query.removePrefix("since=").substringBefore('&').toLong()
                    if (++polls >= 3) resumed = false
                    if (since != big) ok(m) else noContent()
                }
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }
        servers.add(server)
        sessions.save(PairedSession("127.0.0.1", server.port, "tok", "dev-laptop", lastRev = 1))
        run()
        assertEquals(listOf("since=1", "since=$big", "since=$big"), polls(server).map { it.query })
        assertEquals(big, sessions.session()!!.lastRev)
        assertEquals(1, statuses(server).count { it.state == DeviceState.ERROR })
        assertTrue(sleeps.isEmpty())
    }

    @Test
    fun nothingIsSentWhilePausedOrUnpaired() {
        val s = serve()
        resumed = false
        run()
        assertTrue(s.requests.isEmpty())
        resumed = true
        sessions.clear()
        run()
        assertTrue(s.requests.isEmpty())
    }

    @Test
    fun theOwnBuildReportsTheLauncherThenPolls() {
        val s = serve(noContent())
        run()
        assertEquals("/v1/status", s.requests.first().path)
        val status = statuses(s).single()
        assertEquals(DeviceState.LAUNCHER, status.state)
        assertEquals("launcher", status.projectId)
        assertEquals(0, status.rev)
        assertEquals("since=0", polls(s).first().query)
        assertEquals(2, polls(s).size)
    }

    private fun wifiPlan(): BootPlan {
        val m = manifest(rev = 5)
        val dir = File(root, "projects/proj1").also { it.mkdirs() }
        File(dir, "kernel_blob.bin").writeText("kernel-5")
        File(dir, "manifest.json").writeText(m.toJson().toString())
        return BootPlan(BootSource.Wifi("proj1"), File(dir, "kernel_blob.bin"), null, "x")
    }

    @Test
    fun theWifiSourceReportsRunningWithItsVmService() {
        val plan = wifiPlan()
        val s = serve()
        run(plan)
        val status = statuses(s).single()
        assertEquals(DeviceState.RUNNING, status.state)
        assertEquals("proj1", status.projectId)
        assertEquals(5, status.rev)
        assertEquals("http://192.168.1.20:40000/abc=/", status.vmServiceUri)
    }

    @Test
    fun noVmServiceMeansNoRunningStatusButStillPolling() {
        val plan = wifiPlan()
        val s = serve()
        run(plan, uri = null)
        assertTrue(statuses(s).isEmpty())
        assertEquals(1, polls(s).size)
    }

    private fun loopWith(plan: BootPlan, uri: () -> String?, packageName: String? = null) =
        ProjectSessionLoop(
            sessions = sessions, store = store, plan = plan, shellVersionName = shell, awake = awake,
            isResumed = { resumed }, vmServiceUri = uri, restart = {}, sleep = { sleeps.add(it) },
            packageName = packageName,
        ).run()

    @Test
    fun aMissingVmServiceIsTriedAgainEachRoundAndSentOnce() {
        val plan = wifiPlan()
        val s = serve(noContent(), noContent(), noContent())
        var asked = 0
        loopWith(plan, { if (++asked < 3) null else "http://10.0.0.2:1/x=/" })
        assertEquals(1, statuses(s).size)
        assertEquals("http://10.0.0.2:1/x=/", statuses(s).single().vmServiceUri)
        assertEquals(4, polls(s).size)
        assertEquals("no more asking once sent", 3, asked)
    }

    @Test
    fun whileTheStatusIsUnsentThePollsWaitOnlyTwoSeconds() {
        val plan = wifiPlan()
        val s = serve(noContent(), noContent(), noContent())
        var asked = 0
        loopWith(plan, { if (++asked < 3) null else "http://10.0.0.2:1/x=/" })
        assertEquals(
            listOf("since=0&wait=2", "since=0&wait=2", "since=0", "since=0"),
            polls(s).map { it.query },
        )
    }

    @Test
    fun aStatusSentAtOnceNeverShortensThePoll() {
        val s = serve(noContent())
        run()
        assertTrue(polls(s).none { it.query.contains("wait") })
    }

    @Test
    fun theCachedUriIsInEveryLaterStatus() {
        val plan = wifiPlan()
        val s = serve(Reply.Reset, noContent())
        var log = listOf("The Dart VM service is listening on http://10.0.0.2:1/x=/")
        val cache = VmServiceUriCache { log.also { log = emptyList() } }
        loopWith(plan, cache::get)
        // A second stretch in the foreground, the log long rotated.
        resumed = true
        val again = serve()
        loopWith(plan, cache::get)
        val all = statuses(s) + statuses(again)
        assertEquals(3, all.size)
        assertTrue(all.all { it.vmServiceUri == "http://10.0.0.2:1/x=/" })
    }

    @Test
    fun everyRequestSaysWhichBuildAndAppThisIs() {
        val m = manifest(rev = 2)
        val s = serve(ok(m), files = mapOf(m.kernel.sha256 to "kernel-2"))
        loopWith(BootPlan(BootSource.OwnBuild, null, null, null), { null }, "com.example.app")
        assertTrue(s.requests.any { it.path.startsWith("/v1/files/") })
        for (request in s.requests) {
            assertEquals(request.path, shell, request.header("x-perch-shell"))
            assertEquals(request.path, "com.example.app", request.header("x-perch-app"))
        }
    }

    @Test
    fun anUnauthorizedAnswerUnpairs() {
        for (code in listOf(401, 403)) {
            resumed = true
            val s = serve(Reply.Plain(code, reason = "No"))
            run()
            assertNull("$code", sessions.session())
            assertFalse(awake.isAwake())
            assertEquals(1, polls(s).size)
        }
    }

    @Test
    fun aManifestThisBuildCannotRunIsReportedMarkedAndNotRetried() {
        val bad = listOf(
            manifest(rev = 1, key = "deadbeef"),
            manifest(rev = 2, kind = ShellKind.GENERIC),
            manifest(rev = 3, engine = "aaaaaaaaaaaa"),
        )
        val s = serve(*bad.map { ok(it) }.toTypedArray())
        run()
        val errors = statuses(s).filter { it.state == DeviceState.ERROR }
        assertEquals(listOf(1L, 2L, 3L), errors.map { it.rev })
        for ((m, status) in bad.zip(errors)) {
            assertEquals(
                incompatibleProjectMessage(m.engineRev, m.shellKey, shell, m.shellKind, m.flavor),
                status.message,
            )
        }
        assertEquals(listOf("since=0", "since=1", "since=2", "since=3"), polls(s).map { it.query })
        assertTrue(s.requests.none { it.path.startsWith("/v1/files/") })
        assertEquals(0, restarts)
        assertTrue(sleeps.isEmpty())
    }

    @Test
    fun aCompatibleManifestIsSyncedMarkedAndRestartedInto() {
        val m = manifest(rev = 2)
        val s = serve(ok(m), files = mapOf(m.kernel.sha256 to "kernel-2"))
        run()
        assertEquals(1, restarts)
        assertEquals(2, revAtRestart)
        assertEquals("proj1", store.current())
        assertEquals(1, polls(s).size)
    }

    @Test
    fun aFailedSyncIsRetriedAfterABackoff() {
        val m = manifest(rev = 2)
        val s = serve(ok(m), ok(m))
        run()
        assertEquals(listOf("since=0", "since=0", "since=0"), polls(s).map { it.query })
        assertEquals(0, restarts)
        assertEquals(0, sessions.session()!!.lastRev)
        assertEquals(2, sleeps.size)
    }

    @Test
    fun anAnswerArrivingAfterAPauseIsNotActedOn() {
        val m = manifest(rev = 2)
        val s = serve(ok(m), onPoll = { resumed = false })
        run()
        assertEquals(0, restarts)
        assertEquals(0, sessions.session()!!.lastRev)
        assertTrue(s.requests.none { it.path.startsWith("/v1/files/") })
    }

    @Test
    fun badAnswersBackOffAndASuccessResetsIt() {
        val bad = Reply.Plain(500, reason = "Boom")
        serve(bad, bad, bad, noContent(), bad)
        run()
        assertEquals(listOf(1_000L, 2_000L, 4_000L, 1_000L), sleeps)
    }

    @Test
    fun aNetworkErrorBacksOffAndReportsTheStatusAgain() {
        val s = serve(Reply.Reset, Reply.Reset, noContent())
        run()
        assertEquals(listOf(1_000L, 2_000L), sleeps)
        assertEquals(3, statuses(s).size)
    }

    @Test
    fun contactKeepsTheScreenAwake() {
        serve(noContent(), noContent(), onPoll = { time += 100_000 })
        run()
        assertTrue(awake.isAwake())
        assertTrue(awakeChanges > 0)
    }

    @Test
    fun failuresLetTheScreenSleep() {
        val bad = Reply.Plain(500, reason = "Boom")
        var left = 2
        serve(bad, bad, onPoll = { if (left-- > 0) time += 100_000 })
        // The pausing last answer comes 200 s after the last contact.
        var awakeAtLastBackoff = true
        ProjectSessionLoop(
            sessions, store, BootPlan(BootSource.OwnBuild, null, null, null), shell, awake,
            isResumed = { resumed }, vmServiceUri = { null }, restart = {},
            sleep = { awakeAtLastBackoff = awake.isAwake() },
        ).run()
        assertFalse(awakeAtLastBackoff)
    }
}
