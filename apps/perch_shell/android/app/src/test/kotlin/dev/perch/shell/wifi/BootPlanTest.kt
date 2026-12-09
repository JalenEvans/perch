package dev.perch.shell.wifi

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * What the project shell boots, and whether the extracted kernel must be
 * replaced (T-2, I-4). Pure JVM.
 *
 * - `sealed class BootSource`: `object Adb`, `data class Wifi(val projectId: String)`,
 *   `object OwnBuild`;
 * - `data class BootPlan(val source: BootSource, val kernel: File?,
 *   val overlayRoot: File?, val kernelId: String?)`;
 * - `fun resolveBootPlan(root: File, shellVersionName: String,
 *   ownBuildRequested: Boolean = false, installedAt: Long = 0L): BootPlan`
 *   (read-only; the rules of `ModeResolver`; `installedAt` is the app's
 *   `lastUpdateTime`);
 *   - OwnBuild: kernel, overlayRoot and kernelId are null;
 *   - `overlayRoot` is the source's `res` directory (`<root>/res` for adb) only
 *     when it holds `assets/flutter_assets`, else null;
 *   - `kernelId` is an opaque one-line token naming exactly which kernel: it
 *     differs for another source, project, revision, kernel content, adb push
 *     time or app install, whatever the file sizes, and is stable otherwise;
 * - `enum class SwapAction { COPY, KEEP, RESTORE, NONE }`;
 * - `fun swapAction(plan: BootPlan, marker: String?): SwapAction` (`marker` is
 *   the kernelId written when the extracted kernel was last replaced, null when
 *   it is the APK's own): no kernel: RESTORE with a marker, else NONE; same id:
 *   KEEP; else COPY;
 * - `fun engineArgsFor(plan: BootPlan, interfaces: Map<String, List<String>>):
 *   List<String>`: `vmServiceEngineArgs(interfaces)` for Wi-Fi, else empty.
 */
class BootPlanTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var root: File
    private val shell = "3.50.0-perch-371f77202a73-p49e1d99b"
    private val id = "3f9a1c2b"

    @Before
    fun setUp() {
        root = File(tmp.root, "perch").also { it.mkdirs() }
    }

    private fun adb(time: Long = 1_000_000, stamp: String? = shell, text: String = "adb kernel") {
        File(root, "kernel_blob.bin").also {
            it.writeText(text)
            it.setLastModified(time)
        }
        if (stamp != null) File(root, "kernel.shell").writeText(stamp)
    }

    private fun wifi(
        time: Long = 2_000_000,
        rev: Long = 1,
        project: String = id,
        key: String? = "49e1d99b",
        kind: ShellKind = ShellKind.PROJECT,
        engine: String = "371f77202a73",
        text: String = "wifi kernel",
        assets: Boolean = false,
    ) {
        val dir = File(root, "projects/$project").also { it.mkdirs() }
        File(dir, "kernel_blob.bin").also {
            it.writeText(text)
            it.setLastModified(500_000)
        }
        if (assets) File(dir, "res/assets/flutter_assets").mkdirs()
        val manifest = SessionManifest(
            rev = rev, projectId = project, projectName = "app", engineRev = engine, shellKey = key,
            kernel = FileDigest(sha256Hex(text), text.length.toLong()), assets = emptyList(),
            shellKind = kind,
        )
        File(dir, "manifest.json").writeText(manifest.toJson().toString())
        File(root, "current").also {
            it.writeText(project)
            it.setLastModified(time)
        }
    }

    private fun plan(version: String = shell, own: Boolean = false, installedAt: Long = 7L) =
        resolveBootPlan(root, version, own, installedAt)

    private val ownBuild = BootPlan(BootSource.OwnBuild, null, null, null)

    @Test
    fun nothingStoredIsTheOwnBuild() {
        assertEquals(ownBuild, plan())
        assertEquals(ownBuild, resolveBootPlan(File(tmp.root, "absent"), shell))
    }

    @Test
    fun aStampedAdbKernelBootsFromTheRoot() {
        adb()
        val p = plan()
        assertEquals(BootSource.Adb, p.source)
        assertEquals(File(root, "kernel_blob.bin"), p.kernel)
        assertNull(p.overlayRoot)
        assertTrue(p.kernelId!!.isNotBlank() && !p.kernelId!!.contains('\n'))
    }

    @Test
    fun anAdbKernelNeedsItsStamp() {
        adb(stamp = null)
        assertEquals(ownBuild, plan())
        adb(stamp = "3.50.0-perch-371f77202a73-pdeadbeef")
        assertEquals(ownBuild, plan())
        adb(stamp = "3.50.0-perch-371f77202a73-t49e1d99b")
        assertEquals(ownBuild, plan())
    }

    @Test
    fun aMatchingWifiProjectBootsFromItsDirectory() {
        wifi(assets = true)
        val p = plan()
        assertEquals(BootSource.Wifi(id), p.source)
        assertEquals(ProjectStore(root).kernelFile(id), p.kernel)
        assertEquals(ProjectStore(root).assetsRoot(id), p.overlayRoot)
        assertEquals(Mode.Wifi(id), ModeResolver(root, shell).resolve())
    }

    @Test
    fun theOverlayIsOnlyThereWithAssets() {
        wifi()
        assertNull(plan().overlayRoot)
        root.deleteRecursively()
        root.mkdirs()
        adb()
        File(root, "res/assets/flutter_assets").mkdirs()
        assertEquals(File(root, "res"), plan().overlayRoot)
    }

    @Test
    fun theNewestWinsAndATieGoesToWifi() {
        adb(time = 3_000_000)
        wifi(time = 2_000_000)
        assertEquals(BootSource.Adb, plan().source)
        adb(time = 1_000_000)
        assertEquals(BootSource.Wifi(id), plan().source)
        adb(time = 2_000_000)
        assertEquals(BootSource.Wifi(id), plan().source)
    }

    @Test
    fun aMismatchedWifiProjectIsNotBooted() {
        val cases = listOf<() -> Unit>(
            { wifi(key = "deadbeef") },
            { wifi(key = null) },
            { wifi(engine = "aaaaaaaaaaaa") },
            { wifi(kind = ShellKind.GENERIC) },
        )
        for (case in cases) {
            case()
            assertEquals(ownBuild, plan())
            assertEquals(Mode.Launcher, ModeResolver(root, shell).resolve())
        }
        adb(time = 1)
        assertEquals(BootSource.Adb, plan().source)
    }

    @Test
    fun aProjectManifestNeverBootsInTheGenericShell() {
        wifi()
        val generic = "3.50.0-perch-371f77202a73-t49e1d99b"
        assertEquals(ownBuild, plan(generic))
        assertEquals(Mode.Launcher, ModeResolver(root, generic).resolve())
    }

    @Test
    fun theOwnBuildRequestWinsOverEverything() {
        adb(time = 9_000_000)
        wifi()
        assertEquals(ownBuild, plan(own = true))
    }

    @Test
    fun resolvingChangesNothing() {
        adb()
        wifi()
        fun listing() = root.walkTopDown().map { "${it.path}:${it.length()}:${it.lastModified()}" }.toList()
        val before = listing()
        plan()
        assertEquals(before, listing())
    }

    @Test
    fun theKernelIdIsStableAndTellsRevisionsApartWhateverTheSize() {
        wifi(rev = 1, text = "kernel-one!")
        val one = plan().kernelId
        assertEquals(one, plan().kernelId)
        wifi(rev = 2, text = "kernel-two!")
        val two = plan().kernelId
        assertNotEquals(one, two)
        wifi(rev = 3, text = "kernel-two!")
        assertNotEquals("a newer revision, same bytes", two, plan().kernelId)
        wifi(rev = 1, project = "other123", text = "kernel-one!")
        assertNotEquals(one, plan().kernelId)
    }

    @Test
    fun theKernelIdTellsAdbPushesAndInstallsApart() {
        adb(time = 1_000_000, text = "aaaa")
        val one = plan().kernelId
        assertEquals(one, plan().kernelId)
        adb(time = 1_100_000, text = "bbbb")
        assertNotEquals(one, plan().kernelId)
        adb(time = 1_000_000, text = "aaaa")
        assertNotEquals("reinstalled: re-extracted kernel", one, plan(installedAt = 8L).kernelId)
    }

    @Test
    fun switchingSourcesCopiesAndLeavingThemRestores() {
        assertEquals(SwapAction.NONE, swapAction(plan(), null))
        adb(time = 1_000_000)
        val first = plan()
        assertEquals(SwapAction.COPY, swapAction(first, null))
        assertEquals(SwapAction.KEEP, swapAction(first, first.kernelId))
        wifi(time = 2_000_000)
        val second = plan()
        assertEquals(SwapAction.COPY, swapAction(second, first.kernelId))
        adb(time = 3_000_000)
        assertEquals(SwapAction.COPY, swapAction(plan(), second.kernelId))
        assertEquals(SwapAction.RESTORE, swapAction(plan(own = true), second.kernelId))
    }

    @Test
    fun engineArgsOnlyForWifi() {
        val interfaces = mapOf("wlan0" to listOf("192.168.1.20"))
        wifi()
        assertEquals(
            listOf("--vm-service-host=192.168.1.20", "--vm-service-port=0"),
            engineArgsFor(plan(), interfaces),
        )
        assertEquals(emptyList<String>(), engineArgsFor(plan(), emptyMap()))
        assertEquals(emptyList<String>(), engineArgsFor(plan(own = true), interfaces))
        adb(time = 9_000_000)
        assertEquals(emptyList<String>(), engineArgsFor(plan(), interfaces))
    }
}
