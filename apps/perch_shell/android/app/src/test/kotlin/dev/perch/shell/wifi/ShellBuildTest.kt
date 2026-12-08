package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The installed build and what a stored project needs (T-1, I-3, T-7).
 *
 * - `enum class ShellKind { GENERIC, PROJECT }`;
 * - `data class ShellBuild(val engineRev: String, val kind: ShellKind, val key: String)`;
 * - `fun parseShellBuild(shellVersionName: String): ShellBuild?`:
 *   `<flutter>-perch-<engine12>-t<key8>` is GENERIC, `-p<fp8>` is PROJECT;
 *   `engineRevOf` and `shellKeyOf` answer for both kinds;
 * - `incompatibleShellMessage(key, version, kind = GENERIC, flavor = null)`,
 *   `isShellCompatible(key, version, kind = GENERIC)`: compatible only when the
 *   kind AND the key are the installed build's;
 * - `incompatibleProjectMessage(engine, key, version, kind = GENERIC, flavor = null)`.
 *
 * Wording: when the manifest or the installed build is a project shell, the
 * message gives the commands `perch setup --shell project[ --flavor <f>]` and
 * `flutter run -d perch`, and names the needed `-p<key>`; a purely generic
 * mismatch names `-t<key>`, `flutter run -d perch` and never `--shell`.
 */
class ShellBuildTest {
    private val generic = "3.50.0-perch-371f77202a73-t49e1d99b"
    private val project = "3.50.0-perch-371f77202a73-p49e1d99b"

    @Test
    fun bothKindsParse() {
        assertEquals(ShellBuild("371f77202a73", ShellKind.GENERIC, "49e1d99b"), parseShellBuild(generic))
        assertEquals(ShellBuild("371f77202a73", ShellKind.PROJECT, "49e1d99b"), parseShellBuild(project))
        assertEquals(
            ShellBuild("cdbeda788a29", ShellKind.PROJECT, "0a1b2c3d"),
            parseShellBuild("3.38.1+hotfix.2-perch-cdbeda788a29-p0a1b2c3d"),
        )
        assertEquals("371f77202a73", engineRevOf(project))
        assertEquals("49e1d99b", shellKeyOf(project))
    }

    @Test
    fun anythingElseIsNoBuild() {
        for (name in listOf(
            "", "1.0", "3.50.0", "3.50.0-perch-371f77202a73",
            "3.50.0-perch-371f77202a73-x49e1d99b", "3.50.0-perch-371f77202a73-P49e1d99b",
            "3.50.0-perch-371f77202a73-p49e1d99", "3.50.0-perch-371f77202a73-p49e1d99bb",
            "3.50.0-perch-371f77202a73-tp49e1d99b",
        )) {
            assertNull(name, parseShellBuild(name))
        }
    }

    @Test
    fun theSameKeyOfTheOtherKindIsNeverCompatible() {
        assertTrue(isShellCompatible("49e1d99b", generic))
        assertTrue(isShellCompatible("49e1d99b", generic, ShellKind.GENERIC))
        assertTrue(isShellCompatible("49e1d99b", project, ShellKind.PROJECT))
        assertFalse(isShellCompatible("49e1d99b", project, ShellKind.GENERIC))
        assertFalse(isShellCompatible("49e1d99b", project))
        assertFalse(isShellCompatible("49e1d99b", generic, ShellKind.PROJECT))
        assertFalse(isShellCompatible("deadbeef", project, ShellKind.PROJECT))
        assertFalse(isShellCompatible(null, project, ShellKind.PROJECT))
    }

    @Test
    fun aProjectMismatchGivesTheRebuildCommands() {
        val message = incompatibleShellMessage("deadbeef", project, ShellKind.PROJECT)!!
        assertTrue(message, message.contains("-pdeadbeef"))
        assertTrue(message, message.contains("`perch setup --shell project`"))
        assertTrue(message, message.contains("`flutter run -d perch`"))
        assertFalse(message, message.contains("--flavor"))
    }

    @Test
    fun theFlavorIsInTheCommandWhenKnown() {
        val message = incompatibleShellMessage("deadbeef", project, ShellKind.PROJECT, "dev")!!
        assertTrue(message, message.contains("`perch setup --shell project --flavor dev`"))
    }

    @Test
    fun aGenericMismatchReadsDifferently() {
        val message = incompatibleShellMessage("deadbeef", generic)!!
        assertTrue(message, message.contains("-tdeadbeef"))
        assertTrue(message, message.contains("different Perch shell"))
        assertTrue(message, message.contains("flutter run -d perch"))
        assertFalse(message, message.contains("--shell"))
        assertNotEquals(message, incompatibleShellMessage("deadbeef", project, ShellKind.PROJECT))
    }

    @Test
    fun aKindMismatchWithTheSameKeyAlsoSpeaksOfTheProjectShell() {
        for (message in listOf(
            incompatibleShellMessage("49e1d99b", generic, ShellKind.PROJECT)!!,
            incompatibleShellMessage("49e1d99b", project, ShellKind.GENERIC)!!,
        )) {
            assertTrue(message, message.contains("perch setup --shell project"))
        }
    }

    @Test
    fun anUnknownProjectKeySaysRebuildWithTheCommand() {
        val message = incompatibleShellMessage(null, project, ShellKind.PROJECT, "dev")!!
        assertTrue(message, message.contains("Rebuild this project from your laptop"))
        assertTrue(message, message.contains("--shell project --flavor dev"))
    }

    @Test
    fun anotherEngineForAProjectNamesBothAndTheCommand() {
        val message = incompatibleProjectMessage(
            "aaaaaaaaaaaa", "49e1d99b", project, ShellKind.PROJECT, "dev",
        )!!
        assertTrue(message, message.contains("aaaaaaaaaaaa"))
        assertTrue(message, message.contains("371f77202a73"))
        assertTrue(message, message.contains("--shell project --flavor dev"))
        assertNull(incompatibleProjectMessage("371f77202a73", "49e1d99b", project, ShellKind.PROJECT))
    }
}
