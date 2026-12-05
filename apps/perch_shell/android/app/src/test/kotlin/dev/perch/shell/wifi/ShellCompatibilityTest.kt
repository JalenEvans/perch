package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Whether a stored project can boot in the installed generic shell (a project
 * cached while an older or other-project shell was installed expects other
 * native plugin versions and crashes with ClassNotFoundException).
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM, `ModeResolver.kt` or any
 * file of the package):
 * - `fun incompatibleShellMessage(manifestShellKey: String?, shellVersionName:
 *   String): String?`: null when the project can boot, else what to tell the
 *   user. Compatible exactly when `manifestShellKey` is not null and equals
 *   `shellKeyOf(shellVersionName)`;
 *   - a different key (including a shell version name with no key at all, which
 *     cannot be checked): a message containing `different Perch shell`,
 *     `native plugins` and `flutter run -d perch`;
 *   - an unknown key (null): a message containing `Rebuild this project from
 *     your laptop` (and not the text of the mismatch, which would be wrong);
 * - `fun isShellCompatible(manifestShellKey: String?, shellVersionName: String):
 *   Boolean` is `incompatibleShellMessage(...) == null`;
 * - `fun incompatibleEngineMessage(manifestEngineRev: String?, shellVersionName:
 *   String): String?`: null when the project's engine equals
 *   `engineRevOf(shellVersionName)`; else `This project needs Flutter engine
 *   <manifest's>; this Perch is for <the shell's, or `an unknown engine`>.`
 *   (the text `openProject` shows); an unknown (null) engine says `Flutter
 *   engine` too;
 * - `fun incompatibleProjectMessage(manifestEngineRev: String?, manifestShellKey:
 *   String?, shellVersionName: String): String?`: what the launcher says about
 *   a stored project: the engine message first (another engine needs another
 *   Flutter, a rebuild of the shell cannot help), else the shell-key message,
 *   else null.
 */
class ShellCompatibilityTest {
    private val shell = "3.50.0-perch-371f77202a73-t49e1d99b"

    @Test
    fun theSameKeyBoots() {
        assertNull(incompatibleShellMessage("49e1d99b", shell))
        assertTrue(isShellCompatible("49e1d99b", shell))
    }

    @Test
    fun aDifferentKeyTellsToRunFlutterRun() {
        val message = incompatibleShellMessage("deadbeef", shell)
        assertNotNull(message)
        assertTrue(message!!, message.contains("different Perch shell"))
        assertTrue(message, message.contains("native plugins"))
        assertTrue(message, message.contains("flutter run -d perch"))
        assertEquals(false, isShellCompatible("deadbeef", shell))
    }

    @Test
    fun anUnknownKeyTellsToRebuildFromTheLaptop() {
        val message = incompatibleShellMessage(null, shell)
        assertNotNull(message)
        assertTrue(message!!, message.contains("Rebuild this project from your laptop"))
        assertTrue(message, !message.contains("different Perch shell"))
        assertEquals(false, isShellCompatible(null, shell))
    }

    @Test
    fun aShellWithNoKeyCannotBeChecked() {
        for (name in listOf("", "1.0", "3.50.0-perch-371f77202a73")) {
            val message = incompatibleShellMessage("49e1d99b", name)
            assertNotNull(name, message)
            assertTrue(message!!, message.contains("different Perch shell"))
        }
    }

    @Test
    fun theKeyIsComparedWholeAndExactly() {
        for (key in listOf("49e1d99c", "49e1d99", "149e1d99b", "49E1D99B", "")) {
            assertEquals(key, false, isShellCompatible(key, shell))
        }
    }

    @Test
    fun theEngineOfTheProjectMustBeTheShells() {
        assertNull(incompatibleEngineMessage("371f77202a73", shell))
        val message = incompatibleEngineMessage("aaaaaaaaaaaa", shell)!!
        assertEquals(
            "This project needs Flutter engine aaaaaaaaaaaa; this Perch is for 371f77202a73.",
            message,
        )
    }

    @Test
    fun aShellWithNoEngineIsAnUnknownEngine() {
        assertEquals(
            "This project needs Flutter engine 371f77202a73; this Perch is for an unknown engine.",
            incompatibleEngineMessage("371f77202a73", "1.0"),
        )
    }

    @Test
    fun anUnknownProjectEngineIsNotCompatible() {
        val message = incompatibleEngineMessage(null, shell)
        assertNotNull(message)
        assertTrue(message!!, message.contains("Flutter engine"))
    }

    @Test
    fun theProjectMessageIsTheEngineOneFirst() {
        assertNull(incompatibleProjectMessage("371f77202a73", "49e1d99b", shell))
        assertEquals(
            incompatibleEngineMessage("aaaaaaaaaaaa", shell),
            incompatibleProjectMessage("aaaaaaaaaaaa", "49e1d99b", shell),
        )
        assertEquals(
            incompatibleEngineMessage("aaaaaaaaaaaa", shell),
            incompatibleProjectMessage("aaaaaaaaaaaa", "deadbeef", shell),
        )
        assertEquals(
            incompatibleShellMessage("deadbeef", shell),
            incompatibleProjectMessage("371f77202a73", "deadbeef", shell),
        )
        assertEquals(
            incompatibleShellMessage(null, shell),
            incompatibleProjectMessage("371f77202a73", null, shell),
        )
    }

    @Test
    fun theEngineDoesNotMatterHere() {
        assertTrue(isShellCompatible("49e1d99b", "3.10.6-perch-cdbeda788a29-t49e1d99b"))
    }
}
