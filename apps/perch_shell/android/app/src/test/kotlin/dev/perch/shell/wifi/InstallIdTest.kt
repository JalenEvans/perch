package dev.perch.shell.wifi

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * The id that tells `perch serve` it is the same phone when the shell pairs
 * again (`wifi/InstallId.kt`). Pure JVM.
 *
 * Pinned API (package dev.perch.shell.wifi):
 * - `fun isValidInstallId(id: String): Boolean`: 16..64 characters of
 *   `A-Za-z0-9_-` (the Dart `isValidInstallId`);
 * - `fun newInstallId(): String`: a random valid id, a different one each call
 *   (from `SecureRandom`);
 * - `class InstallIdStore(root: File, generate: () -> String = ::newInstallId)`
 *   with `fun get(): String`, [root] the shell's `filesDir/perch`:
 *   - the first call makes an id with [generate] and writes it to
 *     `<root>/install.id` (the root is created when needed), and returns it;
 *   - later calls, and a new store on the same root (an app restart), return
 *     that same id without generating another;
 *   - a file that does not hold a valid id (empty, too short, odd characters,
 *     binary) is replaced: a new id is generated, written, returned and then
 *     kept; surrounding white space (a trailing newline) around a valid id is
 *     fine and trimmed;
 *   - [generate] is called at most once per creation.
 */
class InstallIdTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var root: File

    @Before
    fun setUp() {
        root = File(tmp.root, "perch")
    }

    private val file get() = File(root, "install.id")

    @Test
    fun validIdsAreSixteenToSixtyFourSafeCharacters() {
        for (id in listOf("a".repeat(16), "a".repeat(64), "install-0123456789abcdef", "Install_ID-0123456789")) {
            assertTrue(id, isValidInstallId(id))
        }
        for (id in listOf(
            "", "a".repeat(15), "a".repeat(65), "install id 0123456789", "install/0123456789abc",
            "install.0123456789abc", "install-0123456789ab\n", " install-0123456789ab", "installé-0123456789ab",
        )) {
            assertFalse(id, isValidInstallId(id))
        }
    }

    @Test
    fun aNewIdIsValidAndDifferentEachTime() {
        val ids = List(20) { newInstallId() }
        for (id in ids) assertTrue(id, isValidInstallId(id))
        assertEquals(20, ids.toSet().size)
    }

    @Test
    fun theFirstCallCreatesAndPersistsIt() {
        val id = InstallIdStore(root) { "install-fixed-0123456789" }.get()
        assertEquals("install-fixed-0123456789", id)
        assertEquals("install-fixed-0123456789", file.readText().trim())
    }

    @Test
    fun theRealGeneratorIsUsedByDefault() {
        val id = InstallIdStore(root).get()
        assertTrue(id, isValidInstallId(id))
        assertEquals(id, file.readText().trim())
    }

    @Test
    fun itIsCreatedOnceAndReused() {
        var made = 0
        val store = InstallIdStore(root) { made++; "install-made-${made}0123456789" }
        val first = store.get()
        assertEquals(first, store.get())
        assertEquals(first, store.get())
        assertEquals(1, made)
    }

    @Test
    fun aRestartKeepsIt() {
        val first = InstallIdStore(root).get()
        var made = 0
        val second = InstallIdStore(root) { made++; "install-other-0123456789" }.get()
        assertEquals(first, second)
        assertEquals(0, made)
    }

    @Test
    fun aValidIdWithWhiteSpaceIsTrimmed() {
        root.mkdirs()
        file.writeText("  install-spaced-0123456789\n")
        assertEquals("install-spaced-0123456789", InstallIdStore(root) { "unused-0123456789abcdef" }.get())
    }

    @Test
    fun aCorruptFileIsReplacedAndThenKept() {
        for (bad in listOf("", "short", "has spaces in it 0123456789", "x".repeat(200), "install/slash-0123456789")) {
            root.deleteRecursively()
            root.mkdirs()
            file.writeText(bad)
            val id = InstallIdStore(root) { "install-fresh-0123456789" }.get()
            assertEquals(bad, "install-fresh-0123456789", id)
            assertEquals("install-fresh-0123456789", file.readText().trim())
            assertEquals("install-fresh-0123456789", InstallIdStore(root) { "never-0123456789abcdef" }.get())
        }
    }

    @Test
    fun aBinaryFileIsReplaced() {
        root.mkdirs()
        file.writeBytes(ByteArray(40) { (it * 7).toByte() })
        val id = InstallIdStore(root) { "install-fresh-0123456789" }.get()
        assertEquals("install-fresh-0123456789", id)
    }

    @Test
    fun differentRootsHaveDifferentIds() {
        val a = InstallIdStore(File(tmp.root, "a")).get()
        val b = InstallIdStore(File(tmp.root, "b")).get()
        assertNotEquals(a, b)
    }
}
