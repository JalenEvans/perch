package dev.perch.shell.wifi

import java.io.File
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder
import org.junit.rules.Timeout

/**
 * What a shell does with a session `perch serve` published (A7). Both the
 * generic shell (`WifiController`) and the project shell
 * (`ProjectSessionLoop`) use it, so a refused session is treated alike:
 *
 * - `enum class TakeResult { RESTARTED, DONE, FAILED }` and `data class
 *   TakeOutcome(val result: TakeResult, val message: String?)`;
 * - `fun takeSession(manifest: SessionManifest, shellVersionName: String,
 *   sessions: SessionStore, store: ProjectStore, http: PerchHttp, serverName:
 *   String, restart: () -> Unit): TakeOutcome`:
 *   - a session this build cannot run (`incompatibleProjectMessage`: engine,
 *     key, kind, unknown key): ONE `error` status with that message, the rev
 *     marked so the poll no longer sees it, nothing fetched, no restart:
 *     DONE with the message (for the user to see);
 *   - a compatible one is synced with `SyncEngine`; its rev is marked BEFORE
 *     `restart()`: RESTARTED; synced without a restart (already current):
 *     marked, DONE, no message;
 *   - a failed sync is FAILED with its message, the rev NOT marked (the caller
 *     backs off and tries again);
 *   - the refusal's error status is delivered BEFORE the rev is marked: a post
 *     that fails (an `IOException`, or an answer that is not 2xx) leaves the rev
 *     unmarked, and the outcome is FAILED carrying the refusal's message, so the
 *     next poll offers the same session again and the report is retried.
 */
class TakeSessionTest {
    @get:Rule
    val tmp = TemporaryFolder()

    @get:Rule
    val timeout: Timeout = Timeout.seconds(20)

    private val generic = "3.50.0-perch-371f77202a73-t49e1d99b"
    private val project = "3.50.0-perch-371f77202a73-p49e1d99b"
    private lateinit var store: ProjectStore
    private lateinit var sessions: SessionStore
    private val servers = mutableListOf<FakeHttpServer>()
    private var restarts = 0
    private var revAtRestart = -1L

    @Before
    fun setUp() {
        val root = File(tmp.root, "perch")
        store = ProjectStore(root)
        sessions = SessionStore(root)
    }

    @After
    fun tearDown() = servers.forEach { it.close() }

    private fun manifest(
        rev: Long,
        key: String? = "49e1d99b",
        kind: ShellKind = ShellKind.GENERIC,
        engine: String = "371f77202a73",
    ): SessionManifest {
        val kernel = "kernel-$rev"
        return SessionManifest(
            rev = rev, projectId = "proj1", projectName = "app", engineRev = engine, shellKey = key,
            kernel = FileDigest(sha256Hex(kernel), kernel.length.toLong()), assets = emptyList(),
            shellKind = kind,
        )
    }

    private lateinit var server: FakeHttpServer
    private lateinit var http: PerchHttp

    /** What `POST /v1/status` answers, and the rev marked when it arrived. */
    private var statusReply: () -> Reply = { Reply.Plain(204, contentLength = false) }
    private val revAtPost = mutableListOf<Long>()

