package dev.perch.shell.wifi

import java.io.File
import org.json.JSONObject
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

/**
 * `SyncEngine` (`wifi/SyncEngine.kt`): makes the phone hold a session the
 * server published, then restarts into it.
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM):
 * - `data class SyncResult(val ok: Boolean, val downloaded: Int, val message:
 *   String?)`: [downloaded] is how many distinct files were fetched; [message]
 *   is null on success and says what went wrong otherwise;
 * - `class SyncEngine(store: ProjectStore, http: PerchHttp, server: String,
 *   shellVersionName: String, restart: () -> Unit)` ([http] already carries the server address and the
 *   token; [server] is the name shown in the recents) with
 *   `fun sync(manifest: SessionManifest): SyncResult`, blocking, never
 *   throwing for a network, HTTP or integrity problem (those are `ok = false`):
 *   0. a NEW manifest (not the already-current same one, which stays a no-op)
 *      is refused unless `isShellCompatible(manifest.shellKey, shellVersionName)`:
 *      `SyncResult(false, 0, incompatibleShellMessage(...))`, nothing fetched, no
 *      `restart`, `current` and the stored projects untouched, and a `DeviceStatus`
 *      `error` (projectId, rev, that message) posted. A null shellKey is refused
 *      too (the message of an unknown key);
 *   1. a `DeviceStatus` `syncing` (this manifest's projectId and rev) is
 *      posted to `POST /v1/status` first, whenever files must be fetched; a
 *      failing status post never fails the sync;
 *   2. every distinct SHA-256 of the manifest (kernel and assets) that is not
 *      in the store's cache is fetched with `GET /v1/files/<sha256>` (so a
 *      file used twice is fetched once, and nothing cached is fetched at all)
 *      through `PerchHttp.download` into a temporary file under the store's
 *      root, then `ProjectStore.addToCache` (which verifies the hash). A
 *      status other than 200, a network failure, a hash mismatch or a size
 *      that is not the manifest's is a failure: the file is not kept;
 *      Each download is limited to the size the manifest declares for that file
 *      (`PerchHttp.download(path, target, maxBytes = declared size)`): a server
 *      sending more fails the sync as soon as it passes it, with a message
 *      containing `larger than` and the declared size, nothing cached or kept;
 *   3. on success: `materialize(manifest)`, `touch(projectId, projectName,
 *      server)`, `setCurrent(projectId)`, then `restart()`, in that order, and
 *      the result is `ok` with the number of files fetched. A NEW revision
 *      always restarts, even when nothing had to be downloaded (the shell has
 *      to boot the new manifest); the SAME manifest again (the project is
 *      already current and its stored manifest equals this one) does not:
 *      nothing is fetched, nothing is rebuilt, `restart` is not called, the
 *      result is `SyncResult(true, 0, null)`. If another project became current
 *      in the meantime, the same manifest is synced (and restarted) again;
 *   4. on failure: a `DeviceStatus` `error` (projectId, rev, a message) is
 *      posted (best effort), `restart` is NOT called, and `current` and the
 *      stored projects are as they were.
 */
private const val TOKEN = "tok-secret-7f3a"

class SyncEngineTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var store: ProjectStore
    private var now = 10_000L
    private val servers = mutableListOf<FakeHttpServer>()
    private var restarts = 0

    @Before
    fun setUp() {
        store = ProjectStore(File(tmp.root, "perch")) { now }
    }

    @After
    fun tearDown() {
        servers.forEach { it.close() }
    }

    /** What the fake server serves: sha256 -> bytes, plus knobs. */
    private class Hub(val files: MutableMap<String, ByteArray> = mutableMapOf()) {
        var statusReply: Reply = Reply.Plain(204, contentLength = false)
        val overrides = mutableMapOf<String, Reply>()
        var chunked = false
        var requireToken: String? = TOKEN
    }

    private fun serve(hub: Hub): Pair<FakeHttpServer, PerchHttp> {
        val server = FakeHttpServer { req ->
            val wanted = hub.requireToken
            if (wanted != null && req.header("authorization") != "Bearer $wanted") {
                return@FakeHttpServer Reply.Plain(
                    401, "{\"error\":\"unauthorized\"}".toByteArray(), reason = "Unauthorized",
                )
            }
            when {
                req.method == "POST" && req.path == "/v1/status" -> hub.statusReply
                req.method == "GET" && req.path.startsWith("/v1/files/") -> {
                    val sha = req.path.removePrefix("/v1/files/")
                    hub.overrides[sha]
                        ?: hub.files[sha]?.let { bytes ->
                            if (hub.chunked) Reply.Chunked(200, bytes.toList().chunked(1000).map { it.toByteArray() })
                            else Reply.Plain(200, bytes)
                        }
                        ?: Reply.Plain(404, "{\"error\":\"not_found\"}".toByteArray(), reason = "Not Found")
                }
                else -> Reply.Plain(404, reason = "Not Found")
            }
        }
        servers.add(server)
        return server to PerchHttp("127.0.0.1", server.port, TOKEN, connectTimeoutMs = 2_000, readTimeoutMs = 5_000)
    }

    private val shellVersion = "3.50.0-perch-371f77202a73-t49e1d99b"

    private fun engine(http: PerchHttp, restart: () -> Unit = { restarts++ }) =
        SyncEngine(store, http, "dev-laptop", shellVersion, restart)

    private fun engineOn(http: PerchHttp, shell: String) =
        SyncEngine(store, http, "dev-laptop", shell) { restarts++ }

    private class Project(
        val id: String,
        val kernel: String,
        val assets: Map<String, String>,
        val rev: Long = 1,
        val name: String = "hello_app",
        val shellKey: String? = "49e1d99b",
    ) {
        fun manifest() = SessionManifest(
            rev = rev, projectId = id, projectName = name, engineRev = "371f77202a73",
            shellKey = shellKey,
            kernel = FileDigest(sha256Hex(kernel), kernel.toByteArray().size.toLong()),
            assets = assets.toSortedMap().map { (p, t) ->
                AssetEntry(p, sha256Hex(t), t.toByteArray().size.toLong())
            },
        )

        fun blobs(): Map<String, ByteArray> =
            (listOf(kernel) + assets.values).associate { sha256Hex(it) to it.toByteArray() }
    }

    private val hello = Project(
        "hello1", "kernel-v1",
        mapOf("AssetManifest.bin" to "am", "fonts/a.ttf" to "font", "images/logo.png" to "png"),
    )

    private fun hubFor(vararg projects: Project): Hub =
        Hub().also { hub -> projects.forEach { hub.files.putAll(it.blobs()) } }

    private fun fileGets(server: FakeHttpServer) =
        server.requests.filter { it.method == "GET" && it.path.startsWith("/v1/files/") }

    private fun statusPosts(server: FakeHttpServer): List<DeviceStatus> =
        server.requests.filter { it.method == "POST" && it.path == "/v1/status" }
            .map { DeviceStatus.fromJson(it.bodyText) }

    // -- the shell the project needs -----------------------------------------

    @Test
    fun aManifestForAnotherShellIsRefusedWithoutFetchingOrRestarting() {
        val other = Project("hello1", "kernel-v1", hello.assets, shellKey = "deadbeef")
        val (server, http) = serve(hubFor(other))
        val result = engine(http).sync(other.manifest())
        val message = incompatibleShellMessage("deadbeef", shellVersion)!!
        assertEquals(SyncResult(false, 0, message), result)
        assertTrue(message.contains("different Perch shell"))
        assertEquals(0, fileGets(server).size)
        assertEquals(0, restarts)
        assertNull(store.current())
        assertNull(store.manifest("hello1"))
        assertEquals(emptyList<Recent>(), store.recents())
    }

    @Test
    fun theRefusalIsReportedToTheServer() {
        val other = Project("hello1", "kernel-v1", hello.assets, rev = 4, shellKey = "deadbeef")
        val (server, http) = serve(hubFor(other))
        engine(http).sync(other.manifest())
        val posts = statusPosts(server)
        assertEquals(1, posts.size)
        assertEquals(DeviceState.ERROR, posts[0].state)
        assertEquals("hello1", posts[0].projectId)
        assertEquals(4, posts[0].rev)
        assertEquals(incompatibleShellMessage("deadbeef", shellVersion), posts[0].message)
    }

    @Test
    fun aManifestWithNoShellKeyIsRefusedAsUnknown() {
        val unknown = Project("hello1", "kernel-v1", hello.assets, shellKey = null)
        val (server, http) = serve(hubFor(unknown))
        val result = engine(http).sync(unknown.manifest())
        assertFalse(result.ok)
        assertEquals(0, result.downloaded)
        assertTrue(result.message!!, result.message!!.contains("Rebuild this project from your laptop"))
        assertEquals(0, fileGets(server).size)
        assertEquals(0, restarts)
        assertNull(store.current())
    }

    @Test
    fun aRefusedNewRevisionLeavesTheCurrentProjectAlone() {
        val (_, http) = serve(hubFor(hello))
        assertTrue(engine(http).sync(hello.manifest()).ok)
        val before = store.manifest("hello1")
        val rev2 = Project("hello1", "kernel-v2", hello.assets, rev = 2, shellKey = "deadbeef")
        val (_, http2) = serve(hubFor(rev2))
        val result = engine(http2).sync(rev2.manifest())
        assertFalse(result.ok)
        assertEquals(1, restarts)
        assertEquals("hello1", store.current())
        assertEquals(before, store.manifest("hello1"))
        assertEquals("kernel-v1", store.kernelFile("hello1").readText())
    }

    @Test
    fun theSameManifestAgainStaysANoOpEvenIfTheShellChanged() {
        val (server, http) = serve(hubFor(hello))
        assertTrue(engine(http).sync(hello.manifest()).ok)
        val again = engineOn(http, "3.50.0-perch-371f77202a73-t00000000").sync(hello.manifest())
        assertEquals(SyncResult(true, 0, null), again)
        assertEquals(1, restarts)
        assertEquals(1, statusPosts(server).size)
    }

    @Test
    fun aMatchingKeyOnAnotherEngineVersionNameStillSyncs() {
        val (_, http) = serve(hubFor(hello))
        val result = engineOn(http, "3.10.6-perch-cdbeda788a29-t49e1d99b").sync(hello.manifest())
        assertTrue(result.message, result.ok)
        assertEquals(1, restarts)
    }

    @Test
    fun theKindMustMatchTooAndAProjectShellTakesProjectManifests() {
        val (server, http) = serve(hubFor(hello))
        val projectShell = "3.50.0-perch-371f77202a73-p49e1d99b"
        val asProject = hello.manifest().copy(shellKind = ShellKind.PROJECT)
        assertFalse(engine(http).sync(asProject).ok)
        assertFalse(engineOn(http, projectShell).sync(hello.manifest()).ok)
        assertEquals(0, fileGets(server).size)
        assertTrue(engineOn(http, projectShell).sync(asProject).ok)
        assertEquals(1, restarts)
    }

    // -- a fresh sync ------------------------------------------------------

    @Test
    fun aFreshSyncFetchesEverythingOnceAndRestarts() {
        val (server, http) = serve(hubFor(hello))
        val result = engine(http).sync(hello.manifest())
        assertEquals(SyncResult(true, 4, null), result)
        assertEquals(4, fileGets(server).size)
        assertEquals(
            hello.manifest().let { listOf(it.kernel.sha256) + it.assets.map { a -> a.sha256 } }.toSet(),
            fileGets(server).map { it.path.removePrefix("/v1/files/") }.toSet(),
        )
        assertEquals(1, restarts)
    }

    @Test
    fun theProjectIsBuiltAndCurrent() {
        val (_, http) = serve(hubFor(hello))
        engine(http).sync(hello.manifest())
        assertEquals("hello1", store.current())
        assertEquals("kernel-v1", store.kernelFile("hello1").readText())
        assertEquals(
            "font",
            File(store.assetsRoot("hello1"), "assets/flutter_assets/fonts/a.ttf").readText(),
        )
        assertEquals(hello.manifest(), store.manifest("hello1"))
    }

    @Test
    fun theRecentsGetTheProjectNameServerAndTime() {
        val (_, http) = serve(hubFor(hello))
        now = 12_345
        engine(http).sync(hello.manifest())
        assertEquals(listOf(Recent("hello1", "hello_app", "dev-laptop", 12_345)), store.recents())
    }

    @Test
    fun restartComesAfterTheProjectIsCurrent() {
        val (_, http) = serve(hubFor(hello))
        var seenCurrent: String? = "unset"
        var kernelThere = false
        engine(http) {
            seenCurrent = store.current()
            kernelThere = store.kernelFile("hello1").isFile
            restarts++
        }.sync(hello.manifest())
        assertEquals("hello1", seenCurrent)
        assertTrue(kernelThere)
        assertEquals(1, restarts)
    }

    @Test
    fun theTokenIsSentOnEveryRequest() {
        val (server, http) = serve(hubFor(hello))
        engine(http).sync(hello.manifest())
        assertTrue(server.requests.isNotEmpty())
        for (request in server.requests) {
            assertEquals("Bearer $TOKEN", request.header("authorization"))
        }
    }

    @Test
    fun chunkedDownloadsWork() {
        val hub = hubFor(hello).also { it.chunked = true }
        val (_, http) = serve(hub)
        assertTrue(engine(http).sync(hello.manifest()).ok)
        assertEquals("kernel-v1", store.kernelFile("hello1").readText())
    }

    @Test
    fun aLargeKernel() {
        val big = "k".repeat(3 * 1024 * 1024)
        val project = Project("big1", big, mapOf("a" to "x"))
        val (_, http) = serve(hubFor(project))
        assertTrue(engine(http).sync(project.manifest()).ok)
        assertEquals(big.length.toLong(), store.kernelFile("big1").length())
    }

    @Test
    fun anEmptyAssetIsFetchedToo() {
        val project = Project("empty1", "k", mapOf("empty.txt" to ""))
        val (server, http) = serve(hubFor(project))
        assertTrue(engine(http).sync(project.manifest()).ok)
        assertEquals(2, fileGets(server).size)
        assertEquals(0L, File(store.assetsRoot("empty1"), "assets/flutter_assets/empty.txt").length())
    }

    @Test
    fun aFileUsedTwiceIsFetchedOnce() {
        val project = Project("dup1", "k", mapOf("a" to "same", "b" to "same", "c" to "other"))
        val (server, http) = serve(hubFor(project))
        val result = engine(http).sync(project.manifest())
        assertEquals(3, result.downloaded)
        assertEquals(3, fileGets(server).size)
        assertEquals("same", File(store.assetsRoot("dup1"), "assets/flutter_assets/b").readText())
    }

    // -- statuses ----------------------------------------------------------

    @Test
    fun syncingIsPostedBeforeTheFirstDownload() {
        val (server, http) = serve(hubFor(hello))
        engine(http).sync(hello.manifest())
        val first = server.requests.first()
        assertEquals("POST", first.method)
        assertEquals("/v1/status", first.path)
        val status = DeviceStatus.fromJson(first.bodyText)
        assertEquals(DeviceState.SYNCING, status.state)
        assertEquals("hello1", status.projectId)
        assertEquals(1, status.rev)
    }

    @Test
    fun theStatusIsAValidMessage() {
        val (server, http) = serve(hubFor(hello))
        engine(http).sync(hello.manifest())
        for (request in server.requests.filter { it.path == "/v1/status" }) {
            assertEquals("application/json", request.header("content-type")?.substringBefore(';')?.trim())
            assertEquals(1, JSONObject(request.bodyText).getInt("protocolVersion"))
        }
    }

    @Test
    fun aFailingStatusPostDoesNotFailTheSync() {
        val hub = hubFor(hello).also {
            it.statusReply = Reply.Plain(500, reason = "Internal Server Error")
        }
        val (_, http) = serve(hub)
        assertTrue(engine(http).sync(hello.manifest()).ok)
        assertEquals(1, restarts)
    }

    @Test
    fun aStatusPostThatIsResetDoesNotFailTheSync() {
        val hub = hubFor(hello).also { it.statusReply = Reply.Reset }
        val (_, http) = serve(hub)
        assertTrue(engine(http).sync(hello.manifest()).ok)
    }

    // -- the second time ---------------------------------------------------

    @Test
    fun aSecondSyncOfTheSameManifestDownloadsNothing() {
        val (server, http) = serve(hubFor(hello))
        engine(http).sync(hello.manifest())
        val before = fileGets(server).size
        val again = engine(http).sync(hello.manifest())
        assertTrue(again.ok)
        assertEquals(0, again.downloaded)
        assertEquals(before, fileGets(server).size)
        assertEquals("hello1", store.current())
        assertEquals("kernel-v1", store.kernelFile("hello1").readText())
        assertEquals("the same rev twice does not restart", 1, restarts)
    }

    @Test
    fun aNewRevWithNothingToDownloadStillRestarts() {
        val sameContent = Project("hello1", "kernel-v1", hello.assets, rev = 2)
        val (server, http) = serve(hubFor(hello))
        engine(http).sync(hello.manifest())
        val before = fileGets(server).size
        val result = engine(http).sync(sameContent.manifest())
        assertEquals(SyncResult(true, 0, null), result)
        assertEquals(before, fileGets(server).size)
        assertEquals(2, restarts)
        assertEquals(2, store.manifest("hello1")!!.rev)
    }

    @Test
    fun theSameRevIsSyncedAgainWhenAnotherProjectBecameCurrent() {
        val other = Project("other1", "kernel-o", mapOf("x" to "x-bytes"))
        val (_, http) = serve(hubFor(hello, other))
        engine(http).sync(hello.manifest())
        engine(http).sync(other.manifest())
        assertEquals(2, restarts)
        assertEquals("other1", store.current())

        val again = engine(http).sync(hello.manifest())
        assertTrue(again.ok)
        assertEquals("hello1", store.current())
        assertEquals(3, restarts)
    }

    @Test
    fun anOlderRevisionIsSyncedLikeANewOne() {
        val newer = Project("hello1", "kernel-v2", mapOf("AssetManifest.bin" to "am"), rev = 5)
        val (_, http) = serve(hubFor(hello, newer))
        engine(http).sync(newer.manifest())
        // The server restarted and starts counting again: a lower revision.
        engine(http).sync(hello.manifest())
        assertEquals(1, store.manifest("hello1")!!.rev)
        assertEquals(2, restarts)
    }

    @Test
    fun aNewRevisionFetchesOnlyWhatChanged() {
        val next = Project(
            "hello1", "kernel-v2",
            mapOf("AssetManifest.bin" to "am", "fonts/a.ttf" to "font", "images/logo.png" to "png2"),
            rev = 2,
        )
        val (server, http) = serve(hubFor(hello, next))
        engine(http).sync(hello.manifest())
        val before = fileGets(server).size
        val result = engine(http).sync(next.manifest())
        assertEquals(SyncResult(true, 2, null), result)
        assertEquals(before + 2, fileGets(server).size)
        assertEquals("kernel-v2", store.kernelFile("hello1").readText())
        assertEquals(
            "png2",
            File(store.assetsRoot("hello1"), "assets/flutter_assets/images/logo.png").readText(),
        )
        assertEquals(2, store.manifest("hello1")!!.rev)
        assertEquals(2, restarts)
    }

    @Test
    fun anAssetTheNewRevisionDropsIsGone() {
        val next = Project("hello1", "kernel-v1", mapOf("AssetManifest.bin" to "am"), rev = 2)
        val (_, http) = serve(hubFor(hello, next))
        engine(http).sync(hello.manifest())
        engine(http).sync(next.manifest())
        assertFalse(File(store.assetsRoot("hello1"), "assets/flutter_assets/fonts/a.ttf").exists())
    }

    @Test
    fun whatIsAlreadyCachedIsNotFetched() {
        val (server, http) = serve(hubFor(hello))
        val manifest = hello.manifest()
        for (text in listOf("kernel-v1", "am")) {
            val source = File(tmp.root, "pre-$text").also { it.writeText(text) }
            store.addToCache(sha256Hex(text), source)
        }
        val result = engine(http).sync(manifest)
        assertEquals(2, result.downloaded)
        assertEquals(2, fileGets(server).size)
    }

    // -- failures ----------------------------------------------------------

    private fun cacheNames(): List<String> =
        File(store.root, "cache").list()?.sorted() ?: emptyList()

    private fun assertNoTemporaryFiles() {
        // The cache only ever holds complete, correctly named blobs, and no
        // temporary download is left anywhere under the root.
        for (name in cacheNames()) {
            assertEquals(name, sha256Hex(store.cachePath(name).readBytes()))
        }
        val strays = store.root.walkTopDown().filter { it.isFile }
            .map { it.relativeTo(store.root).path.replace('\\', '/') }
            .filter { !it.startsWith("cache/") && !it.startsWith("projects/") && it != "current" && it != "recents.json" }
            .toList()
        assertEquals("stray files: $strays", emptyList<String>(), strays)
    }

    @Test
    fun aHashMismatchIsAnErrorAndNothingIsKept() {
        val hub = hubFor(hello)
        val badSha = sha256Hex("font")
        hub.files[badSha] = "corrupted".toByteArray()
        val (server, http) = serve(hub)
        val result = engine(http).sync(hello.manifest())
        assertFalse(result.ok)
        assertNotNull(result.message)
        assertFalse(store.isCached(badSha))
        assertEquals(0, restarts)
        assertNull(store.current())
        assertFalse(store.projectDir("hello1").exists())
        assertNoTemporaryFiles()
        val last = statusPosts(server).last()
        assertEquals(DeviceState.ERROR, last.state)
        assertEquals("hello1", last.projectId)
        assertEquals(1, last.rev)
        assertTrue(!last.message.isNullOrBlank())
    }

    @Test
    fun aDeclaredSizeThatIsNotTheFilesIsAnError() {
        val m = hello.manifest()
        val lying = m.copy(kernel = m.kernel.copy(size = 5))
        val (_, http) = serve(hubFor(hello))
        val result = engine(http).sync(lying)
        assertFalse(result.ok)
        assertEquals(0, restarts)
        assertNull(store.current())
    }

    private fun assertOversizedIsRefused(declared: Long, reply: Reply, shaOf: (SessionManifest) -> String) {
        val m = hello.manifest()
        val sha = shaOf(m)
        val hub = hubFor(hello).also { it.overrides[sha] = reply }
        val (server, http) = serve(hub)
        val result = engine(http).sync(m)
        assertFalse(result.ok)
        val message = result.message!!
        assertTrue(message, message.contains("larger than"))
        assertTrue(message, message.contains(declared.toString()))
        assertEquals(0, restarts)
        assertNull(store.current())
        assertFalse(store.isCached(sha))
        assertNoTemporaryFiles()
        assertEquals(DeviceState.ERROR, statusPosts(server).last().state)
    }

    @Test
    fun aKernelLongerThanDeclaredIsRefusedWhateverTheFraming() {
        val m = hello.manifest()
        val size = m.kernel.size
        val big = ByteArray(1_000_000) { 9 }
        assertOversizedIsRefused(size, Reply.Plain(200, big)) { it.kernel.sha256 }
        tearDownStore()
        assertOversizedIsRefused(size, Reply.Chunked(200, big.toList().chunked(1000).map { it.toByteArray() })) {
            it.kernel.sha256
        }
        tearDownStore()
        assertOversizedIsRefused(size, Reply.UntilClose(200, big)) { it.kernel.sha256 }
    }

    @Test
    fun anAssetLongerThanDeclaredIsRefused() {
        val m = hello.manifest()
        val asset = m.assets.first { it.path == "fonts/a.ttf" }
        assertOversizedIsRefused(asset.size, Reply.Plain(200, ByteArray(100_000) { 1 })) { asset.sha256 }
    }

    @Test
    fun aFileOfExactlyTheDeclaredSizeStillSyncs() {
        val (_, http) = serve(hubFor(hello))
        assertTrue(engine(http).sync(hello.manifest()).ok)
    }

    private fun tearDownStore() {
        store.root.deleteRecursively()
        restarts = 0
        store = ProjectStore(File(tmp.root, "perch")) { now }
    }

    @Test
    fun aMissingFileOnTheServerIsAnError() {
        val hub = hubFor(hello).also { it.files.remove(sha256Hex("png")) }
        val (server, http) = serve(hub)
        val result = engine(http).sync(hello.manifest())
        assertFalse(result.ok)
        assertTrue(result.message!!.contains("404"))
        assertEquals(0, restarts)
        assertEquals(DeviceState.ERROR, statusPosts(server).last().state)
        assertNoTemporaryFiles()
    }

    @Test
    fun anUnauthorizedServerIsAnError() {
        val hub = hubFor(hello).also { it.requireToken = "another-token" }
        val (_, http) = serve(hub)
        val result = engine(http).sync(hello.manifest())
        assertFalse(result.ok)
        assertTrue(result.message!!.contains("401"))
        assertEquals(0, restarts)
    }

    @Test
    fun aConnectionThatResetsIsAnError() {
        val hub = hubFor(hello)
        hub.overrides[sha256Hex("font")] = Reply.Reset
        val (server, http) = serve(hub)
        val result = engine(http).sync(hello.manifest())
        assertFalse(result.ok)
        assertEquals(0, restarts)
        assertNull(store.current())
        assertNoTemporaryFiles()
        assertEquals(DeviceState.ERROR, statusPosts(server).last().state)
    }

    @Test
    fun aTruncatedDownloadIsAnError() {
        val hub = hubFor(hello)
        hub.overrides[sha256Hex("kernel-v1")] = Reply.Truncated(100, "short".toByteArray())
        val (_, http) = serve(hub)
        assertFalse(engine(http).sync(hello.manifest()).ok)
        assertNoTemporaryFiles()
    }

    @Test
    fun noServerAtAll() {
        val http = PerchHttp("127.0.0.1", closedPort(), TOKEN, connectTimeoutMs = 1_000, readTimeoutMs = 1_000)
        val result = engine(http).sync(hello.manifest())
        assertFalse(result.ok)
        assertEquals(0, restarts)
        assertNull(store.current())
    }

    @Test
    fun aFailedSyncKeepsThePreviousProjectCurrent() {
        val other = Project("other1", "kernel-o", mapOf("x" to "x-bytes"))
        val hub = hubFor(hello, other)
        val (_, http) = serve(hub)
        assertTrue(engine(http).sync(hello.manifest()).ok)
        restarts = 0

        hub.files[sha256Hex("x-bytes")] = "corrupted".toByteArray()
        assertFalse(engine(http).sync(other.manifest()).ok)
        assertEquals("hello1", store.current())
        assertEquals(0, restarts)
        assertEquals(hello.manifest(), store.manifest("hello1"))
        assertFalse(store.projectDir("other1").exists())
    }

    @Test
    fun aFailedNewRevisionKeepsTheOldOneIntact() {
        val next = Project("hello1", "kernel-v2", mapOf("AssetManifest.bin" to "am-new"), rev = 2)
        val hub = hubFor(hello, next)
        val (_, http) = serve(hub)
        engine(http).sync(hello.manifest())
        hub.files[sha256Hex("am-new")] = "corrupted".toByteArray()
        assertFalse(engine(http).sync(next.manifest()).ok)
        assertEquals(1, store.manifest("hello1")!!.rev)
        assertEquals("kernel-v1", store.kernelFile("hello1").readText())
        assertEquals("hello1", store.current())
    }

    @Test
    fun aSyncThatFailedCanBeRetriedAndCompletes() {
        val hub = hubFor(hello)
        val good = hub.files.getValue(sha256Hex("font"))
        hub.files[sha256Hex("font")] = "corrupted".toByteArray()
        val (_, http) = serve(hub)
        assertFalse(engine(http).sync(hello.manifest()).ok)
        hub.files[sha256Hex("font")] = good
        val retry = engine(http).sync(hello.manifest())
        assertTrue(retry.ok)
        assertEquals(1, restarts)
        // Only what the first attempt did not cache is fetched again.
        assertTrue(retry.downloaded in 1..4)
        assertEquals("hello1", store.current())
    }

    @Test
    fun theErrorMessageNeverContainsTheToken() {
        val hub = hubFor(hello).also { it.requireToken = "another" }
        val (server, http) = serve(hub)
        val result = engine(http).sync(hello.manifest())
        assertFalse(result.message!!.contains(TOKEN))
        for (status in statusPosts(server)) {
            assertFalse((status.message ?: "").contains(TOKEN))
        }
    }
}
