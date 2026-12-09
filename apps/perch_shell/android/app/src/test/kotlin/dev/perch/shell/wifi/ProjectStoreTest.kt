package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * `ProjectStore` (`wifi/ProjectStore.kt`): what the shell keeps of the
 * projects it synced, under one root (in the app: `filesDir/perch`).
 *
 * Layout (the shell's AssetOverlay serves `<root>/projects/<id>/res`):
 * ```
 * <root>/cache/<sha256>                          content-addressed blobs
 * <root>/projects/<id>/kernel_blob.bin
 * <root>/projects/<id>/res/assets/flutter_assets/<path>
 * <root>/projects/<id>/manifest.json             the manifest, as toJson()
 * <root>/current                                 the id of the current project
 * <root>/recents.json                            [{id, name, server, lastUsed}]
 * ```
 * Pinned API (package dev.perch.shell.wifi, pure JVM; no Android types):
 * - `class IntegrityException(message: String) : IOException(message)`;
 *   `class MissingFileException(val sha256: String) : IOException(...)`;
 * - `data class Recent(val id: String, val name: String, val server: String,
 *   val lastUsed: Long)`;
 * - `class ProjectStore(val root: File, clock: () -> Long =
 *   System::currentTimeMillis)` with
 *   - `fun cachePath(sha256: String): File` (`<root>/cache/<sha256>`;
 *     `IllegalArgumentException` unless a lower-case SHA-256);
 *   - `fun isCached(sha256: String): Boolean`;
 *   - `fun addToCache(sha256: String, source: File)`: hashes [source]; equal:
 *     moved into the cache (an atomic rename, directories created, a blob that
 *     is already there is kept); different: `IntegrityException`, [source] is
 *     deleted and nothing is cached. [source] is gone afterwards either way;
 *   - `fun projectDir(id: String): File`, `fun kernelFile(id: String): File`,
 *     `fun assetsRoot(id: String): File` (`<project>/res`),
 *     `fun manifest(id: String): SessionManifest?` (null when there is none or
 *     it is unreadable); all refuse an unsafe id (`isSafeProjectId`) with
 *     `IllegalArgumentException`;
 *   - `fun materialize(manifest: SessionManifest)`: builds the project from
 *     the cache (copies or hard links), re-hashing every blob it uses and
 *     checking the declared size: a blob missing from the cache is a
 *     `MissingFileException`, one whose content no longer matches an
 *     `IntegrityException` (and is removed from the cache). The project is
 *     built beside the old one and swapped in, so a failure leaves the old
 *     project exactly as it was and no half-built directory in `projects/`;
 *     the assets of the previous version are gone after a success. The cache is
 *     not changed. An unsafe project id or asset path:
 *     `IllegalArgumentException`;
 *   - `fun setCurrent(id: String)` (atomic: a temp file in the root, then a
 *     rename; the project must exist, else `IllegalArgumentException`),
 *     `fun current(): String?` (the id, or null for no pointer, an empty,
 *     garbled or unsafe one, or a project that is not (completely) there: a
 *     directory without its kernel), `fun clearCurrent()`,
 *     `fun currentFile(): File` (the pointer file, whose time stamp tells when
 *     it was last set);
 *   - `fun touch(id: String, name: String, server: String)`: records the
 *     project as used now (the clock); `fun recents(): List<Recent>`, newest
 *     `lastUsed` first (an unreadable `recents.json` is an empty list);
 *   - `fun forget(id: String)`: deletes that project's directory and its
 *     recents entry, clears `current` if it points at it, and nothing else
 *     (not the cache, not other projects); an unknown id is fine, an unsafe
 *     one `IllegalArgumentException` and nothing is deleted.
 */
class ProjectStoreTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var root: File
    private var now = 1_000L
    private lateinit var store: ProjectStore

    @Before
    fun setUp() {
        root = File(tmp.root, "perch")
        store = ProjectStore(root) { now }
    }

    // -- helpers -----------------------------------------------------------

    private fun blob(text: String): Pair<String, ByteArray> =
        sha256Hex(text) to text.toByteArray()

    /** Puts [text] in the cache and returns its hash. */
    private fun cache(text: String): String {
        val sha = sha256Hex(text)
        val source = File(tmp.root, "src-${System.nanoTime()}")
        source.writeText(text)
        store.addToCache(sha, source)
        return sha
    }

    private fun manifest(
        id: String = "proj1",
        rev: Long = 1,
        kernel: String = "kernel-v1",
        assets: Map<String, String> = mapOf(
            "AssetManifest.bin" to "manifest-bytes",
            "fonts/a.ttf" to "font-bytes",
            "images/deep/logo.png" to "png-bytes",
        ),
        name: String = "hello_app",
    ): SessionManifest = SessionManifest(
        rev = rev,
        projectId = id,
        projectName = name,
        engineRev = "371f77202a73",
        kernel = FileDigest(sha256Hex(kernel), kernel.toByteArray().size.toLong()),
        assets = assets.toSortedMap().map { (path, text) ->
            AssetEntry(path, sha256Hex(text), text.toByteArray().size.toLong())
        },
    )

    /** Caches everything [m] needs, from the texts it was built from. */
    private fun cacheAll(
        kernel: String = "kernel-v1",
        assets: Map<String, String> = mapOf(
            "AssetManifest.bin" to "manifest-bytes",
            "fonts/a.ttf" to "font-bytes",
            "images/deep/logo.png" to "png-bytes",
        ),
    ) {
        cache(kernel)
        assets.values.forEach { cache(it) }
    }

    private fun built(id: String = "proj1", rev: Long = 1): SessionManifest {
        cacheAll()
        return manifest(id = id, rev = rev).also { store.materialize(it) }
    }

    private fun filesUnder(dir: File): List<String> =
        dir.walkTopDown().filter { it.isFile }
            .map { it.relativeTo(dir).path.replace('\\', '/') }.sorted().toList()

    // -- the cache ---------------------------------------------------------

    @Test
    fun theCacheLivesUnderCacheBySha() {
        val sha = sha256Hex("x")
        assertEquals(File(root, "cache/$sha"), store.cachePath(sha))
        assertFalse(store.isCached(sha))
    }

    @Test
    fun cachePathRefusesWhatIsNotAHash() {
        for (bad in listOf("", "abc", "../x", sha256Hex("x").uppercase(), "${sha256Hex("x")}0")) {
            try {
                store.cachePath(bad)
                fail("expected an IllegalArgumentException for \"$bad\"")
            } catch (e: IllegalArgumentException) {
                // good
            }
        }
    }

    @Test
    fun addToCacheMovesTheFileIn() {
        val source = File(tmp.root, "dl.tmp").also { it.writeText("hello") }
        store.addToCache(sha256Hex("hello"), source)
        assertTrue(store.isCached(sha256Hex("hello")))
        assertEquals("hello", store.cachePath(sha256Hex("hello")).readText())
        assertFalse(source.exists())
    }

    @Test
    fun addToCacheCreatesTheDirectories() {
        assertFalse(root.exists())
        cache("x")
        assertTrue(File(root, "cache").isDirectory)
    }

    @Test
    fun addToCacheOfAnEmptyFile() {
        val sha = cache("")
        assertEquals(0L, store.cachePath(sha).length())
    }

    @Test
    fun addingABlobTwiceKeepsIt() {
        val sha = cache("same")
        val again = File(tmp.root, "again").also { it.writeText("same") }
        store.addToCache(sha, again)
        assertEquals("same", store.cachePath(sha).readText())
        assertFalse(again.exists())
    }

    @Test
    fun aWrongHashIsRefusedAndNothingIsKept() {
        val source = File(tmp.root, "bad").also { it.writeText("not what was promised") }
        try {
            store.addToCache(sha256Hex("promised"), source)
            fail("expected an IntegrityException")
        } catch (e: IntegrityException) {
            // good
        }
        assertFalse(store.isCached(sha256Hex("promised")))
        assertFalse(source.exists())
        assertEquals(emptyList<String>(), File(root, "cache").list()?.toList() ?: emptyList<String>())
    }

    @Test
    fun anIntegrityExceptionIsAnIoException() {
        assertTrue(IOException::class.java.isAssignableFrom(IntegrityException::class.java))
        assertTrue(IOException::class.java.isAssignableFrom(MissingFileException::class.java))
    }

    // -- materialize -------------------------------------------------------

    @Test
    fun theProjectIsBuiltFromTheCache() {
        val m = built()
        val dir = store.projectDir("proj1")
        assertEquals(File(root, "projects/proj1"), dir)
        assertEquals("kernel-v1", File(dir, "kernel_blob.bin").readText())
        assertEquals("manifest-bytes", File(dir, "res/assets/flutter_assets/AssetManifest.bin").readText())
        assertEquals("font-bytes", File(dir, "res/assets/flutter_assets/fonts/a.ttf").readText())
        assertEquals("png-bytes", File(dir, "res/assets/flutter_assets/images/deep/logo.png").readText())
        assertEquals(File(dir, "kernel_blob.bin"), store.kernelFile("proj1"))
        assertEquals(File(dir, "res"), store.assetsRoot("proj1"))
        assertEquals(m, store.manifest("proj1"))
    }

    @Test
    fun theProjectHoldsOnlyWhatTheManifestNames() {
        built()
        assertEquals(
            listOf(
                "kernel_blob.bin",
                "manifest.json",
                "res/assets/flutter_assets/AssetManifest.bin",
                "res/assets/flutter_assets/fonts/a.ttf",
                "res/assets/flutter_assets/images/deep/logo.png",
            ),
            filesUnder(store.projectDir("proj1")),
        )
    }

    @Test
    fun manifestJsonIsTheManifest() {
        val m = built()
        val text = File(store.projectDir("proj1"), "manifest.json").readText()
        assertTrue(jsonEquals(org.json.JSONObject(text), m.toJson()))
    }

    @Test
    fun materializeLeavesTheCacheAlone() {
        built()
        val before = File(root, "cache").list()!!.sorted()
        store.materialize(manifest())
        assertEquals(before, File(root, "cache").list()!!.sorted())
    }

    @Test
    fun anAssetNeedsNoOtherFileThanItsBlob() {
        // Two assets with one content share a blob.
        cache("dup")
        cache("k")
        val m = manifest(kernel = "k", assets = mapOf("a" to "dup", "b" to "dup"))
        store.materialize(m)
        val assets = File(store.projectDir("proj1"), "res/assets/flutter_assets")
        assertEquals("dup", File(assets, "a").readText())
        assertEquals("dup", File(assets, "b").readText())
    }

    @Test
    fun anEmptyAssetAndNoAssets() {
        cache("k")
        cache("")
        store.materialize(manifest(kernel = "k", assets = mapOf("empty" to "")))
        assertEquals(0L, File(store.projectDir("proj1"), "res/assets/flutter_assets/empty").length())

        store.materialize(manifest(kernel = "k", assets = emptyMap()))
        assertTrue(File(store.projectDir("proj1"), "kernel_blob.bin").isFile)
        assertEquals(
            emptyList<String>(),
            filesUnder(File(store.projectDir("proj1"), "res")),
        )
    }

    @Test
    fun aMissingBlobIsReportedAndBuildsNothing() {
        cache("kernel-v1")
        // none of the assets are cached
        try {
            store.materialize(manifest())
            fail("expected a MissingFileException")
        } catch (e: MissingFileException) {
            assertTrue(e.sha256 in manifest().assets.map { it.sha256 })
        }
        assertFalse(store.projectDir("proj1").exists())
        assertEquals(emptyList<String>(), File(root, "projects").list()?.toList() ?: emptyList<String>())
    }

    @Test
    fun aCorruptBlobIsCaughtAndRemoved() {
        cacheAll()
        val bad = sha256Hex("font-bytes")
        store.cachePath(bad).writeText("tampered")
        try {
            store.materialize(manifest())
            fail("expected an IntegrityException")
        } catch (e: IntegrityException) {
            // good
        }
        assertFalse(store.isCached(bad))
        assertFalse(store.projectDir("proj1").exists())
    }

    @Test
    fun aBlobOfTheWrongDeclaredSizeIsCaught() {
        cacheAll()
        val m = manifest()
        val lying = m.copy(kernel = m.kernel.copy(size = m.kernel.size + 1))
        try {
            store.materialize(lying)
            fail("expected an IntegrityException")
        } catch (e: IntegrityException) {
            // good
        }
        assertFalse(store.projectDir("proj1").exists())
    }

    @Test
    fun aFailedMaterializeKeepsTheOldProject() {
        val old = built()
        cache("kernel-v2")
        // the new revision's asset is not cached
        val next = manifest(rev = 2, kernel = "kernel-v2", assets = mapOf("AssetManifest.bin" to "other"))
        try {
            store.materialize(next)
            fail("expected a MissingFileException")
        } catch (e: MissingFileException) {
            // good
        }
        assertEquals(old, store.manifest("proj1"))
        assertEquals("kernel-v1", store.kernelFile("proj1").readText())
        assertEquals(1, File(root, "projects").list()!!.size)
    }

    @Test
    fun aNewRevisionReplacesTheProjectAndDropsOldAssets() {
        built()
        cache("kernel-v2")
        cache("new-asset")
        val next = manifest(
            rev = 2,
            kernel = "kernel-v2",
            assets = mapOf("AssetManifest.bin" to "manifest-bytes", "added.txt" to "new-asset"),
        )
        store.materialize(next)
        assertEquals("kernel-v2", store.kernelFile("proj1").readText())
        assertEquals(
            listOf(
                "kernel_blob.bin",
                "manifest.json",
                "res/assets/flutter_assets/AssetManifest.bin",
                "res/assets/flutter_assets/added.txt",
            ),
            filesUnder(store.projectDir("proj1")),
        )
        assertEquals(2, store.manifest("proj1")!!.rev)
    }

    @Test
    fun noTemporaryDirectoryStaysInProjects() {
        built()
        built(rev = 2)
        assertEquals(listOf("proj1"), File(root, "projects").list()!!.toList())
    }

    @Test
    fun twoProjectsAreSeparate() {
        built(id = "one")
        cacheAll(kernel = "kernel-two", assets = mapOf("x" to "x-bytes"))
        store.materialize(manifest(id = "two", kernel = "kernel-two", assets = mapOf("x" to "x-bytes")))
        assertEquals("kernel-v1", store.kernelFile("one").readText())
        assertEquals("kernel-two", store.kernelFile("two").readText())
    }

    @Test
    fun anUnsafeProjectIdOrAssetPathIsRefused() {
        cacheAll()
        for (id in listOf("../x", "a/b", "", "..")) {
            try {
                store.materialize(manifest(id = id))
                fail("expected an IllegalArgumentException for id \"$id\"")
            } catch (e: IllegalArgumentException) {
                // good
            }
        }
        for (path in listOf("../escape", "/abs", "a/../b")) {
            cache("p")
            try {
                store.materialize(manifest(assets = mapOf(path to "p")))
                fail("expected an IllegalArgumentException for path \"$path\"")
            } catch (e: IllegalArgumentException) {
                // good
            }
        }
        assertFalse(File(tmp.root, "escape").exists())
        assertFalse(File(root, "escape").exists())
    }

    @Test
    fun projectAccessorsRefuseAnUnsafeId() {
        for (id in listOf("..", "a/b", "../cache", "")) {
            for (call in listOf<(String) -> Any?>(
                store::projectDir, store::kernelFile, store::assetsRoot, store::manifest,
            )) {
                try {
                    call(id)
                    fail("expected an IllegalArgumentException for \"$id\"")
                } catch (e: IllegalArgumentException) {
                    // good
                }
            }
        }
    }

    @Test
    fun manifestIsNullWhenThereIsNoneOrItIsBroken() {
        assertNull(store.manifest("nothing"))
        built()
        File(store.projectDir("proj1"), "manifest.json").writeText("{not json")
        assertNull(store.manifest("proj1"))
    }

    // -- current -----------------------------------------------------------

    @Test
    fun currentIsNullAtFirst() {
        assertNull(store.current())
    }

    @Test
    fun setCurrentPointsAtAProject() {
        built()
        store.setCurrent("proj1")
        assertEquals("proj1", store.current())
        assertEquals(File(root, "current"), store.currentFile())
        assertEquals("proj1", store.currentFile().readText().trim())
    }

    @Test
    fun setCurrentLeavesNoTemporaryFile() {
        built()
        store.setCurrent("proj1")
        store.setCurrent("proj1")
        assertEquals(
            listOf("cache", "current", "projects"),
            root.list()!!.sorted(),
        )
    }

    @Test
    fun currentCanMove() {
        built(id = "a")
        cacheAll()
        store.materialize(manifest(id = "b"))
        store.setCurrent("a")
        store.setCurrent("b")
        assertEquals("b", store.current())
    }

    @Test
    fun setCurrentNeedsAnExistingProject() {
        try {
            store.setCurrent("ghost")
            fail("expected an IllegalArgumentException")
        } catch (e: IllegalArgumentException) {
            // good
        }
        assertNull(store.current())
    }

    @Test
    fun setCurrentRefusesAnUnsafeId() {
        for (id in listOf("..", "../x", "a/b", "")) {
            try {
                store.setCurrent(id)
                fail("expected an IllegalArgumentException for \"$id\"")
            } catch (e: IllegalArgumentException) {
                // good
            }
        }
    }

    @Test
    fun clearCurrent() {
        built()
        store.setCurrent("proj1")
        store.clearCurrent()
        assertNull(store.current())
        assertFalse(store.currentFile().exists())
        store.clearCurrent()
    }

    @Test
    fun aCorruptPointerIsNull() {
        built()
        val pointer = store.currentFile()
        for (garbage in listOf("", "   \n", "../etc", "a/b", "ghost", "\u0000\u0001\u0002", "x".repeat(500))) {
            pointer.writeText(garbage)
            assertNull("pointer \"${garbage.take(20)}\"", store.current())
        }
        pointer.writeBytes(byteArrayOf(0xff.toByte(), 0xfe.toByte(), 0x00, 0x01))
        assertNull(store.current())
    }

    @Test
    fun aPointerWithATrailingNewlineIsFine() {
        built()
        store.currentFile().writeText("proj1\n")
        assertEquals("proj1", store.current())
    }

    @Test
    fun aPointerToAProjectWithoutItsKernelIsNull() {
        built()
        store.setCurrent("proj1")
        store.kernelFile("proj1").delete()
        assertNull(store.current())
    }

    @Test
    fun aPointerToADeletedProjectIsNull() {
        built()
        store.setCurrent("proj1")
        store.projectDir("proj1").deleteRecursively()
        assertNull(store.current())
    }

    @Test
    fun aStaleTemporaryFileDoesNotConfuse() {
        built()
        File(root, "current.tmp").writeText("ghost")
        store.setCurrent("proj1")
        assertEquals("proj1", store.current())
    }

    @Test
    fun readersNeverSeeAHalfWrittenPointer() {
        built(id = "alpha")
        cacheAll()
        store.materialize(manifest(id = "beta"))
        store.setCurrent("alpha")
        val seen = java.util.Collections.synchronizedSet(mutableSetOf<String?>())
        val stop = java.util.concurrent.atomic.AtomicBoolean(false)
        val reader = Thread {
            while (!stop.get()) seen.add(store.current())
        }.apply { start() }
        repeat(300) { store.setCurrent(if (it % 2 == 0) "beta" else "alpha") }
        stop.set(true)
        reader.join(5_000)
        assertTrue("saw $seen", seen.all { it == "alpha" || it == "beta" })
    }

    @Test
    fun thePointerTimeStampTellsWhenItWasSet() {
        built()
        store.setCurrent("proj1")
        store.currentFile().setLastModified(1_000_000L)
        store.setCurrent("proj1")
        assertTrue(store.currentFile().lastModified() > 1_000_000L)
    }

    // -- recents -----------------------------------------------------------

    @Test
    fun noRecentsAtFirst() {
        assertEquals(emptyList<Recent>(), store.recents())
    }

    @Test
    fun touchRecordsTheProject() {
        now = 5_000
        store.touch("proj1", "hello_app", "dev-laptop")
        assertEquals(listOf(Recent("proj1", "hello_app", "dev-laptop", 5_000)), store.recents())
    }

    @Test
    fun recentsAreNewestFirst() {
        now = 1; store.touch("a", "A", "s")
        now = 3; store.touch("b", "B", "s")
        now = 2; store.touch("c", "C", "s")
        assertEquals(listOf("b", "c", "a"), store.recents().map { it.id })
    }

    @Test
    fun touchingAgainMovesItToTheTopAndUpdatesIt() {
        now = 1; store.touch("a", "A", "old-server")
        now = 2; store.touch("b", "B", "s")
        now = 3; store.touch("a", "A renamed", "new-server")
        val recents = store.recents()
        assertEquals(listOf("a", "b"), recents.map { it.id })
        assertEquals(Recent("a", "A renamed", "new-server", 3), recents.first())
    }

    @Test
    fun recentsSurviveARestart() {
        now = 7
        store.touch("a", "A", "s")
        assertEquals(store.recents(), ProjectStore(root) { now }.recents())
    }

    @Test
    fun anUnreadableRecentsFileIsEmptyAndRecovers() {
        File(root, "recents.json").also { it.parentFile.mkdirs() }.writeText("{{{ not json")
        assertEquals(emptyList<Recent>(), store.recents())
        store.touch("a", "A", "s")
        assertEquals(listOf("a"), store.recents().map { it.id })
    }

    @Test
    fun namesWithOddCharactersSurvive() {
        store.touch("a", "café \"quoted\" \\ \n name ✓", "srv é")
        val recent = store.recents().single()
        assertEquals("café \"quoted\" \\ \n name ✓", recent.name)
        assertEquals("srv é", recent.server)
    }

    @Test
    fun touchRefusesAnUnsafeId() {
        try {
            store.touch("../x", "n", "s")
            fail("expected an IllegalArgumentException")
        } catch (e: IllegalArgumentException) {
            // good
        }
        assertEquals(emptyList<Recent>(), store.recents())
    }

    // -- forget ------------------------------------------------------------

    @Test
    fun forgetDeletesOnlyThatProject() {
        built(id = "keep")
        cacheAll()
        store.materialize(manifest(id = "drop"))
        store.touch("keep", "K", "s")
        store.touch("drop", "D", "s")
        store.setCurrent("keep")
        val cacheBefore = File(root, "cache").list()!!.sorted()

        store.forget("drop")

        assertFalse(store.projectDir("drop").exists())
        assertEquals("kernel-v1", store.kernelFile("keep").readText())
        assertEquals(listOf("keep"), store.recents().map { it.id })
        assertEquals("keep", store.current())
        assertEquals(cacheBefore, File(root, "cache").list()!!.sorted())
    }

    @Test
    fun forgettingTheCurrentProjectClearsTheCurrentPointer() {
        built()
        store.touch("proj1", "n", "s")
        store.setCurrent("proj1")
        store.forget("proj1")
        assertNull(store.current())
        assertFalse(store.currentFile().exists())
        assertEquals(emptyList<Recent>(), store.recents())
    }

    @Test
    fun forgettingAnUnknownProjectIsFine() {
        built()
        store.forget("nobody")
        assertNotNull(store.manifest("proj1"))
    }

    @Test
    fun forgetRefusesAnUnsafeIdAndDeletesNothing() {
        built()
        store.touch("proj1", "n", "s")
        for (id in listOf("..", "../cache", "a/b", "")) {
            try {
                store.forget(id)
                fail("expected an IllegalArgumentException for \"$id\"")
            } catch (e: IllegalArgumentException) {
                // good
            }
        }
        assertTrue(File(root, "cache").list()!!.isNotEmpty())
        assertNotNull(store.manifest("proj1"))
        assertEquals(listOf("proj1"), store.recents().map { it.id })
    }
}
