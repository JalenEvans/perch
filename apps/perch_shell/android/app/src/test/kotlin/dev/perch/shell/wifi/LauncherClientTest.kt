package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import java.net.SocketTimeoutException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The launcher's conversations with `perch serve` (`wifi/LauncherClient.kt`),
 * as top-level functions over [PerchHttp]; blocking.
 *
 * - `pair(host, port, code, device, connectTimeoutMs = 5000, readTimeoutMs =
 *   10000): PairOutcome` is `POST /v1/pair` with a `PairRequest` (the code
 *   normalized; no `Authorization`). `PairOutcome.Paired(session:
 *   PairedSession)` (lastRev 0) on 200; `PairOutcome.Failed(error)` with
 *   `wrong_code` for 403 (and for a code that is not even a code: nothing is
 *   sent), `expired` for 410, `locked` for 429, `unreachable` for any
 *   `IOException` (refused, reset, no answer in time), the server's `message`
 *   (else `error`) for another status, or a text with the HTTP status when the
 *   body says nothing, `...not understood...` for a 200 that is no valid
 *   `PairResponse`. A failure never contains the code's token.
 * - `pollSession(http, since, readTimeoutMs): SessionPoll` is one `GET
 *   /v1/session?since=<since>`: `NoChange` for 204 (and for a 200 whose
 *   revision is `since`), `Changed(manifest)` for a newer session,
 *   `Unauthorized` for 401/403, `Failed(message)` for another status or an
 *   invalid body; an `IOException` (also a timeout) propagates.
 * - `Backoff(initialMs = 1000, maxMs = 15000)`: `nextDelayMs()` gives
 *   initial, then doubles up to the cap and stays there; `reset()` starts over.
 * - `launcherStateMap(paired, server, recents, shellVersion, lastError, link)`
 *   is the map of the channel contract in apps/perch_shell/test/support/
 *   fake_host.dart (standard-codec types only), with `engineRev` read from the
 *   shell version name (`""` when it has none).
 */
class LauncherClientTest {
    private val servers = mutableListOf<FakeHttpServer>()
    private val device = DeviceInfo("SM-S936U", 36, "3.50.0-perch-371f77202a73-t65d7b7ea")

    @After
    fun tearDown() {
        servers.forEach { it.close() }
    }

    private fun server(handler: (FakeRequest) -> Reply): FakeHttpServer =
        FakeHttpServer(handler).also { servers.add(it) }

    private fun json(status: Int, text: String, reason: String = "OK") =
        Reply.Plain(status, text.toByteArray(), mapOf("Content-Type" to "application/json"), reason = reason)

    private fun doPair(s: FakeHttpServer, code: String = "k7m-q3x", readTimeoutMs: Int = 5_000) =
        pair("127.0.0.1", s.port, code, device, connectTimeoutMs = 2_000, readTimeoutMs = readTimeoutMs)

    // -- pair --------------------------------------------------------------

    @Test
    fun pairPostsAPairRequest() {
        val s = server { json(200, PairResponse("t", "dev-laptop").toJson().toString()) }
        doPair(s)
        val sent = s.requests.single()
        assertEquals("POST", sent.method)
        assertEquals("/v1/pair", sent.path)
        assertEquals("application/json", sent.header("content-type")?.substringBefore(';')?.trim())
        assertNull(sent.header("authorization"))
        assertEquals(PairRequest("K7MQ3X", device), PairRequest.fromJson(sent.bodyText))
    }

    @Test
    fun pairedGivesTheSession() {
        val s = server {
            json(200, PairResponse("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", "dev-laptop").toJson().toString())
        }
        val outcome = doPair(s)
        assertEquals(
            PairOutcome.Paired(
                PairedSession("127.0.0.1", s.port, "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", "dev-laptop"),
            ),
            outcome,
        )
        assertEquals(0, (outcome as PairOutcome.Paired).session.lastRev)
    }

    @Test
    fun aChunkedAnswerIsFine() {
        val body = PairResponse("t0k", "n").toJson().toString().toByteArray()
        val s = server { Reply.Chunked(200, listOf(body.copyOfRange(0, 10), body.copyOfRange(10, body.size))) }
        assertTrue(doPair(s) is PairOutcome.Paired)
    }

    @Test
    fun statusesBecomeErrors() {
        for ((status, error) in listOf(403 to "wrong_code", 410 to "expired", 429 to "locked")) {
            val s = server { json(status, """{"error":"$error"}""", reason = "x") }
            assertEquals("status $status", PairOutcome.Failed(error), doPair(s))
        }
    }

