package dev.perch.shell.wifi

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * Which code the shell boots (`wifi/ModeResolver.kt`): the project pushed over
 * adb, a project synced over Wi-Fi, or its own launcher app.
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM):
 * - `sealed class Mode`: `object Adb`, `data class Wifi(val projectId: String)`
 *   and `object Launcher`, all nested in `Mode`;
 * - `fun resolveStartMode(resolved: Mode, launchLink: String?, launcherRequested:
 *   Boolean): Mode` (MainActivity's last word on what to boot, from what
 *   [ModeResolver] said, the link the app was STARTED with and the launcher
 *   request): `Mode.Launcher` when the launcher was requested, or when
 *   [launchLink] is a link `parseLink` accepts (a `perch://connect` or a landing
 *   URL, white space around it allowed) whatever [resolved] is (adb or Wi-Fi
 *   included: the user scanned a code to pair); otherwise [resolved] itself.
 *   A null, blank or invalid link changes nothing;
 * - `fun shellKeyOf(shellVersionName: String): String?`: the 8 hex characters after
 *   `-t` of a perch shell version name (the same names `engineRevOf` accepts),
 *   else null;
 * - `fun engineRevOf(shellVersionName: String): String?`: the 12 hex
 *   characters of a perch shell version name `<flutter>-perch-<engine12>-t<8
 *   hex>` (`3.50.0-perch-371f77202a73-t65d7b7ea` gives `371f77202a73`), null
 *   for anything else;
 * - `class ModeResolver(root: File, shellVersionName: String)` with
 *   `fun resolve(): Mode`, read-only (it creates, changes and deletes
 *   nothing). [root] is `filesDir/perch`, the one of `ProjectStore`.
 *
 * Decision (precedence): THE NEWEST WINS, by file time stamps, so neither side
 * has to delete the other's files.
 * - the adb candidate is valid when `<root>/kernel_blob.bin` is a file and
 *   `<root>/kernel.shell` holds (trimmed) exactly [shellVersionName] (the rule
 *   of KernelSwap: a missing or other stamp means the kernel is for another
 *   shell and is ignored); its time is the kernel file's `lastModified`;
 * - the Wi-Fi candidate is valid when `ProjectStore(root).current()` is a
 *   project whose manifest's `engineRev` equals `engineRevOf(shellVersionName)`
 *   (a project built for another engine would crash the VM; a shell whose
 *   version name has no engine can't run any) AND whose manifest's `shellKey`
 *   equals `shellKeyOf(shellVersionName)` (a project cached for another generic
 *   shell expects other native plugin versions and crashes with
 *   ClassNotFoundException; a null, unknown key is refused too, as
 *   `isShellCompatible` says); its time is the `current`
 *   pointer file's `lastModified` (`ProjectStore.currentFile()`), which a sync
 *   rewrites;
 * - both valid: the strictly newer time wins; a tie goes to Wi-Fi (a sync is
 *   an explicit act of the user at the shell);
 * - one valid: that one; none: `Mode.Launcher`.
 * An adb install (the CLI's `cp`) sets a new time on the kernel file, a Wi-Fi
 * sync a new time on `current`: whichever the user did last is what boots.
 */
class ModeResolverTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var root: File
    private val shell = "3.50.0-perch-371f77202a73-t65d7b7ea"

    @Before
    fun setUp() {
        root = File(tmp.root, "perch").also { it.mkdirs() }
    }

    private fun resolve(version: String = shell): Mode = ModeResolver(root, version).resolve()

    private fun pushAdb(stamp: String? = shell, time: Long = 1_000_000, kernel: Boolean = true) {
        if (kernel) {
            File(root, "kernel_blob.bin").also {
                it.writeText("adb kernel")
                it.setLastModified(time)
            }
        }
        if (stamp != null) File(root, "kernel.shell").writeText(stamp)
    }

    private fun syncWifi(
        id: String = "3f9a1c2b",
        engine: String = "371f77202a73",
        time: Long = 1_000_000,
        pointer: String? = id,
        kernel: Boolean = true,
        shellKey: String? = "65d7b7ea",
    ) {
        val dir = File(root, "projects/$id").also { it.mkdirs() }
        if (kernel) File(dir, "kernel_blob.bin").writeText("wifi kernel")
        val manifest = SessionManifest(
            rev = 1, projectId = id, projectName = "app", engineRev = engine, shellKey = shellKey,
            kernel = FileDigest(sha256Hex("wifi kernel"), 11), assets = emptyList(),
        )
        File(dir, "manifest.json").writeText(manifest.toJson().toString())
        if (pointer != null) {
            File(root, "current").also {
                it.writeText(pointer)
                it.setLastModified(time)
            }
        }
    }

    private fun listing(): List<String> =
        root.walkTopDown().map { "${it.relativeTo(root).path}:${if (it.isFile) it.readBytes().size else -1}:${it.lastModified()}" }
            .sorted().toList()

    // -- resolveStartMode --------------------------------------------------

    private val connect = "perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X"
    private val landing = "http://192.168.1.50:8787/c/K7MQ3X"
    private val everyMode = listOf(Mode.Adb, Mode.Wifi("3f9a1c2b"), Mode.Launcher)

    @Test
    fun aConnectLinkThatStartsTheAppShowsTheLauncher() {
        for (mode in everyMode) {
            assertEquals("$mode", Mode.Launcher, resolveStartMode(mode, connect, false))
        }
    }

    @Test
    fun aLandingUrlDoesToo() {
        for (mode in everyMode) {
            assertEquals("$mode", Mode.Launcher, resolveStartMode(mode, landing, false))
        }
    }

    @Test
    fun whiteSpaceAroundTheLinkIsFine() {
        assertEquals(Mode.Launcher, resolveStartMode(Mode.Adb, "  $connect\n", false))
    }

    @Test
    fun aLowerCaseCodeIsAValidLink() {
        val lower = "perch://connect?host=h.local&port=1&code=k7mq3x"
        assertEquals(Mode.Launcher, resolveStartMode(Mode.Wifi("p"), lower, false))
    }

    @Test
    fun noLinkOrAnInvalidOneKeepsTheResolvedMode() {
        for (mode in everyMode) {
            for (link in listOf(
                null, "", "   ", "perch://connect", "perch://connect?host=h&port=1",
                "perch://connect?host=h&port=99999&code=K7MQ3X",
                "perch://connect?host=h&port=1&code=SHORT", "perch://other?x=1",
                "https://example.com/c/K7MQ3X", "http://h:1/c/K7MQ3X/extra", "nonsense",
                "http://h/c/K7MQ3X",
            )) {
                assertEquals("$mode $link", mode, resolveStartMode(mode, link, false))
            }
        }
    }

    @Test
    fun theLauncherRequestStillWins() {
        for (mode in everyMode) {
            for (link in listOf(null, connect, "nonsense")) {
                assertEquals("$mode $link", Mode.Launcher, resolveStartMode(mode, link, true))
            }
        }
    }

    @Test
    fun withNeitherTheResolvedModeIsKept() {
        assertEquals(Mode.Adb, resolveStartMode(Mode.Adb, null, false))
        assertEquals(Mode.Wifi("x"), resolveStartMode(Mode.Wifi("x"), null, false))
        assertEquals(Mode.Launcher, resolveStartMode(Mode.Launcher, null, false))
    }

    // -- shellKeyOf --------------------------------------------------------

    @Test
    fun theShellKeyOfAShellVersionName() {
        assertEquals("65d7b7ea", shellKeyOf("3.50.0-perch-371f77202a73-t65d7b7ea"))
        assertEquals("0a1b2c3d", shellKeyOf("3.10.6-perch-cdbeda788a29-t0a1b2c3d"))
        assertEquals("65d7b7ea", shellKeyOf("3.38.1+hotfix.2-perch-371f77202a73-t65d7b7ea"))
    }

    @Test
    fun noShellKeyInOtherVersionNames() {
        for (name in listOf(
            "", "1.0", "3.50.0", "3.50.0-perch-371f77202a73", "3.50.0-perch-371f77202a73-t65d7b7e",
            "3.50.0-perch-371f77202a73-t65d7b7ea0", "3.50.0-perch-371f77202a73-t65D7B7EA",
            "3.50.0-perch-371f77202a7-t65d7b7ea",
        )) {
            assertNull("\"$name\"", shellKeyOf(name))
        }
    }

    // -- engineRevOf -------------------------------------------------------

    @Test
    fun theEngineOfAShellVersionName() {
        assertEquals("371f77202a73", engineRevOf("3.50.0-perch-371f77202a73-t65d7b7ea"))
        assertEquals("cdbeda788a29", engineRevOf("3.10.6-perch-cdbeda788a29-t0a1b2c3d"))
        assertEquals("371f77202a73", engineRevOf("3.38.1+hotfix.2-perch-371f77202a73-t65d7b7ea"))
    }

    @Test
    fun noEngineInOtherVersionNames() {
        for (name in listOf(
            "", "1.0", "3.50.0", "3.50.0-perch-371f77202a7-t65d7b7ea",
            "3.50.0-perch-371f77202a73x-t65d7b7ea", "3.50.0-perch-371F77202A73-t65d7b7ea",
            "3.50.0-perch-371f77202a73-t65d7b7e", "3.50.0-perch-371f77202a73",
            "3.50.0-perch-xyz-t65d7b7ea",
        )) {
            assertNull("\"$name\"", engineRevOf(name))
        }
    }

    // -- one candidate -----------------------------------------------------

    @Test
    fun neitherIsTheLauncher() {
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun anEmptyRootAndAMissingRoot() {
        assertEquals(Mode.Launcher, ModeResolver(File(tmp.root, "nowhere"), shell).resolve())
    }

    @Test
    fun aValidAdbKernelIsAdb() {
        pushAdb()
        assertEquals(Mode.Adb, resolve())
    }

    @Test
    fun theStampMayHaveATrailingNewline() {
        pushAdb(stamp = "$shell\n")
        assertEquals(Mode.Adb, resolve())
    }

    @Test
    fun anAdbKernelWithoutAStampIsIgnored() {
        pushAdb(stamp = null)
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun anAdbKernelStampedForAnotherShellIsIgnored() {
        pushAdb(stamp = "3.50.0-perch-371f77202a73-tdeadbeef")
        assertEquals(Mode.Launcher, resolve())
        pushAdb(stamp = "")
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aStampWithoutAKernelIsNothing() {
        pushAdb(kernel = false)
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aSyncedProjectIsWifiWithItsId() {
        syncWifi()
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
    }

    @Test
    fun aDanglingOrCorruptPointerIsIgnored() {
        syncWifi(pointer = "ghost")
        assertEquals(Mode.Launcher, resolve())
        syncWifi(pointer = "")
        assertEquals(Mode.Launcher, resolve())
        syncWifi(pointer = "../x")
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aProjectWithoutItsKernelIsIgnored() {
        syncWifi(kernel = false)
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aProjectBuiltForAnotherEngineIsIgnored() {
        syncWifi(engine = "aaaaaaaaaaaa")
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aShellWithoutAnEngineCannotRunAWifiProject() {
        syncWifi()
        assertEquals(Mode.Launcher, resolve(version = "1.0"))
    }

    @Test
    fun aProjectForAnotherShellKeyIsTheLauncher() {
        syncWifi(shellKey = "deadbeef")
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aProjectWithNoShellKeyIsTheLauncher() {
        syncWifi(shellKey = null)
        assertEquals(Mode.Launcher, resolve())
    }

    @Test
    fun aMatchingShellKeyBootsWhateverTheEngineOfTheVersionName() {
        syncWifi(engine = "cdbeda788a29", shellKey = "0a1b2c3d")
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve("3.10.6-perch-cdbeda788a29-t0a1b2c3d"))
    }

    @Test
    fun theSameProjectBootsAgainOnceTheShellMatches() {
        syncWifi(shellKey = "deadbeef")
        assertEquals(Mode.Launcher, resolve())
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve("3.50.0-perch-371f77202a73-tdeadbeef"))
    }

    @Test
    fun aMismatchedProjectFallsBackToAValidAdbKernelWhateverTheTimes() {
        pushAdb(time = 1_000_000)
        syncWifi(shellKey = "deadbeef", time = 9_000_000)
        assertEquals(Mode.Adb, resolve())
    }

    @Test
    fun aMismatchedProjectChangesNothingOnDisk() {
        syncWifi(shellKey = "deadbeef")
        val before = listing()
        resolve()
        assertEquals(before, listing())
    }

    @Test
    fun theAdbPathDoesNotLookAtAnyShellKey() {
        pushAdb()
        assertEquals(Mode.Adb, resolve())
        syncWifi(shellKey = null, time = 1)
        assertEquals(Mode.Adb, resolve())
    }

    @Test
    fun aProjectWithoutAManifestIsIgnored() {
        syncWifi()
        File(root, "projects/3f9a1c2b/manifest.json").delete()
        assertEquals(Mode.Launcher, resolve())
    }

    // -- both --------------------------------------------------------------

    @Test
    fun theNewerAdbPushWins() {
        syncWifi(time = 1_000_000)
        pushAdb(time = 2_000_000)
        assertEquals(Mode.Adb, resolve())
    }

    @Test
    fun theNewerWifiSyncWins() {
        pushAdb(time = 1_000_000)
        syncWifi(time = 2_000_000)
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
    }

    @Test
    fun aTieGoesToWifi() {
        pushAdb(time = 5_000_000)
        syncWifi(time = 5_000_000)
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
    }

    @Test
    fun aMillisecondDecides() {
        pushAdb(time = 5_000_001)
        syncWifi(time = 5_000_000)
        assertEquals(Mode.Adb, resolve())
        pushAdb(time = 5_000_000)
        syncWifi(time = 5_000_001)
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
    }

    @Test
    fun aNewerAdbKernelThatIsStaleDoesNotBeatAValidSync() {
        syncWifi(time = 1_000_000)
        pushAdb(stamp = "3.50.0-perch-371f77202a73-tdeadbeef", time = 9_000_000)
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
    }

    @Test
    fun aNewerSyncForAnotherEngineDoesNotBeatAValidAdbKernel() {
        pushAdb(time = 1_000_000)
        syncWifi(engine = "aaaaaaaaaaaa", time = 9_000_000)
        assertEquals(Mode.Adb, resolve())
    }

    @Test
    fun afterAnAdbInstallThenASyncThenAnotherAdbInstall() {
        pushAdb(time = 1_000)
        assertEquals(Mode.Adb, resolve())
        syncWifi(time = 2_000)
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
        File(root, "kernel_blob.bin").setLastModified(3_000)
        assertEquals(Mode.Adb, resolve())
        File(root, "current").setLastModified(4_000)
        assertEquals(Mode.Wifi("3f9a1c2b"), resolve())
    }

    // -- read only ---------------------------------------------------------

    @Test
    fun resolvingChangesNothing() {
        pushAdb(time = 1_000_000)
        syncWifi(time = 2_000_000)
        val before = listing()
        resolve()
        resolve(version = "1.0")
        assertEquals(before, listing())
    }

    @Test
    fun resolvingNeverCreatesTheRoot() {
        val missing = File(tmp.root, "never")
        ModeResolver(missing, shell).resolve()
        assertEquals(false, missing.exists())
    }

    @Test
    fun theModesAreComparable() {
        assertEquals(Mode.Wifi("a"), Mode.Wifi("a"))
        assertEquals(false, Mode.Wifi("a") == Mode.Wifi("b"))
        assertEquals(false, (Mode.Adb as Mode) == Mode.Launcher)
    }
}