    private fun serve(vararg manifests: SessionManifest) {
        val files = manifests.associate { it.kernel.sha256 to "kernel-${it.rev}" }
        server = FakeHttpServer { req ->
            when {
                req.path == "/v1/status" -> {
                    revAtPost.add(sessions.session()?.lastRev ?: -1)
                    statusReply()
                }
                req.path.startsWith("/v1/files/") ->
                    files[req.path.removePrefix("/v1/files/")]?.let { Reply.Plain(200, it.toByteArray()) }
                        ?: Reply.Plain(404, reason = "Not Found")
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }.also { servers.add(it) }
        http = PerchHttp("127.0.0.1", server.port, "tok", 2_000, 5_000)
        sessions.save(PairedSession("127.0.0.1", server.port, "tok", "dev-laptop"))
    }

    private fun take(m: SessionManifest, shell: String = generic) =
        takeSession(m, shell, sessions, store, http, "dev-laptop") {
            restarts++
            revAtRestart = sessions.session()?.lastRev ?: -1L
        }

    private fun statuses() =
        server.requests.filter { it.path == "/v1/status" }.map { DeviceStatus.fromJson(it.bodyText) }

    private fun fetches() = server.requests.count { it.path.startsWith("/v1/files/") }

    private fun assertRefused(m: SessionManifest, shell: String, kind: ShellKind = m.shellKind) {
        val outcome = take(m, shell)
        val why = incompatibleProjectMessage(m.engineRev, m.shellKey, shell, kind, m.flavor)
        assertNotNull(why)
        assertEquals(TakeOutcome(TakeResult.DONE, why), outcome)
        val errors = statuses()
        assertEquals(1, errors.size)
        assertEquals(DeviceState.ERROR, errors.single().state)
        assertEquals(m.rev, errors.single().rev)
        assertEquals(why, errors.single().message)
        assertEquals(m.rev, sessions.session()!!.lastRev)
        assertEquals(0, fetches())
        assertEquals(0, restarts)
        assertNull(store.current())
    }

    @Test
    fun aRefusedKeyIsReportedOnceAndMarked() {
        val m = manifest(2, key = "deadbeef")
        serve(m)
        assertRefused(m, generic)
    }

    @Test
    fun aProjectSessionIsRefusedByTheGenericShell() {
        val m = manifest(2, kind = ShellKind.PROJECT)
        serve(m)
        assertRefused(m, generic)
        assertTrue(statuses().single().message!!.contains("perch setup --shell project"))
    }

    @Test
    fun aGenericSessionIsRefusedByAProjectShell() {
        val m = manifest(2)
        serve(m)
        assertRefused(m, project)
    }

    @Test
    fun anotherEngineAndAnUnknownKeyAreRefusedToo() {
        val engine = manifest(2, engine = "aaaaaaaaaaaa")
        serve(engine)
        assertRefused(engine, generic)
    }

    @Test
    fun anUnknownKeyIsRefused() {
        val m = manifest(2, key = null)
        serve(m)
        assertRefused(m, generic)
    }

    @Test
    fun theReportIsDeliveredBeforeTheRevIsMarked() {
        val m = manifest(2, key = "deadbeef")
        serve(m)
        take(m)
        assertEquals(listOf(0L), revAtPost)
        assertEquals(2, sessions.session()!!.lastRev)
    }

    @Test
    fun aReportThatCannotBeDeliveredLeavesTheRevForTheNextPoll() {
        val m = manifest(2, key = "deadbeef")
        serve(m)
        val why = incompatibleProjectMessage(m.engineRev, m.shellKey, generic, m.shellKind, m.flavor)
        statusReply = { Reply.Reset }
        val first = take(m)
        assertEquals(TakeOutcome(TakeResult.FAILED, why), first)
        assertEquals(0, sessions.session()!!.lastRev)
        assertEquals(0, fetches())
        assertEquals(0, restarts)
        // The next poll offers it again; this time the post goes through.
        statusReply = { Reply.Plain(204, contentLength = false) }
        assertEquals(TakeOutcome(TakeResult.DONE, why), take(m))
        assertEquals(2, sessions.session()!!.lastRev)
        assertEquals(2, revAtPost.size)
        assertEquals(listOf(0L, 0L), revAtPost)
    }

    @Test
    fun anAnswerThatIsNotSuccessIsNotDeliveredEither() {
        for (status in listOf(401, 403, 500)) {
            val m = manifest(2, key = "deadbeef")
            serve(m)
            statusReply = { Reply.Plain(status, reason = "No") }
            val outcome = take(m)
            assertEquals("$status", TakeResult.FAILED, outcome.result)
            assertEquals("$status", 0, sessions.session()!!.lastRev)
        }
    }

    // After a perch serve restart its revisions start again at 1, below the
    // rev this phone last saw: what is taken is recorded EXACTLY, with the real
    // SessionStore, or the next poll (since != rev) answers at once for ever.
    private fun seeded(rev: Long) = sessions.save(sessions.session()!!.copy(lastRev = rev))

    @Test
    fun aRefusedRevisionBelowTheLastSeenIsRecorded() {
        val m = manifest(1, key = "deadbeef")
        serve(m)
        seeded(5)
        val outcome = take(m)
        assertEquals(TakeResult.DONE, outcome.result)
        assertEquals(1, sessions.session()!!.lastRev)
        assertEquals("the report went out first", listOf(5L), revAtPost)
    }

    @Test
    fun aSyncedRevisionBelowTheLastSeenIsRecordedBeforeTheRestart() {
        val m = manifest(1)
        serve(m)
        seeded(5)
        assertEquals(TakeResult.RESTARTED, take(m).result)
        assertEquals(1, revAtRestart)
        assertEquals(1, sessions.session()!!.lastRev)
    }

    @Test
    fun aRevisionAlreadyCurrentBelowTheLastSeenIsRecorded() {
        val m = manifest(1)
        serve(m)
        take(m)
        seeded(5)
        restarts = 0
        assertEquals(TakeOutcome(TakeResult.DONE, null), take(m))
        assertEquals(0, restarts)
        assertEquals(1, sessions.session()!!.lastRev)
    }

    @Test
    fun aLaterCompatibleRevisionSyncsNormally() {
        val refused = manifest(2, key = "deadbeef")
        val good = manifest(3)
        serve(refused, good)
        assertRefused(refused, generic)
        val outcome = take(good)
        assertEquals(TakeOutcome(TakeResult.RESTARTED, null), outcome)
        assertEquals(1, restarts)
        assertEquals(3, revAtRestart)
        assertEquals("proj1", store.current())
        assertEquals(1, statuses().count { it.state == DeviceState.ERROR })
    }

    @Test
    fun aCompatibleSessionRestartsWithItsRevMarkedFirst() {
        val m = manifest(2)
        serve(m)
        assertEquals(TakeResult.RESTARTED, take(m).result)
        assertEquals(2, revAtRestart)
    }

    @Test
    fun aSessionAlreadyCurrentIsMarkedWithoutARestart() {
        val m = manifest(2)
        serve(m)
        take(m)
        sessions.save(sessions.session()!!.copy(lastRev = 0))
        restarts = 0
        assertEquals(TakeOutcome(TakeResult.DONE, null), take(m))
        assertEquals(0, restarts)
        assertEquals(2, sessions.session()!!.lastRev)
    }

    @Test
    fun aFailedSyncIsRetriedNotMarked() {
        val m = manifest(2)
        serve() // the server has no file
        val outcome = take(m)
        assertEquals(TakeResult.FAILED, outcome.result)
        assertFalse(outcome.message.isNullOrBlank())
        assertEquals(0, sessions.session()!!.lastRev)
        assertEquals(0, restarts)
        assertEquals(DeviceState.ERROR, statuses().last().state)
    }
}