    @Test
    fun anotherStatusShowsTheServersMessage() {
        val s = server { json(400, """{"error":"bad_request","message":"protocolVersion is 2"}""") }
        assertEquals(PairOutcome.Failed("protocolVersion is 2"), doPair(s))
    }

    @Test
    fun withoutAMessageTheErrorCodeIsShown() {
        val s = server { json(500, """{"error":"internal"}""") }
        assertEquals(PairOutcome.Failed("internal"), doPair(s))
    }

    @Test
    fun withoutAnyBodyTheStatusIsNamed() {
        for (body in listOf("", "not json", "[]")) {
            val s = server { Reply.Plain(503, body.toByteArray(), reason = "Service Unavailable") }
            val outcome = doPair(s) as PairOutcome.Failed
            assertTrue("body \"$body\": ${outcome.error}", outcome.error.contains("503"))
        }
    }

    @Test
    fun aBadAnswerToTheRequestIsNotUnderstood() {
        for (text in listOf("{}", "nope", """{"protocolVersion":1}""", """{"protocolVersion":2,"token":"t","serverName":"n"}""")) {
            val s = server { json(200, text) }
            val outcome = doPair(s) as PairOutcome.Failed
            assertTrue("answer $text: ${outcome.error}", outcome.error.contains("not understood"))
        }
    }

    @Test
    fun noServerIsUnreachable() {
        val outcome = pair("127.0.0.1", closedPort(), "K7MQ3X", device, connectTimeoutMs = 1_000, readTimeoutMs = 1_000)
        assertEquals(PairOutcome.Failed("unreachable"), outcome)
    }

