package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import java.net.SocketTimeoutException
import org.junit.After
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The launcher's conversations with `perch serve` (`wifi/LauncherClient.kt`),
 * as top-level functions over [PerchHttp]; blocking.
 *
 * - `pair(host, port, code, device, attemptId, connectTimeoutMs = 5000,
 *   readTimeoutMs = 10000, attempts = 3, backoff = Backoff(500, 2000), sleep =
 *   { Thread.sleep(it) }, gate: NetworkGate? = null, gateTimeoutMs = 10000):
 *   PairOutcome` is `POST /v1/pair` with a `PairRequest` (the code normalized,
 *   the [attemptId]; no `Authorization`). The [attemptId] must be valid
 *   (`isValidAttemptId`, else `IllegalArgumentException` and nothing is sent);
 *   `newAttemptId(random = SecureRandom())` makes one (22 characters:
 *   16 random bytes, unpadded base64url).
 *
 *   THE RETRY (device bug: a request fired just after the app restarted
 *   reached the server, but the answer never came back and the single-use code
 *   was burnt): when a try fails with an `IOException` (refused, reset, closed
 *   without an answer, truncated, no answer in time) the SAME request (same
 *   attemptId, same code) is sent again, up to [attempts] tries in all, with
 *   `sleep(backoff.nextDelayMs())` between tries (500, 1000, 2000 ms by
 *   default; none before the first try, none after the last, none on
 *   success). The server answers a repeated attempt with the same token. A
 *   try that gets an HTTP answer is never retried: 200, 403, 410, 429 and the
 *   others end it. After the last failed try the outcome is `unreachable`.
 *
 *   `NetworkGate` (see NetworkGateTest.kt): when a [gate] is given, a try may
 *   start only after `gate.awaitReady(gateTimeoutMs)`, which is asked before
 *   EVERY try; when it says no, no request is sent and the outcome is
 *   `Failed("unreachable")`.
 *
 *   Outcomes: `PairOutcome.Paired(session:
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
 * - `launcherStateMap(paired, server, recents, shellVersion, lastError, link,
 *   projectShellKeys = emptyMap(), projectEngineRevs = emptyMap())`:
 *   `projectShellKeys` maps a project id to the `shellKey` and `projectEngineRevs`
 *   to the `engineRev` of its stored manifest (null or no entry: unknown). Every recents
 *   entry has the keys `id, name, server, lastUsed, compatible, reason`:
 *   `compatible` is true only when the project's engine is the shell's AND its
 *   key is, and `reason` is `incompatibleProjectMessage(engine, key,
 *   shellVersion)` (a String, null when compatible);
 * - `launcherStateMap(paired, server, recents, shellVersion, lastError, link)`
 *   is the map of the channel contract in apps/perch_shell/test/support/
 *   fake_host.dart (standard-codec types only), with `engineRev` read from the
 *   shell version name (`""` when it has none).
 */
class LauncherClientTest {
    private val servers = mutableListOf<FakeHttpServer>()
    private val device = DeviceInfo("SM-S936U", 36, "3.50.0-perch-371f77202a73-t65d7b7ea")
    private val attempt = "attempt-0123456789ab"
    private val sleeps = mutableListOf<Long>()

    @After
    fun tearDown() {
        servers.forEach { it.close() }
    }

    private fun server(handler: (FakeRequest) -> Reply): FakeHttpServer =
        FakeHttpServer(handler).also { servers.add(it) }

    private fun json(status: Int, text: String, reason: String = "OK") =
        Reply.Plain(status, text.toByteArray(), mapOf("Content-Type" to "application/json"), reason = reason)

    private fun doPair(
        s: FakeHttpServer,
        code: String = "k7m-q3x",
        readTimeoutMs: Int = 5_000,
        attempts: Int = 3,
        backoff: Backoff = Backoff(500, 2_000),
        gate: NetworkGate? = null,
        attemptId: String = attempt,
    ) = pair(
        "127.0.0.1", s.port, code, device, attemptId,
        connectTimeoutMs = 2_000, readTimeoutMs = readTimeoutMs,
        attempts = attempts, backoff = backoff, sleep = { sleeps.add(it) }, gate = gate,
    )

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
        assertEquals(PairRequest("K7MQ3X", attempt, device), PairRequest.fromJson(sent.bodyText))
    }

    @Test
    fun pairSendsTheInstallIdOfTheDevice() {
        val s = server { json(200, PairResponse("t", "dev-laptop").toJson().toString()) }
        val withId = device.copy(installId = "install-0123456789abcdef")
        pair(
            "127.0.0.1", s.port, "k7m-q3x", withId, attempt,
            connectTimeoutMs = 2_000, readTimeoutMs = 5_000, sleep = { sleeps.add(it) },
        )
        val sent = PairRequest.fromJson(s.requests.single().bodyText)
        assertEquals("install-0123456789abcdef", sent.device.installId)
        assertEquals(withId, sent.device)
    }

    @Test
    fun theSameInstallIdIsSentOnEveryTry() {
        var calls = 0
        val s = server {
            calls++
            if (calls == 1) Reply.Drop else json(200, PairResponse("t", "dev-laptop").toJson().toString())
        }
        val withId = device.copy(installId = "install-0123456789abcdef")
        pair(
            "127.0.0.1", s.port, "k7m-q3x", withId, attempt,
            connectTimeoutMs = 2_000, readTimeoutMs = 5_000, sleep = { sleeps.add(it) },
        )
        val ids = s.requests.map { PairRequest.fromJson(it.bodyText).device.installId }
        assertEquals(listOf("install-0123456789abcdef", "install-0123456789abcdef"), ids)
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
        val outcome = pair(
            "127.0.0.1", closedPort(), "K7MQ3X", device, attempt,
            connectTimeoutMs = 1_000, readTimeoutMs = 1_000, sleep = { sleeps.add(it) },
        )
        assertEquals(PairOutcome.Failed("unreachable"), outcome)
        assertEquals(listOf(500L, 1_000L), sleeps)
    }

    @Test
    fun aResetIsUnreachable() {
        val s = server { Reply.Reset }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s))
        assertEquals("every try was made", 3, s.requests.size)
    }

    @Test
    fun noAnswerInTimeIsUnreachable() {
        val s = server { Reply.Hang }
        val started = System.nanoTime()
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s, readTimeoutMs = 400))
        assertTrue((System.nanoTime() - started) / 1_000_000 < 10_000)
        assertEquals(3, s.requests.size)
    }

    @Test
    fun aTruncatedAnswerIsUnreachable() {
        val s = server { Reply.Truncated(100, "short".toByteArray()) }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s))
        assertEquals(3, s.requests.size)
    }

    @Test
    fun aCodeThatIsNotACodeSendsNothing() {
        val s = server { json(200, "{}") }
        for (code in listOf("", "abc", "K7MQ30", "K7MQ3XA", "not a code")) {
            assertEquals(code, PairOutcome.Failed("wrong_code"), doPair(s, code = code))
        }
        assertEquals(0, s.requests.size)
        assertEquals(emptyList<Long>(), sleeps)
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

    // -- the retry (a reply that never arrived) ---------------------------

    private fun flaky(first: List<Reply>, then: Reply): FakeHttpServer {
        var n = 0
        return server {
            val i = n++
            if (i < first.size) first[i] else then
        }
    }

    private val replayed get() = json(200, PairResponse("tok-replayed-token", "dev-laptop").toJson().toString())

    private fun bodies(s: FakeHttpServer) = s.requests.map { it.bodyText }

    @Test
    fun aDroppedReplyIsAskedAgainWithTheSameAttemptId() {
        val s = flaky(listOf(Reply.Drop), replayed)
        val outcome = doPair(s) as PairOutcome.Paired
        assertEquals("tok-replayed-token", outcome.session.token)
        assertEquals(2, s.requests.size)
        val first = PairRequest.fromJson(s.requests[0].bodyText)
        val second = PairRequest.fromJson(s.requests[1].bodyText)
        assertEquals(attempt, first.attemptId)
        assertEquals(first, second)
        assertEquals(bodies(s)[0], bodies(s)[1])
        assertEquals(listOf(500L), sleeps)
    }

    @Test
    fun everyKindOfLostReplyIsRetried() {
        for (lost in listOf<Reply>(
            Reply.Drop,
            Reply.Reset,
            Reply.Truncated(100, "short".toByteArray()),
            Reply.TruncatedChunked("{\"tok".toByteArray()),
            Reply.Raw("garbage\r\n\r\n".toByteArray()),
            Reply.Raw(ByteArray(0)),
        )) {
            sleeps.clear()
            val s = flaky(listOf(lost), replayed)
            assertTrue("${lost.javaClass.simpleName}: ${doPair(s)}", sleeps.isNotEmpty() && s.requests.size == 2)
        }
    }

    @Test
    fun noAnswerInTimeIsRetried() {
        val s = flaky(listOf(Reply.Hang), replayed)
        assertTrue(doPair(s, readTimeoutMs = 300) is PairOutcome.Paired)
        assertEquals(2, s.requests.size)
    }

    @Test
    fun twoLostRepliesAreStillRecovered() {
        val s = flaky(listOf(Reply.Drop, Reply.Drop), replayed)
        assertTrue(doPair(s) is PairOutcome.Paired)
        assertEquals(3, s.requests.size)
        assertEquals(listOf(500L, 1_000L), sleeps)
        assertEquals(setOf(bodies(s)[0]), bodies(s).toSet())
    }

    @Test
    fun threeLostRepliesGiveUp() {
        val s = server { Reply.Drop }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(s))
        assertEquals(3, s.requests.size)
        assertEquals("no wait after the last try", listOf(500L, 1_000L), sleeps)
        assertEquals(1, bodies(s).toSet().size)
    }

    @Test
    fun theNumberOfTriesIsConfigurable() {
        val one = server { Reply.Drop }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(one, attempts = 1))
        assertEquals(1, one.requests.size)
        assertEquals(emptyList<Long>(), sleeps)

        val four = server { Reply.Drop }
        assertEquals(PairOutcome.Failed("unreachable"), doPair(four, attempts = 4))
        assertEquals(4, four.requests.size)
        assertEquals(listOf(500L, 1_000L, 2_000L), sleeps)
    }

    @Test
    fun theBackoffIsConfigurable() {
        val s = server { Reply.Drop }
        doPair(s, attempts = 4, backoff = Backoff(10, 20))
        assertEquals(listOf(10L, 20L, 20L), sleeps)
    }

    @Test
    fun noWaitBeforeTheFirstTryOrAfterASuccess() {
        val s = server { replayed }
        doPair(s)
        assertEquals(emptyList<Long>(), sleeps)
        assertEquals(1, s.requests.size)
    }

    @Test
    fun anHttpAnswerIsNeverRetried() {
        for (status in listOf(200, 400, 403, 410, 429, 500, 503)) {
            sleeps.clear()
            val s = server { json(status, """{"error":"x"}""") }
            doPair(s)
            assertEquals("status $status", 1, s.requests.size)
            assertEquals(emptyList<Long>(), sleeps)
        }
    }

    @Test
    fun aWrongCodeAfterALostReplyIsWrongCode() {
        val s = flaky(listOf(Reply.Drop), json(403, """{"error":"wrong_code"}""", reason = "Forbidden"))
        assertEquals(PairOutcome.Failed("wrong_code"), doPair(s))
        assertEquals(2, s.requests.size)
    }

    @Test
    fun theOtherStatusesAfterALostReplyAreMappedToo() {
        for ((status, error) in listOf(410 to "expired", 429 to "locked")) {
            val s = flaky(listOf(Reply.Reset), json(status, """{"error":"$error"}""", reason = "x"))
            assertEquals(PairOutcome.Failed(error), doPair(s))
        }
    }

    @Test
    fun theRetriedRequestHasTheNormalizedCode() {
        val s = flaky(listOf(Reply.Drop), replayed)
        doPair(s, code = " k7m-q3x ")
        for (request in s.requests) {
            assertEquals("K7MQ3X", PairRequest.fromJson(request.bodyText).code)
            assertNull(request.header("authorization"))
        }
    }

    // -- Dart's exact bytes ------------------------------------------------

    @Test
    fun dartsExactAnswerIsRead() {
        for (split in listOf(false, true)) {
            val s = server {
                Reply.DartJson(200, "OK", PairResponse("tok-from-dart", "dev-laptop").toJson().toString(), split)
            }
            val outcome = doPair(s)
            assertEquals("split=$split", "tok-from-dart", (outcome as PairOutcome.Paired).session.token)
            assertEquals(1, s.requests.size)
        }
    }

    @Test
    fun dartsErrorAnswersAreRead() {
        for ((status, reason, error) in listOf(
            Triple(403, "Forbidden", "wrong_code"),
            Triple(410, "Gone", "expired"),
            Triple(429, "Too Many Requests", "locked"),
        )) {
            for (split in listOf(false, true)) {
                val s = server { Reply.DartJson(status, reason, """{"error":"$error"}""", split) }
                assertEquals("$status split=$split", PairOutcome.Failed(error), doPair(s))
                assertEquals(1, s.requests.size)
            }
        }
    }

    @Test
    fun dartsBadRequestMessageIsShown() {
        val s = server { Reply.DartJson(400, "Bad Request", """{"error":"bad_request","message":"attemptId is missing"}""") }
        assertEquals(PairOutcome.Failed("attemptId is missing"), doPair(s))
    }

    @Test
    fun aLostReplyThenDartsAnswerIsRecovered() {
        val s = flaky(
            listOf(Reply.Drop),
            Reply.DartJson(200, "OK", PairResponse("tok-from-dart", "dev-laptop").toJson().toString()),
        )
        assertEquals("tok-from-dart", (doPair(s) as PairOutcome.Paired).session.token)
    }

    // -- the attempt id ----------------------------------------------------

    @Test
    fun anInvalidAttemptIdIsRefusedBeforeAnythingIsSent() {
        val s = server { replayed }
        for (id in listOf("", "short", "a".repeat(65), "attempt 0123456789ab", "attempt/0123456789ab")) {
            try {
                doPair(s, attemptId = id)
                fail("expected an IllegalArgumentException for \"$id\"")
            } catch (e: IllegalArgumentException) {
                // good
            }
        }
        assertEquals(0, s.requests.size)
    }

    @Test
    fun newAttemptIdsAreValidAndDifferent() {
        val ids = (1..200).map { newAttemptId() }
        for (id in ids) {
            assertTrue(id, isValidAttemptId(id))
            assertEquals(id, 22, id.length)
        }
        assertEquals(200, ids.toSet().size)
    }

    @Test
    fun anAttemptIdFollowsItsRandom() {
        assertEquals(newAttemptId(java.util.Random(42)), newAttemptId(java.util.Random(42)))
        assertFalse(newAttemptId(java.util.Random(1)) == newAttemptId(java.util.Random(2)))
    }

    @Test
    fun theAttemptIdIsNeverInAnOutcome() {
        val secret = "attempt-secret-id-7777"
        for (reply in listOf<Reply>(
            replayed,
            json(403, """{"error":"wrong_code"}"""),
            json(500, """{"error":"x","message":"oops"}"""),
            Reply.Drop,
        )) {
            val s = server { reply }
            val outcome = doPair(s, attemptId = secret)
            assertFalse(outcome.toString(), outcome.toString().contains(secret))
        }
    }

    // -- the network gate --------------------------------------------------

    private class Clock {
        var now = 0L
        val slept = mutableListOf<Long>()
        fun sleep(ms: Long) {
            slept.add(ms)
            now += ms
        }
    }

    private fun gateOf(clock: Clock, resumed: () -> Boolean, network: () -> Boolean) =
        NetworkGate(resumed, network, now = { clock.now }, sleep = clock::sleep, pollMs = 50)

    @Test
    fun aReadyGateLetsTheRequestThrough() {
        val clock = Clock()
        val s = server { replayed }
        assertTrue(doPair(s, gate = gateOf(clock, { true }, { true })) is PairOutcome.Paired)
        assertEquals(emptyList<Long>(), clock.slept)
        assertEquals(1, s.requests.size)
    }

    @Test
    fun aGateThatNeverOpensIsUnreachableAndSendsNothing() {
        val clock = Clock()
        val s = server { replayed }
        val outcome = doPair(s, gate = gateOf(clock, { true }, { false }))
        assertEquals(PairOutcome.Failed("unreachable"), outcome)
        assertEquals(0, s.requests.size)
        assertTrue(clock.now >= 10_000)
    }

    @Test
    fun theGateIsWaitedFor() {
        val clock = Clock()
        val s = server { replayed }
        val gate = gateOf(clock, { true }, { clock.now >= 300 })
        assertTrue(doPair(s, gate = gate) is PairOutcome.Paired)
        assertEquals(1, s.requests.size)
        assertTrue(clock.now in 300..400)
    }

    @Test
    fun theGateIsAskedBeforeEveryTry() {
        val clock = Clock()
        var open = true
        val s = server {
            open = false // the app goes to the background after the first try
            Reply.Drop
        }
        val outcome = doPair(s, gate = gateOf(clock, { open }, { true }))
        assertEquals(PairOutcome.Failed("unreachable"), outcome)
        assertEquals("the second try never started", 1, s.requests.size)
    }

    // -- pollSession -------------------------------------------------------

    private fun manifest(rev: Long) = SessionManifest(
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
        val map = launcherStateMap(
            true, null, recents, shell, null, null,
            mapOf("b2" to "65d7b7ea", "a1" to "65d7b7ea"),
            mapOf("b2" to "371f77202a73", "a1" to "371f77202a73"),
        )
        assertEquals(
            listOf(
                mapOf(
                    "id" to "b2", "name" to "Beta", "server" to "other", "lastUsed" to 5L,
                    "compatible" to true, "reason" to null,
                ),
                mapOf(
                    "id" to "a1", "name" to "Alpha", "server" to "dev-laptop",
                    "lastUsed" to 1_700_000_000_000L, "compatible" to true, "reason" to null,
                ),
            ),
            map["recents"],
        )
    }

    @Suppress("UNCHECKED_CAST")
    private fun recentEntries(
        keys: Map<String, String?>,
        vararg ids: String,
        engines: Map<String, String?> = ids.associateWith { "371f77202a73" },
    ): List<Map<String, Any?>> =
        launcherStateMap(
            true, null, ids.map { Recent(it, it, "s", 1L) }, shell, null, null, keys, engines,
        )["recents"] as List<Map<String, Any?>>

    @Test
    fun aProjectOfAnotherEngineButTheSameShellKeyIsNotCompatible() {
        val entry = recentEntries(mapOf("p" to "65d7b7ea"), "p", engines = mapOf("p" to "aaaaaaaaaaaa")).single()
        assertEquals(false, entry["compatible"])
        assertEquals(incompatibleEngineMessage("aaaaaaaaaaaa", shell), entry["reason"])
        assertTrue((entry["reason"] as String).contains("aaaaaaaaaaaa"))
        assertTrue((entry["reason"] as String).contains("371f77202a73"))
    }

    @Test
    fun aProjectWithNoKnownEngineIsNotCompatible() {
        for (engines in listOf(emptyMap<String, String?>(), mapOf<String, String?>("p" to null))) {
            val entry = recentEntries(mapOf("p" to "65d7b7ea"), "p", engines = engines).single()
            assertEquals(false, entry["compatible"])
            assertTrue((entry["reason"] as String).contains("Flutter engine"))
        }
    }

    @Test
    fun theEngineIsJudgedPerProject() {
        val entries = recentEntries(
            mapOf("good" to "65d7b7ea", "bad" to "65d7b7ea"), "good", "bad",
            engines = mapOf("good" to "371f77202a73", "bad" to "bbbbbbbbbbbb"),
        )
        assertEquals(listOf(true, false), entries.map { it["compatible"] })
    }

    @Test
    fun aProjectOfAnotherShellIsNotCompatible() {
        val entry = recentEntries(mapOf("p" to "deadbeef"), "p").single()
        assertEquals(false, entry["compatible"])
        assertEquals(incompatibleShellMessage("deadbeef", shell), entry["reason"])
        assertTrue((entry["reason"] as String).contains("flutter run -d perch"))
    }

    @Test
    fun aProjectWithNoKnownKeyIsNotCompatible() {
        for (keys in listOf(emptyMap<String, String?>(), mapOf<String, String?>("p" to null))) {
            val entry = recentEntries(keys, "p").single()
            assertEquals(false, entry["compatible"])
            assertEquals(incompatibleShellMessage(null, shell), entry["reason"])
            assertTrue((entry["reason"] as String).contains("Rebuild this project from your laptop"))
        }
    }

    @Test
    fun eachRecentIsJudgedByItsOwnKey() {
        val entries = recentEntries(mapOf("good" to "65d7b7ea", "bad" to "deadbeef"), "good", "bad")
        assertEquals(listOf(true, false), entries.map { it["compatible"] })
        assertNull(entries[0]["reason"])
        assertNotNull(entries[1]["reason"])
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
