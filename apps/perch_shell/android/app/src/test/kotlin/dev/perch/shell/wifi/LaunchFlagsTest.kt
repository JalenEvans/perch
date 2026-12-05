package dev.perch.shell.wifi

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * `LaunchFlags` (`wifi/LaunchFlags.kt`): one-shot hand-offs across a restart,
 * under a root (in the app `filesDir/perch`). Pure JVM.
 *
 * - `requestLauncher()` / `takeLauncherRequest(): Boolean`: the next start
 *   shows the launcher whatever the mode says; taking it uses it up (the
 *   second `take` is false); requesting twice is one request;
 * - `savePendingLink(url)` / `takePendingLink(): String?`: a `perch://connect`
 *   link that arrived while a project ran; taking it uses it up; the latest
 *   saved link wins; surrounding white space is trimmed; a blank one is null;
 * - the two are independent, survive a new `LaunchFlags` on the same root (a
 *   restart), and the root is created when needed.
 */
class LaunchFlagsTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var root: File
    private lateinit var flags: LaunchFlags

    @Before
    fun setUp() {
        root = File(tmp.root, "perch")
        flags = LaunchFlags(root)
    }

    @Test
    fun noRequestAtFirst() {
        assertFalse(flags.takeLauncherRequest())
        assertFalse(root.exists())
    }

    @Test
    fun aRequestIsTakenOnce() {
        flags.requestLauncher()
        assertTrue(flags.takeLauncherRequest())
        assertFalse(flags.takeLauncherRequest())
    }

    @Test
    fun twoRequestsAreOne() {
        flags.requestLauncher()
        flags.requestLauncher()
        assertTrue(flags.takeLauncherRequest())
        assertFalse(flags.takeLauncherRequest())
    }

    @Test
    fun aRequestAfterATakeWorksAgain() {
        flags.requestLauncher()
        flags.takeLauncherRequest()
        flags.requestLauncher()
        assertTrue(flags.takeLauncherRequest())
    }

    @Test
    fun aRequestSurvivesARestart() {
        flags.requestLauncher()
        assertTrue(LaunchFlags(root).takeLauncherRequest())
        assertFalse(LaunchFlags(root).takeLauncherRequest())
    }

    @Test
    fun takingLeavesNoFileBehind() {
        flags.requestLauncher()
        flags.takeLauncherRequest()
        flags.savePendingLink("perch://connect?host=h&port=1&code=K7MQ3X")
        flags.takePendingLink()
        assertEquals(emptyList<String>(), root.list()!!.toList())
    }

    @Test
    fun noPendingLinkAtFirst() {
        assertNull(flags.takePendingLink())
    }

    @Test
    fun aLinkIsTakenOnce() {
        val url = "perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X"
        flags.savePendingLink(url)
        assertEquals(url, flags.takePendingLink())
        assertNull(flags.takePendingLink())
    }

    @Test
    fun theLatestLinkWins() {
        flags.savePendingLink("perch://connect?host=a&port=1&code=K7MQ3X")
        flags.savePendingLink("perch://connect?host=b&port=2&code=K7MQ3X")
        assertEquals("perch://connect?host=b&port=2&code=K7MQ3X", flags.takePendingLink())
        assertNull(flags.takePendingLink())
    }

    @Test
    fun aLinkSurvivesARestart() {
        flags.savePendingLink("http://h:1/c/K7MQ3X")
        assertEquals("http://h:1/c/K7MQ3X", LaunchFlags(root).takePendingLink())
    }

    @Test
    fun aLinkIsTrimmed() {
        flags.savePendingLink("  http://h:1/c/K7MQ3X \n")
        assertEquals("http://h:1/c/K7MQ3X", flags.takePendingLink())
    }

    @Test
    fun aBlankLinkIsNullAndUsedUp() {
        flags.savePendingLink("   ")
        assertNull(flags.takePendingLink())
        assertEquals(emptyList<String>(), root.list()!!.toList())
    }

    @Test
    fun aLinkWithOddCharactersIsKept() {
        val url = "perch://connect?host=café.local&port=1&code=K7MQ3X"
        flags.savePendingLink(url)
        assertEquals(url, flags.takePendingLink())
    }

    @Test
    fun aLinkAfterATakeWorksAgain() {
        flags.savePendingLink("a")
        flags.takePendingLink()
        flags.savePendingLink("b")
        assertEquals("b", flags.takePendingLink())
    }

    @Test
    fun theTwoFlagsAreIndependent() {
        flags.requestLauncher()
        flags.savePendingLink("http://h:1/c/K7MQ3X")
        assertEquals("http://h:1/c/K7MQ3X", flags.takePendingLink())
        assertTrue(flags.takeLauncherRequest())

        flags.requestLauncher()
        flags.savePendingLink("http://h:2/c/K7MQ3X")
        assertTrue(flags.takeLauncherRequest())
        assertEquals("http://h:2/c/K7MQ3X", flags.takePendingLink())
    }

    @Test
    fun theRootIsCreatedWhenNeeded() {
        assertFalse(root.exists())
        flags.savePendingLink("x")
        assertTrue(root.isDirectory)
        File(tmp.root, "other").let { other ->
            LaunchFlags(other).requestLauncher()
            assertTrue(other.isDirectory)
        }
    }
}
