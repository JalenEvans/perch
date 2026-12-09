package dev.perch.shell.wifi

import java.io.IOException
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The VM service URI of this process, and telling perch serve about it (A3).
 * Android's log rotates, so the one "listening on" line is read once.
 *
 * - `class VmServiceUriCache(readLines: () -> Iterable<String>)` with
 *   `fun get(): String?`: one read per call until a URI is found
 *   (`lastVmServiceUri`), then that URI for ever, without reading again. An
 *   exception from the source is "not found yet". It never waits. The app keeps
 *   ONE instance per process;
 * - `class StatusAnnouncer(status: () -> DeviceStatus?, post: (DeviceStatus) ->
 *   Unit)` with `fun announce(): Boolean` (true once it has been posted) and
 *   `fun reset()` (after a network error): a null status posts nothing and is
 *   not "sent" (the next call tries again); once sent, nothing is posted until
 *   `reset()`; a throwing post propagates and is not "sent".
 */
class StatusAnnouncerTest {
    private val line = "The Dart VM service is listening on http://192.168.1.20:4000/ab=/"
    private val uri = "http://192.168.1.20:4000/ab=/"

    @Test
    fun theUriIsReadOnceAndKept() {
        var reads = 0
        var log = listOf("other", line)
        val cache = VmServiceUriCache { reads++; log }
        assertEquals(uri, cache.get())
        log = emptyList() // rotated away
        assertEquals(uri, cache.get())
        assertEquals(uri, cache.get())
        assertEquals(1, reads)
    }

    @Test
    fun untilItIsThereEveryCallLooksAgain() {
        var reads = 0
        var log = listOf("nothing yet")
        val cache = VmServiceUriCache { reads++; log }
        assertNull(cache.get())
        assertNull(cache.get())
        assertEquals(2, reads)
        log = listOf(line)
        assertEquals(uri, cache.get())
        assertEquals(3, reads)
    }

    @Test
    fun anUnreadableLogIsNotFoundYet() {
        var broken = true
        val cache = VmServiceUriCache { if (broken) throw IOException("no logcat") else listOf(line) }
        assertNull(cache.get())
        broken = false
        assertEquals(uri, cache.get())
    }

    private val running = DeviceStatus("p", 1, DeviceState.RUNNING, vmServiceUri = uri)

    @Test
    fun aMissingStatusIsNotSent() {
        var status: DeviceStatus? = null
        val posted = mutableListOf<DeviceStatus>()
        val announcer = StatusAnnouncer({ status }) { posted.add(it) }
        assertFalse(announcer.announce())
        assertFalse(announcer.announce())
        status = running
        assertTrue(announcer.announce())
        assertTrue(announcer.announce())
        assertEquals(listOf(running), posted)
    }

    @Test
    fun resetSendsAgain() {
        val posted = mutableListOf<DeviceStatus>()
        val announcer = StatusAnnouncer({ running }) { posted.add(it) }
        announcer.announce()
        announcer.reset()
        announcer.announce()
        assertEquals(listOf(running, running), posted)
    }

    @Test
    fun aFailedPostIsNotSent() {
        var fail = true
        var posts = 0
        val announcer = StatusAnnouncer({ running }) { posts++; if (fail) throw IOException("down") }
        try {
            announcer.announce()
            fail("expected the IOException")
        } catch (e: IOException) {
            // the caller backs off
        }
        fail = false
        assertTrue(announcer.announce())
        assertEquals(2, posts)
    }
}