    @Test
    fun aResetIsUnreachable() {
        val s = server { Reply.Reset }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s))
    }

    @Test
    fun noAnswerInTimeIsUnreachable() {
        val s = server { Reply.Hang }
        val started = System.nanoTime()
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s, readTimeoutMs = 400))
        assertTrue((System.nanoTime() - started) / 1_000_000 < 5_000)
    }

    @Test
    fun aTruncatedAnswerIsUnreachable() {
        val s = server { Reply.Truncated(100, "short".toByteArray()) }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s))
    }

    @Test
    fun aCodeThatIsNotACodeSendsNothing() {
        val s = server { json(200, "{}") }
        for (code in listOf("", "abc", "K7MQ30", "K7MQ3XA", "not a code")) {
            assertEquals(code, PairOutcome.Failed("wrong_code"), doPair(s, code = code))
        }
        assertEquals(0, s.requests.size)
    }

    @Test
    fun theCodeMayBeShownOrTyped() {
        for (code in listOf("K7MQ3X", "k7mq3x", "K7M-Q3X", " k7m q3x ")) {
            val s = server { json(200, PairResponse("t", "n").toJson().toString()) }
            doPair(s, code = code)
            assertEquals(code, "K7MQ3X", PairRequest.fromJson(s.requests.single().bodyText).code)
        }
    }

    @Test
    fun aFailureNeverCarriesTheTokenOfTheAnswer() {
        val s = server { json(500, """{"error":"x","message":"oops","token":"tok-secret-7f3a"}""") }
        val outcome = doPair(s) as PairOutcome.Failed
        assertFalse(outcome.error.contains("tok-secret-7f3a"))
    }

    // -- pollSession -------------------------------------------------------

    private fun manifest(rev: Int) = SessionManifest(
        rev = rev, projectId = "proj1", projectName = "hello_app", engineRev = "371f77202a73",
        kernel = FileDigest(sha256Hex("k"), 1), assets = listOf(AssetEntry("a.txt", sha256Hex("a"), 1)),
    )

    private fun http(s: FakeHttpServer, token: String? = "tok-secret-7f3a") =
        PerchHttp("127.0.0.1", s.port, token, connectTimeoutMs = 2_000, readTimeoutMs = 5_000)

    @Test
    fun theLongPollAsksSinceWithTheToken() {
        val s = server { Reply.Plain(204, contentLength = false) }
        pollSession(http(s), since = 3, readTimeoutMs = 2_000)
        val sent = s.requests.single()
        assertEquals("GET", sent.method)
        assertEquals("/v1/session?since=3", sent.target)
        assertEquals("Bearer tok-secret-7f3a", sent.header("authorization"))
    }

    @Test
    fun noContentIsNoChange() {
        val s = server { Reply.Plain(204, contentLength = false, reason = "No Content") }
        assertEquals(SessionPoll.NoChange, pollSession(http(s), 1, 2_000))
    }

    @Test
    fun aNewerSessionIsChanged() {
        val s = server { json(200, manifest(4).toJson().toString()) }
        assertEquals(SessionPoll.Changed(manifest(4)), pollSession(http(s), 3, 2_000))
    }

    @Test
    fun aSessionNewerByTheServerRestartingIsChangedToo() {
        // The server restarted and counts from 1 again: not the same rev.
        val s = server { json(200, manifest(1).toJson().toString()) }
        assertEquals(SessionPoll.Changed(manifest(1)), pollSession(http(s), 7, 2_000))
    }

    @Test
    fun theSameRevisionIsNoChange() {
        val s = server { json(200, manifest(3).toJson().toString()) }
        assertEquals(SessionPoll.NoChange, pollSession(http(s), 3, 2_000))
    }

    @Test
    fun aChunkedManifestIsRead() {
        val body = manifest(2).toJson().toString().toByteArray()
        val s = server { Reply.Chunked(200, body.toList().chunked(40).map { it.toByteArray() }) }
        assertEquals(SessionPoll.Changed(manifest(2)), pollSession(http(s), 0, 2_000))
    }

    @Test
    fun unauthorizedAndForbiddenMeanPairAgain() {
        for (status in listOf(401, 403)) {
            val s = server { json(status, """{"error":"x"}""") }
            assertEquals("status $status", SessionPoll.Unauthorized, pollSession(http(s), 0, 2_000))
        }
    }

    @Test
    fun otherStatusesFail() {
        for (status in listOf(400, 404, 500, 503)) {
            val s = server { json(status, "{}") }
            val poll = pollSession(http(s), 0, 2_000)
            assertTrue("status $status: $poll", poll is SessionPoll.Failed)
            assertTrue((poll as SessionPoll.Failed).message.contains("$status"))
        }
    }

    @Test
    fun anInvalidManifestFails() {
        for (text in listOf("{}", "nope", """{"protocolVersion":9}""", "[]")) {
            val s = server { json(200, text) }
            assertTrue("body $text", pollSession(http(s), 0, 2_000) is SessionPoll.Failed)
        }
    }

    @Test
    fun aFailureMessageNeverHasTheToken() {
        val s = server { json(500, "{}") }
        val poll = pollSession(http(s), 0, 2_000) as SessionPoll.Failed
        assertFalse(poll.message.contains("tok-secret-7f3a"))
    }

    @Test
    fun aResetPropagates() {
        val s = server { Reply.Reset }
        try {
            pollSession(http(s), 0, 2_000)
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
    }

    @Test
    fun noServerPropagates() {
        val h = PerchHttp("127.0.0.1", closedPort(), "t", connectTimeoutMs = 1_000, readTimeoutMs = 1_000)
        try {
            pollSession(h, 0, 1_000)
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
    }

    @Test
    fun thePollsOwnTimeoutIsUsed() {
        val s = server { Reply.Hang }
        val h = PerchHttp("127.0.0.1", s.port, "t", connectTimeoutMs = 2_000, readTimeoutMs = 30_000)
        val started = System.nanoTime()
        try {
            pollSession(h, 0, readTimeoutMs = 300)
            fail("expected a SocketTimeoutException")
        } catch (e: SocketTimeoutException) {
            assertTrue((System.nanoTime() - started) / 1_000_000 < 5_000)
        }
    }

    @Test
    fun aLongPollThatTakesLongerThanTheDefaultTimeoutIsAllowed() {
        val s = server {
            Thread.sleep(600)
            Reply.Plain(204, contentLength = false)
        }
        val h = PerchHttp("127.0.0.1", s.port, "t", connectTimeoutMs = 2_000, readTimeoutMs = 200)
        assertEquals(SessionPoll.NoChange, pollSession(h, 1, readTimeoutMs = 5_000))
    }

    // -- Backoff -----------------------------------------------------------

    private fun delays(b: Backoff, n: Int) = (1..n).map { b.nextDelayMs() }

    @Test
    fun theDefaultScheduleDoublesToFifteenSeconds() {
        assertEquals(
            listOf(1_000L, 2_000L, 4_000L, 8_000L, 15_000L, 15_000L, 15_000L),
            delays(Backoff(), 7),
        )
    }

    @Test
    fun aCustomScheduleIsCapped() {
        assertEquals(listOf(100L, 200L, 350L, 350L), delays(Backoff(100, 350), 4))
    }

    @Test
    fun aCapEqualToTheStartNeverGrows() {
        assertEquals(listOf(500L, 500L, 500L), delays(Backoff(500, 500), 3))
    }

    @Test
    fun resetStartsOver() {
        val b = Backoff()
        delays(b, 4)
        b.reset()
        assertEquals(listOf(1_000L, 2_000L), delays(b, 2))
    }

    @Test
    fun resetBeforeAnyDelayChangesNothing() {
        val b = Backoff()
        b.reset()
        assertEquals(1_000L, b.nextDelayMs())
    }

    @Test
    fun twoBackoffsAreIndependent() {
        val a = Backoff()
        val b = Backoff()
        delays(a, 3)
        assertEquals(1_000L, b.nextDelayMs())
    }

    @Test
    fun aLongRunOfFailuresStaysAtTheCap() {
        val b = Backoff()
        val all = delays(b, 100)
        assertEquals(15_000L, all.last())
        assertTrue(all.all { it in 1_000L..15_000L })
        assertEquals(all.sorted(), all)
    }

    // -- launcherStateMap --------------------------------------------------

    private val shell = "3.50.0-perch-371f77202a73-t65d7b7ea"

    @Test
    fun theMapHasExactlyTheKeysOfTheContract() {
        val map = launcherStateMap(false, null, emptyList(), shell, null, null)
        assertEquals(
            setOf("paired", "server", "recents", "shellVersion", "engineRev", "lastError", "link"),
            map.keys,
        )
    }

    @Test
    fun theKeysAreTheOnesTheDartFakeUses() {
        val dart = File("../../test/support/fake_host.dart")
        check(dart.isFile) { "Dart contract file missing: ${dart.absolutePath}" }
        val text = dart.readText()
        for (key in launcherStateMap(false, null, emptyList(), shell, null, null).keys) {
            assertTrue("the Dart fake has no '$key'", text.contains("'$key':"))
        }
    }

    @Test
    fun anUnpairedStateWithNothing() {
        val map = launcherStateMap(false, null, emptyList(), shell, null, null)
        assertEquals(false, map["paired"])
        assertNull(map["server"])
        assertEquals(emptyList<Any?>(), map["recents"])
        assertEquals(shell, map["shellVersion"])
        assertEquals("371f77202a73", map["engineRev"])
        assertNull(map["lastError"])
        assertNull(map["link"])
    }

    @Test
    fun theServerIsAMapOfHostPortAndName() {
        val map = launcherStateMap(true, ServerInfo("192.168.1.50", 8787, "dev-laptop"), emptyList(), shell, null, null)
        assertEquals(true, map["paired"])
        assertEquals(
            mapOf("host" to "192.168.1.50", "port" to 8787, "name" to "dev-laptop"),
            map["server"],
        )
        assertTrue((map["server"] as Map<*, *>)["port"] is Int)
    }

    @Test
    fun theRecentsAreMapsInOrder() {
        val recents = listOf(
            Recent("b2", "Beta", "other", 5L),
            Recent("a1", "Alpha", "dev-laptop", 1_700_000_000_000L),
        )
        val map = launcherStateMap(true, null, recents, shell, null, null)
        assertEquals(
            listOf(
                mapOf("id" to "b2", "name" to "Beta", "server" to "other", "lastUsed" to 5L),
                mapOf("id" to "a1", "name" to "Alpha", "server" to "dev-laptop", "lastUsed" to 1_700_000_000_000L),
            ),
            map["recents"],
        )
    }

    @Test
    fun theErrorAndTheLinkAreStrings() {
        val link = "perch://connect?host=h&port=1&code=K7MQ3X"
        val map = launcherStateMap(false, null, emptyList(), shell, "Download failed", link)
        assertEquals("Download failed", map["lastError"])
        assertEquals(link, map["link"])
    }

    @Test
    fun theEngineComesFromTheShellVersion() {
        assertEquals("", launcherStateMap(false, null, emptyList(), "1.0", null, null)["engineRev"])
        assertEquals("", launcherStateMap(false, null, emptyList(), "", null, null)["engineRev"])
        assertEquals(
            "cdbeda788a29",
            launcherStateMap(false, null, emptyList(), "3.10.6-perch-cdbeda788a29-t0a1b2c3d", null, null)["engineRev"],
        )
    }

    @Test
    fun onlyStandardCodecTypesAreUsed() {
        val map = launcherStateMap(
            true, ServerInfo("h", 1, "n"), listOf(Recent("a", "A", "s", 1L)), shell, "e", "l",
        )
        fun check(value: Any?) {
            when (value) {
                null, is Boolean, is Int, is Long, is Double, is String -> Unit
                is List<*> -> value.forEach { check(it) }
                is Map<*, *> -> value.forEach { (k, v) ->
                    assertTrue("key $k", k is String)
                    check(v)
                }
                else -> fail("not a standard codec type: ${value.javaClass}")
            }
        }
        check(map)
    }

    @Test
    fun theMapHasNoToken() {
        val map = launcherStateMap(true, ServerInfo("h", 1, "n"), emptyList(), shell, null, null)
        assertFalse(map.toString().contains("token"))
    }
}
