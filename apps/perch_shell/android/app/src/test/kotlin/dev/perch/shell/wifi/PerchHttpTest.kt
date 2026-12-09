package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import java.net.ConnectException
import java.net.SocketTimeoutException
import org.junit.After
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * `PerchHttp` (`wifi/PerchHttp.kt`): a minimal HTTP/1.1 client over a raw
 * `java.net.Socket`, because Android blocks cleartext for its Java HTTP
 * clients and the server (Dart's) is plain HTTP on the LAN.
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM):
 * - `class HttpResponse(val status: Int, val headers: Map<String, String>, val
 *   body: ByteArray)` with `val text: String` (the body as UTF-8); header names
 *   are lower case in the map; a header repeated is joined with `,`;
 * - `class PerchHttp(host: String, port: Int, token: String? = null,
 *   connectTimeoutMs: Int = 5_000, readTimeoutMs: Int = 30_000)` with
 *   - `fun get(path: String, readTimeoutMs: Int? = null): HttpResponse`;
 *   - `fun postJson(path: String, json: String, readTimeoutMs: Int? = null):
 *     HttpResponse`;
 *   - `fun download(path: String, target: File, maxBytes: Long? = null):
 *     HttpResponse`;
 *   (the per-call timeout replaces the default one for that call, for long
 *   polls). Blocking; the caller runs it off the main thread.
 * - the request: `<METHOD> <path> HTTP/1.1` (the path verbatim, query
 *   included), `Host: <host>:<port>`, `Connection: close`, `Authorization:
 *   Bearer <token>` only when there is a token; a POST also has
 *   `Content-Type: application/json` and `Content-Length: <UTF-8 bytes>`;
 * - the response: status line, headers, then the body by `Content-Length`, by
 *   `Transfer-Encoding: chunked` (hex sizes in either case, chunk extensions,
 *   trailers, chunks split across writes) or, with neither, until the server
 *   closes. 1xx/204/304 have no body: the call returns at once even if the
 *   server keeps the connection open. Any status is a normal result (401, 403,
 *   404, 302 too: redirects are not followed);
 * - failures are `java.io.IOException`s: a refused connection
 *   (`ConnectException`), no answer within the timeout (`SocketTimeoutException`),
 *   a reset, a body shorter than promised, a chunked body that stops early, a
 *   malformed status line;
 * - `download` streams the body of a 200 to [target] (parent directories
 *   created) and returns the response with an EMPTY body; for any other status
 *   the target is not touched and the response carries the (small) body; when
 *   it fails half-way nothing is left: the target is as it was before (an
 *   existing file keeps its content) and no temporary file stays beside it.
 *
 * `download(..., maxBytes)` (the declared size of the file; null = no limit): a
 * 200 whose body is longer than [maxBytes] fails with `class
 * ResponseTooLargeException(message: String) : IOException` (a `Content-Length`
 * above it is refused before any byte is read; a chunked or close-delimited
 * body is cut off as soon as it passes it). Nothing is left (no target, no
 * temporary file; an existing target keeps its content). A body of exactly
 * [maxBytes] is fine; a body shorter than promised stays the plain IOException
 * it was. Other statuses are not limited. No request ever carries an `Origin`
 * header (the server refuses browser requests by it).
 *
 * The body of a response whose status is not 200 (`get`, `postJson`, `download`:
 * the error paths, which are read into memory) is at most 65536 bytes: one
 * byte more, whatever the framing (`Content-Length` refused up front, a chunked
 * or close-delimited body cut off), fails with `ResponseTooLargeException`. 200
 * bodies of `get` and `postJson` are not capped; 1xx/204/304 have none.
 */
class PerchHttpTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val servers = mutableListOf<FakeHttpServer>()

    @After
    fun closeServers() {
        servers.forEach { it.close() }
    }

    private fun server(handler: (FakeRequest) -> Reply): FakeHttpServer =
        FakeHttpServer(handler).also { servers.add(it) }

    private fun client(
        server: FakeHttpServer,
        token: String? = null,
        readTimeoutMs: Int = 5_000,
    ) = PerchHttp("127.0.0.1", server.port, token, connectTimeoutMs = 2_000, readTimeoutMs = readTimeoutMs)

    private fun bytes(text: String) = text.toByteArray()

    // -- requests ----------------------------------------------------------

    @Test
    fun aGetWithoutATokenHasNoAuthorization() {
        val s = server { Reply.Plain(200, bytes("hi")) }
        val r = client(s).get("/v1/session")
        assertEquals(200, r.status)
        val sent = s.requests.single()
        assertEquals("GET", sent.method)
        assertEquals("/v1/session", sent.target)
        assertEquals("127.0.0.1:${s.port}", sent.header("host"))
        assertEquals("close", sent.header("connection")?.lowercase())
        assertNull(sent.header("authorization"))
        assertEquals(0, sent.body.size)
    }

    @Test
    fun theBearerTokenIsSent() {
        val s = server { Reply.Plain(200) }
        client(s, token = "tok-123").get("/x")
        assertEquals("Bearer tok-123", s.requests.single().header("authorization"))
    }

    @Test
    fun theQueryIsSentVerbatim() {
        val s = server { Reply.Plain(200) }
        client(s).get("/v1/session?since=3&x=a%20b")
        assertEquals("/v1/session?since=3&x=a%20b", s.requests.single().target)
        assertEquals("since=3&x=a%20b", s.requests.single().query)
    }

    @Test
    fun aPostSendsJson() {
        val s = server { Reply.Plain(204) }
        val body = """{"a":1,"b":"é"}"""
        val r = client(s, token = "t").postJson("/v1/status", body)
        assertEquals(204, r.status)
        val sent = s.requests.single()
        assertEquals("POST", sent.method)
        assertEquals("application/json", sent.header("content-type")?.substringBefore(';')?.trim())
        assertEquals(body.toByteArray(Charsets.UTF_8).size.toString(), sent.header("content-length"))
        assertEquals(body, sent.bodyText)
        assertEquals("Bearer t", sent.header("authorization"))
    }

    @Test
    fun aNonAsciiBodyIsCountedInBytes() {
        val s = server { Reply.Plain(200) }
        val body = "{\"m\":\"café ✓\"}"
        client(s).postJson("/x", body)
        assertEquals(body, s.requests.single().bodyText)
        assertEquals(body.toByteArray(Charsets.UTF_8).size.toString(), s.requests.single().header("content-length"))
    }

    @Test
    fun aLargeRequestBodyArrivesWhole() {
        val s = server { Reply.Plain(200) }
        val body = "{\"p\":\"" + "x".repeat(200_000) + "\"}"
        client(s).postJson("/x", body)
        assertEquals(body.length, s.requests.single().bodyText.length)
    }

    // -- responses ---------------------------------------------------------

    @Test
    fun aContentLengthBody() {
        val s = server { Reply.Plain(200, bytes("hello world"), mapOf("Content-Type" to "text/plain")) }
        val r = client(s).get("/")
        assertEquals(200, r.status)
        assertEquals("hello world", r.text)
        assertEquals("text/plain", r.headers["content-type"])
    }

    @Test
    fun headerNamesAreLowerCase() {
        val s = server { Reply.Plain(200, headers = mapOf("X-Mixed-CASE" to "v", "WWW-Authenticate" to "Bearer")) }
        val r = client(s).get("/")
        assertEquals("v", r.headers["x-mixed-case"])
        assertEquals("Bearer", r.headers["www-authenticate"])
    }

    @Test
    fun aChunkedBody() {
        val s = server { Reply.Chunked(200, listOf(bytes("hello "), bytes("chunked "), bytes("world"))) }
        assertEquals("hello chunked world", client(s).get("/").text)
    }

    @Test
    fun chunkedWithUpperCaseHexAndLongChunks() {
        val big = ByteArray(300) { (it % 251).toByte() }
        val s = server { Reply.Chunked(200, listOf(big, bytes("end")), upperCaseHex = true) }
        val r = client(s).get("/")
        assertArrayEquals(big + bytes("end"), r.body)
    }

    @Test
    fun chunkedWithExtensionsAndATrailer() {
        val s = server {
            Reply.Chunked(200, listOf(bytes("ab"), bytes("cd")), extensionsAndTrailer = true)
        }
        assertEquals("abcd", client(s).get("/").text)
    }

    @Test
    fun chunkedPiecesThatArriveSeparately() {
        val s = server { Reply.Chunked(200, listOf(bytes("one"), bytes("two"), bytes("three")), splitWrites = true) }
        assertEquals("onetwothree", client(s).get("/").text)
    }

    @Test
    fun anEmptyChunkedBody() {
        val s = server { Reply.Chunked(200, emptyList()) }
        val r = client(s).get("/")
        assertEquals(200, r.status)
        assertEquals(0, r.body.size)
    }

    @Test
    fun chunkedJsonLikeDartsServerSendsIt() {
        val s = server {
            Reply.Chunked(
                200,
                listOf(bytes("{\"rev\":"), bytes("2}")),
                headers = mapOf("Content-Type" to "application/json; charset=utf-8"),
            )
        }
        assertEquals("{\"rev\":2}", client(s).get("/").text)
    }

    @Test
    fun aBodyThatEndsWhenTheServerCloses() {
        val s = server { Reply.UntilClose(200, bytes("until the end")) }
        assertEquals("until the end", client(s).get("/").text)
    }

    @Test
    fun noContentReturnsAtOnceEvenIfTheServerStaysOpen() {
        val s = server { Reply.Plain(204, contentLength = false, holdOpenMs = 3_000, reason = "No Content") }
        val watch = System.nanoTime()
        val r = client(s, readTimeoutMs = 10_000).get("/v1/session?since=1")
        assertEquals(204, r.status)
        assertEquals(0, r.body.size)
        assertTrue("took too long", (System.nanoTime() - watch) / 1_000_000 < 2_000)
    }

    @Test
    fun anEmptyContentLengthZeroBody() {
        val s = server { Reply.Plain(200) }
        assertEquals(0, client(s).get("/").body.size)
    }

    @Test
    fun errorStatusesAreResultsNotExceptions() {
        for ((status, reason) in listOf(
            400 to "Bad Request", 401 to "Unauthorized", 403 to "Forbidden",
            404 to "Not Found", 405 to "Method Not Allowed", 410 to "Gone",
            429 to "Too Many Requests", 500 to "Internal Server Error",
        )) {
            val s = server { Reply.Plain(status, bytes("{\"error\":\"x\"}"), reason = reason) }
            val r = client(s).get("/")
            assertEquals(status, r.status)
            assertEquals("{\"error\":\"x\"}", r.text)
        }
    }

    @Test
    fun aRedirectIsNotFollowed() {
        val s = server { Reply.Plain(302, headers = mapOf("Location" to "http://elsewhere/"), reason = "Found") }
        val r = client(s).get("/")
        assertEquals(302, r.status)
        assertEquals("http://elsewhere/", r.headers["location"])
        assertEquals(1, s.requests.size)
    }

    @Test
    fun aStatusLineWithoutAReasonPhrase() {
        val s = server { Reply.Raw("HTTP/1.1 200\r\nContent-Length: 2\r\n\r\nok".toByteArray()) }
        assertEquals("ok", client(s).get("/").text)
    }

    @Test
    fun aBinaryBodyIsKeptByteForByte() {
        val data = ByteArray(5000) { (it * 7).toByte() }
        val s = server { Reply.Plain(200, data) }
        assertArrayEquals(data, client(s).get("/").body)
    }

    // -- failures ----------------------------------------------------------

    @Test
    fun aRefusedConnection() {
        val http = PerchHttp("127.0.0.1", closedPort(), null, connectTimeoutMs = 2_000, readTimeoutMs = 2_000)
        try {
            http.get("/")
            fail("expected an IOException")
        } catch (e: ConnectException) {
            // good
        }
    }

    @Test
    fun noAnswerWithinTheTimeout() {
        val s = server { Reply.Hang }
        val started = System.nanoTime()
        try {
            client(s, readTimeoutMs = 400).get("/")
            fail("expected a SocketTimeoutException")
        } catch (e: SocketTimeoutException) {
            val ms = (System.nanoTime() - started) / 1_000_000
            assertTrue("gave up too soon: $ms ms", ms >= 300)
            assertTrue("gave up too late: $ms ms", ms < 5_000)
        }
    }

    @Test
    fun aPerCallTimeoutReplacesTheDefault() {
        val s = server { Reply.Hang }
        val http = client(s, readTimeoutMs = 20_000)
        val started = System.nanoTime()
        try {
            http.get("/v1/session?since=1", readTimeoutMs = 300)
            fail("expected a SocketTimeoutException")
        } catch (e: SocketTimeoutException) {
            assertTrue((System.nanoTime() - started) / 1_000_000 < 5_000)
        }
    }

    @Test
    fun aLongPollLongerThanTheDefaultTimeoutIsAllowed() {
        val s = server {
            Thread.sleep(600)
            Reply.Plain(204, contentLength = false)
        }
        val http = client(s, readTimeoutMs = 300)
        assertEquals(204, http.get("/poll", readTimeoutMs = 5_000).status)
    }

    @Test
    fun aResetConnection() {
        val s = server { Reply.Reset }
        try {
            client(s).get("/")
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
    }

    @Test
    fun aBodyShorterThanPromised() {
        val s = server { Reply.Truncated(100, bytes("only ten b")) }
        try {
            client(s).get("/")
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
    }

    @Test
    fun aChunkedBodyThatStopsEarly() {
        val s = server { Reply.TruncatedChunked(bytes("first chunk")) }
        try {
            client(s).get("/")
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
    }

    @Test
    fun aMalformedStatusLine() {
        for (raw in listOf("garbage\r\n\r\n", "HTTP/1.1 abc OK\r\n\r\n", "")) {
            val s = server { Reply.Raw(raw.toByteArray()) }
            try {
                client(s).get("/")
                fail("expected an IOException for \"$raw\"")
            } catch (e: IOException) {
                // good
            }
        }
    }

    // -- Dart's exact bytes ------------------------------------------------

    @Test
    fun dartsJsonAnswerIsRead() {
        for (split in listOf(false, true)) {
            val s = server { Reply.DartJson(200, "OK", """{"token":"abc","serverName":"dev-laptop"}""", split) }
            val r = client(s).postJson("/v1/pair", "{}")
            assertEquals("split=$split", 200, r.status)
            assertEquals("""{"token":"abc","serverName":"dev-laptop"}""", r.text)
        }
    }

    @Test
    fun dartsHeadersAreLowerCaseAndAllThere() {
        val s = server { Reply.DartJson(200, "OK", "{}") }
        val r = client(s).get("/")
        assertEquals("close", r.headers["connection"])
        assertEquals("application/json; charset=utf-8", r.headers["content-type"])
        assertEquals("SAMEORIGIN", r.headers["x-frame-options"])
        assertEquals("1; mode=block", r.headers["x-xss-protection"])
        assertEquals("nosniff", r.headers["x-content-type-options"])
        assertEquals("chunked", r.headers["transfer-encoding"])
    }

    @Test
    fun dartsErrorStatusesAreResults() {
        for ((status, reason) in listOf(
            400 to "Bad Request", 401 to "Unauthorized", 403 to "Forbidden", 404 to "Not Found",
            410 to "Gone", 429 to "Too Many Requests", 500 to "Internal Server Error",
        )) {
            val s = server { Reply.DartJson(status, reason, """{"error":"x"}""") }
            val r = client(s).get("/")
            assertEquals(status, r.status)
            assertEquals("""{"error":"x"}""", r.text)
        }
    }

    @Test
    fun dartsNoContentAnswerReturnsAtOnce() {
        val s = server { Reply.Dart204 }
        val started = System.nanoTime()
        val r = client(s, readTimeoutMs = 10_000).get("/v1/session?since=1")
        assertEquals(204, r.status)
        assertEquals(0, r.body.size)
        assertEquals("0", r.headers["content-length"])
        assertTrue((System.nanoTime() - started) / 1_000_000 < 2_000)
    }

    @Test
    fun dartsAnswerToADownloadIsStreamed() {
        val target = File(tmp.root, "dart.bin")
        val s = server { Reply.DartJson(200, "OK", "file bytes as json") }
        assertEquals(200, client(s).download("/f", target).status)
        assertEquals("file bytes as json", target.readText())
    }

    @Test
    fun aLargeDartAnswerInOneChunk() {
        val text = "{\"p\":\"" + "x".repeat(300_000) + "\"}"
        val s = server { Reply.DartJson(200, "OK", text) }
        assertEquals(text, client(s).get("/").text)
    }

    @Test
    fun aServerThatClosesWithoutAnswerIsAnIoException() {
        val s = server { Reply.Drop }
        try {
            client(s).postJson("/v1/pair", "{}")
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
        assertEquals("the request did arrive", 1, s.requests.size)
    }

    @Test
    fun aDroppedReplyToADownloadLeavesNothing() {
        val dir = tmp.newFolder("dropped")
        val s = server { Reply.Drop }
        try {
            client(s).download("/f", File(dir, "x.bin"))
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
        assertEquals(0, dir.list()!!.size)
    }

    // -- error bodies are capped at 64 KiB ---------------------------------

    private val cap = 65_536

    private fun assertTooBigBody(block: () -> Unit) {
        try {
            block()
            fail("expected a ResponseTooLargeException")
        } catch (e: ResponseTooLargeException) {
            assertTrue(e is IOException)
        }
    }

    @Test
    fun anErrorBodyOfExactlyTheCapIsKept() {
        for (status in listOf(400, 403, 404, 500)) {
            val s = server { Reply.Plain(status, ByteArray(cap) { 1 }, reason = "x") }
            val r = client(s).get("/e")
            assertEquals(status, r.status)
            assertEquals(cap, r.body.size)
        }
    }

    @Test
    fun anErrorBodyOneByteOverFailsWhateverTheCall() {
        val s = server { Reply.Plain(500, ByteArray(cap + 1) { 1 }, reason = "Boom") }
        assertTooBigBody { client(s).get("/e") }
        assertTooBigBody { client(s).postJson("/e", "{}") }
        assertTooBigBody { client(s).download("/e", File(tmp.root, "e.bin")) }
        assertFalse(File(tmp.root, "e.bin").exists())
    }

    @Test
    fun aHugeContentLengthIsRefusedBeforeReading() {
        val raw = "HTTP/1.1 500 Boom\r\nContent-Length: 50000000\r\nConnection: close\r\n\r\nx"
        val s = server { Reply.Raw(bytes(raw)) }
        assertTooBigBody { client(s).get("/e") }
    }

    @Test
    fun aChunkedErrorBodyIsCutOff() {
        val s = server { Reply.Chunked(403, List(100) { ByteArray(1_000) { 2 } }) }
        assertTooBigBody { client(s).get("/e") }
        assertTooBigBody { client(s).postJson("/e", "{}") }
    }

    @Test
    fun aCloseDelimitedErrorBodyIsCutOff() {
        val s = server { Reply.UntilClose(500, ByteArray(cap * 3) { 3 }) }
        assertTooBigBody { client(s).get("/e") }
    }

    @Test
    fun aLargeSuccessfulBodyIsNotCapped() {
        val s = server { Reply.Plain(200, ByteArray(cap * 4) { 4 }) }
        assertEquals(cap * 4, client(s).get("/ok").body.size)
        assertEquals(cap * 4, client(s).postJson("/ok", "{}").body.size)
    }

    // -- download: maxBytes ------------------------------------------------

    private fun assertTooLarge(target: File, block: () -> Unit) {
        try {
            block()
            fail("expected a ResponseTooLargeException")
        } catch (e: ResponseTooLargeException) {
            assertTrue(e is IOException)
        }
        assertFalse("a partial target is left", target.exists())
        val strays = target.absoluteFile.parentFile.list()?.toList() ?: emptyList()
        assertEquals("a temporary file is left: $strays", emptyList<String>(), strays)
    }

    @Test
    fun aContentLengthAboveTheLimitIsRefusedUpFront() {
        // It promises a million bytes and sends none: the refusal is the
        // declared length, not "shorter than promised".
        val s = server { Reply.Truncated(1_000_000, bytes("x")) }
        val target = File(tmp.root, "big/a.bin")
        assertTooLarge(target) { client(s).download("/f", target, maxBytes = 100) }
    }

    @Test
    fun aBodyOfExactlyTheLimitIsFine() {
        val s = server { Reply.Plain(200, ByteArray(100) { 7 }) }
        val target = File(tmp.root, "exact.bin")
        assertEquals(200, client(s).download("/f", target, maxBytes = 100).status)
        assertEquals(100L, target.length())
    }

    @Test
    fun oneByteOverTheLimitFails() {
        val s = server { Reply.Plain(200, ByteArray(101) { 7 }) }
        val target = File(tmp.root, "over/b.bin")
        assertTooLarge(target) { client(s).download("/f", target, maxBytes = 100) }
    }

    @Test
    fun aChunkedBodyIsCutOffMidStream() {
        val chunks = List(8) { ByteArray(50) { 1 } }
        val s = server { Reply.Chunked(200, chunks) }
        val target = File(tmp.root, "chunked/c.bin")
        assertTooLarge(target) { client(s).download("/f", target, maxBytes = 120) }
    }

    @Test
    fun aChunkedBodyWithinTheLimitIsFine() {
        val s = server { Reply.Chunked(200, List(4) { ByteArray(50) { 1 } }) }
        val target = File(tmp.root, "chunked-ok.bin")
        client(s).download("/f", target, maxBytes = 200)
        assertEquals(200L, target.length())
    }

    @Test
    fun aBodyThatEndsWhenTheServerClosesIsCutOffToo() {
        val s = server { Reply.UntilClose(200, ByteArray(300) { 2 }) }
        val target = File(tmp.root, "close/d.bin")
        assertTooLarge(target) { client(s).download("/f", target, maxBytes = 100) }
    }

    @Test
    fun aTooLargeDownloadKeepsAnExistingTarget() {
        val s = server { Reply.Plain(200, ByteArray(500) { 3 }) }
        val target = File(tmp.root, "keep3.bin").also { it.writeText("old content") }
        try {
            client(s).download("/f", target, maxBytes = 10)
            fail("expected a ResponseTooLargeException")
        } catch (e: ResponseTooLargeException) {
            // good
        }
        assertEquals("old content", target.readText())
        assertEquals(listOf("keep3.bin"), tmp.root.list()!!.filter { it.startsWith("keep3") })
    }

    @Test
    fun noLimitMeansNoLimit() {
        val s = server { Reply.Plain(200, ByteArray(200_000) { 4 }) }
        val target = File(tmp.root, "free.bin")
        client(s).download("/f", target)
        assertEquals(200_000L, target.length())
    }

    @Test
    fun anotherStatusIsNotLimited() {
        val s = server { Reply.Plain(404, ByteArray(2_000) { 5 }, reason = "Not Found") }
        val target = File(tmp.root, "none.bin")
        val r = client(s).download("/f", target, maxBytes = 10)
        assertEquals(404, r.status)
        assertEquals(2_000, r.body.size)
        assertFalse(target.exists())
    }

    @Test
    fun aBodyShorterThanPromisedIsStillThePlainFailure() {
        val s = server { Reply.Truncated(50, bytes("short")) }
        val target = File(tmp.root, "short.bin")
        try {
            client(s).download("/f", target, maxBytes = 100)
            fail("expected an IOException")
        } catch (e: ResponseTooLargeException) {
            fail("not too large: $e")
        } catch (e: IOException) {
            // good
        }
        assertFalse(target.exists())
    }

    // -- who is asking -------------------------------------------------------

    private fun identified(
        s: FakeHttpServer,
        token: String? = "t",
        identity: () -> ClientIdentity?,
    ) = PerchHttp("127.0.0.1", s.port, token, 2_000, 5_000, identity = identity)

    @Test
    fun everyAuthenticatedRequestCarriesTheBuildAndTheApp() {
        val s = server { Reply.Plain(200, bytes("x")) }
        var shell = "3.50.0-perch-371f77202a73-p49e1d99b"
        val c = identified(s) { ClientIdentity(shell, "com.example.app") }
        c.get("/a")
        c.postJson("/b", "{}")
        c.download("/c", File(tmp.root, "id.bin"))
        for (request in s.requests) {
            assertEquals(shell, request.header("x-perch-shell"))
            assertEquals("com.example.app", request.header("x-perch-app"))
        }
        shell = "3.50.0-perch-371f77202a73-t00000000"
        c.get("/d")
        assertEquals("asked each time", shell, s.requests.last().header("x-perch-shell"))
    }

    @Test
    fun withoutATokenOrAProviderThereAreNone() {
        val s = server { Reply.Plain(200) }
        identified(s, token = null) { ClientIdentity("v", "com.example.app") }.get("/a")
        client(s, token = "t").get("/b")
        identified(s) { null }.get("/c")
        for (request in s.requests) {
            assertNull(request.header("x-perch-shell"))
            assertNull(request.header("x-perch-app"))
        }
    }

    @Test
    fun aValueThatCouldBreakTheRequestIsLeftOut() {
        val s = server { Reply.Plain(200) }
        identified(s) { ClientIdentity("1.0\r\nX-Evil: 1", "com.example.app") }.get("/a")
        val sent = s.requests.single()
        assertNull(sent.header("x-evil"))
        assertNull(sent.header("x-perch-shell"))
        assertEquals("com.example.app", sent.header("x-perch-app"))
    }

    @Test
    fun noRequestCarriesAnOriginHeader() {
        val s = server { Reply.Plain(200, bytes("x")) }
        val c = client(s, token = "t")
        c.get("/a")
        c.postJson("/b", "{}")
        c.download("/c", File(tmp.root, "o.bin"), maxBytes = 10)
        assertEquals(3, s.requests.size)
        for (request in s.requests) {
            assertNull(request.header("origin"))
        }
    }

    // -- download ----------------------------------------------------------

    @Test
    fun aDownloadIsStreamedToTheFile() {
        val s = server { Reply.Plain(200, bytes("file content")) }
        val target = File(tmp.root, "out/a.bin")
        val r = client(s).download("/v1/files/abc", target)
        assertEquals(200, r.status)
        assertEquals(0, r.body.size)
        assertEquals("file content", target.readText())
    }

    @Test
    fun aChunkedDownload() {
        val s = server { Reply.Chunked(200, listOf(bytes("aa"), bytes("bb"), bytes("cc"))) }
        val target = File(tmp.root, "c.bin")
        client(s).download("/f", target)
        assertEquals("aabbcc", target.readText())
    }

    @Test
    fun aLargeDownloadByEitherFraming() {
        val data = ByteArray(3 * 1024 * 1024) { ((it * 31) % 251).toByte() }
        val plain = server { Reply.Plain(200, data) }
        val chunked = server {
            Reply.Chunked(200, data.toList().chunked(65536).map { it.toByteArray() })
        }
        for (s in listOf(plain, chunked)) {
            val target = File(tmp.root, "big-${s.port}.bin")
            val r = client(s, readTimeoutMs = 20_000).download("/f", target)
            assertEquals(200, r.status)
            assertEquals(data.size.toLong(), target.length())
            assertArrayEquals(data, target.readBytes())
        }
    }

    @Test
    fun anEmptyDownload() {
        val s = server { Reply.Plain(200) }
        val target = File(tmp.root, "empty.bin")
        assertEquals(200, client(s).download("/f", target).status)
        assertTrue(target.isFile)
        assertEquals(0L, target.length())
    }

    @Test
    fun theBearerTokenIsSentOnDownloads() {
        val s = server { Reply.Plain(200) }
        client(s, token = "tk").download("/f", File(tmp.root, "x"))
        assertEquals("Bearer tk", s.requests.single().header("authorization"))
    }

    @Test
    fun aDownloadThatIsNotA200LeavesTheTargetAlone() {
        for (status in listOf(401, 403, 404, 500)) {
            val s = server { Reply.Plain(status, bytes("{\"error\":\"nope\"}")) }
            val target = File(tmp.root, "t-$status.bin")
            val r = client(s).download("/f", target)
            assertEquals(status, r.status)
            assertEquals("{\"error\":\"nope\"}", r.text)
            assertFalse(target.exists())
        }
    }

    @Test
    fun aNon200DoesNotTouchAnExistingTarget() {
        val s = server { Reply.Plain(404, bytes("{}")) }
        val target = File(tmp.root, "keep.bin").also { it.writeText("old") }
        client(s).download("/f", target)
        assertEquals("old", target.readText())
    }

    @Test
    fun aFailedDownloadLeavesNothingBehind() {
        val dir = tmp.newFolder("dl")
        for (reply in listOf<Reply>(
            Reply.Truncated(100, bytes("short")),
            Reply.TruncatedChunked(bytes("part")),
            Reply.Reset,
        )) {
            val s = server { reply }
            val target = File(dir, "fail.bin")
            try {
                client(s).download("/f", target)
                fail("expected an IOException")
            } catch (e: IOException) {
                // good
            }
            assertFalse("a partial target is left", target.exists())
            assertEquals("a temporary file is left: ${dir.list()?.toList()}", 0, dir.list()?.size ?: 0)
        }
    }

    @Test
    fun aFailedDownloadKeepsAnExistingTarget() {
        val s = server { Reply.Truncated(100, bytes("short")) }
        val target = File(tmp.root, "keep2.bin").also { it.writeText("old content") }
        try {
            client(s).download("/f", target)
            fail("expected an IOException")
        } catch (e: IOException) {
            // good
        }
        assertEquals("old content", target.readText())
        assertEquals(listOf("keep2.bin"), tmp.root.list()!!.filter { it.startsWith("keep2") })
    }

    @Test
    fun aSuccessfulDownloadReplacesAnExistingTarget() {
        val s = server { Reply.Plain(200, bytes("new")) }
        val target = File(tmp.root, "replace.bin").also { it.writeText("old content that is longer") }
        client(s).download("/f", target)
        assertEquals("new", target.readText())
    }

    @Test
    fun downloadTimesOutLikeGet() {
        val s = server { Reply.Hang }
        try {
            client(s, readTimeoutMs = 300).download("/f", File(tmp.root, "to.bin"))
            fail("expected a SocketTimeoutException")
        } catch (e: SocketTimeoutException) {
            assertFalse(File(tmp.root, "to.bin").exists())
        }
    }
}
