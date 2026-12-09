package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * Replacing the extracted kernel without ever leaving a marker that vouches
 * for a kernel that is not there (SF1).
 *
 * - `const val SWAP_PENDING = "pending"`: the marker while the kernel file is
 *   being replaced; never a kernel id;
 * - `interface SwapMarker { fun read(): String?; fun write(value: String);
 *   fun delete() }` and `class FileSwapMarker(file: File) : SwapMarker` (read:
 *   null without the file, else its text trimmed);
 * - `fun performSwap(plan: BootPlan, marker: SwapMarker, copy: () -> Unit,
 *   restore: () -> Unit): BootPlan`, deciding with `swapAction`:
 *   - COPY: marker = SWAP_PENDING, then `copy()`, then marker = the kernel id;
 *   - RESTORE: marker = SWAP_PENDING, then `restore()`, then the marker is
 *     deleted;
 *   - KEEP and NONE touch nothing;
 *   - it never throws an Exception. It returns the plan that really boots:
 *     [plan] on success, else the own-build plan (so nothing registered with it
 *     claims the project runs), leaving the marker pending (or untouched when
 *     it could not be written, in which case nothing is copied).
 */
class KernelSwapTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private val own = BootPlan(BootSource.OwnBuild, null, null, null)
    private val wifi = BootPlan(BootSource.Wifi("p1"), File("kernel"), null, "wifi:p1:2:abc:7")
    private val adb = BootPlan(BootSource.Adb, File("kernel"), null, "adb:5:7")

    private val log = mutableListOf<String>()

    private inner class FakeMarker(var value: String? = null, var failOn: String? = null) : SwapMarker {
        override fun read(): String? = value

        override fun write(value: String) {
            if (value == failOn) throw IOException("disk full")
            log.add("write $value")
            this.value = value
        }

        override fun delete() {
            log.add("delete")
            value = null
        }
    }

    private fun swap(
        plan: BootPlan,
        marker: SwapMarker,
        copy: () -> Unit = { log.add("copy") },
        restore: () -> Unit = { log.add("restore") },
    ) = performSwap(plan, marker, copy, restore)

    @Test
    fun pendingIsNeverAKernelIdAndAlwaysRedone() {
        assertEquals("pending", SWAP_PENDING)
        assertNotEquals(SWAP_PENDING, wifi.kernelId)
        assertEquals(SwapAction.COPY, swapAction(wifi, SWAP_PENDING))
        assertEquals(SwapAction.COPY, swapAction(adb, SWAP_PENDING))
        assertEquals(SwapAction.RESTORE, swapAction(own, SWAP_PENDING))
    }

    @Test
    fun aCopyIsPendingUntilItIsDone() {
        val marker = FakeMarker("adb:1:1")
        assertEquals(wifi, swap(wifi, marker))
        assertEquals(listOf("write pending", "copy", "write ${wifi.kernelId}"), log)
    }

    @Test
    fun aFailedCopyStaysPendingAndBootsAsTheOwnBuild() {
        val marker = FakeMarker(null)
        assertEquals(own, swap(wifi, marker, copy = { throw IOException("no space") }))
        assertEquals(SWAP_PENDING, marker.value)
        // The next start copies again instead of keeping a half-done swap.
        log.clear()
        assertEquals(wifi, swap(wifi, marker))
        assertEquals(wifi.kernelId, marker.value)
    }

    @Test
    fun aFailedCopyOfANewRevisionDoesNotKeepTheOldMarker() {
        val marker = FakeMarker("wifi:p1:1:old:7")
        swap(wifi, marker, copy = { throw IllegalStateException("boom") })
        assertEquals(SWAP_PENDING, marker.value)
        assertEquals(SwapAction.RESTORE, swapAction(own, marker.value))
    }

    @Test
    fun aRestoreIsPendingUntilItIsDone() {
        val marker = FakeMarker("adb:5:7")
        assertEquals(own, swap(own, marker))
        assertEquals(listOf("write pending", "restore", "delete"), log)
        assertNull(marker.value)
    }

    @Test
    fun aFailedRestoreStaysPendingAndIsTriedAgain() {
        val marker = FakeMarker("adb:5:7")
        assertEquals(own, swap(own, marker, restore = { throw IOException("no") }))
        assertEquals(SWAP_PENDING, marker.value)
        // A source whose id was the marker before is copied again, not kept.
        assertEquals(SwapAction.COPY, swapAction(adb, marker.value))
    }

    @Test
    fun keepAndNoneTouchNothing() {
        assertEquals(wifi, swap(wifi, FakeMarker(wifi.kernelId)))
        assertEquals(own, swap(own, FakeMarker(null)))
        assertEquals(emptyList<String>(), log)
    }

    @Test
    fun withoutAPendingMarkerNothingIsCopied() {
        val marker = FakeMarker(null, failOn = SWAP_PENDING)
        assertEquals(own, swap(wifi, marker))
        assertEquals(emptyList<String>(), log)
    }

    @Test
    fun aFailedFinalWriteStaysPending() {
        val marker = FakeMarker(null, failOn = wifi.kernelId)
        assertEquals(own, swap(wifi, marker))
        assertEquals(SWAP_PENDING, marker.value)
    }

    @Test
    fun theFileMarker() {
        val file = File(tmp.root, "marker")
        val marker = FileSwapMarker(file)
        assertNull(marker.read())
        marker.write("wifi:p1:2:abc:7")
        assertEquals("wifi:p1:2:abc:7", marker.read())
        file.writeText("pending\n")
        assertEquals("pending", marker.read())
        marker.delete()
        assertNull(marker.read())
        marker.delete()
    }
}
