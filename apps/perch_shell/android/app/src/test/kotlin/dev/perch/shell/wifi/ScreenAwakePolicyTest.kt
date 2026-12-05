package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * When the shell may keep the screen on (`wifi/ScreenAwakePolicy.kt`): only
 * while a session is live, so a paired phone that left the laptop's network
 * (or a laptop that went away) does not stay lit all night.
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM):
 * - `class ScreenAwakePolicy(now: () -> Long, val windowMs: Long = 120_000)`
 *   (`now` in epoch milliseconds):
 *   - `fun setPaired(paired: Boolean)`: becoming paired counts as a contact at
 *     that moment (the pairing answer just came); un-pairing forgets every
 *     contact, so pairing again starts afresh; setting the value it already
 *     has changes nothing (it is not a contact);
 *   - `fun contact()`: a SUCCESSFUL exchange with `perch serve` (a poll
 *     response or 204, a status post, a sync) just happened; it is ignored
 *     while not paired;
 *   - `fun failure()`: a network error or an unexpected answer; it is never a
 *     contact and changes nothing;
 *   - `fun isAwake(): Boolean`: paired AND the last contact is at most
 *     [windowMs] old (exactly [windowMs] is still awake, one millisecond more
 *     is not);
 *   - `fun awakeForMs(): Long?`: null when not awake, else the milliseconds
 *     left before it stops being awake (a caller re-checks then): `windowMs -
 *     age`.
 */
class ScreenAwakePolicyTest {
    private var time = 1_000_000L
    private val policy = ScreenAwakePolicy({ time })

    @Test
    fun theWindowIsTwoMinutes() {
        assertEquals(120_000L, policy.windowMs)
    }

    @Test
    fun notPairedIsNeverAwake() {
        assertFalse(policy.isAwake())
        policy.contact()
        assertFalse(policy.isAwake())
        assertNull(policy.awakeForMs())
    }

    @Test
    fun pairingAwakesIt() {
        policy.setPaired(true)
        assertTrue(policy.isAwake())
    }

    @Test
    fun withoutContactItLapsesAfterTheWindow() {
        policy.setPaired(true)
        time += 120_000
        assertTrue("exactly the window is still awake", policy.isAwake())
        time += 1
        assertFalse(policy.isAwake())
        assertNull(policy.awakeForMs())
    }

    @Test
    fun contactKeepsItAwake() {
        policy.setPaired(true)
        repeat(10) {
            time += 100_000
            assertTrue(policy.isAwake())
            policy.contact()
        }
        time += 100_000
        assertTrue(policy.isAwake())
    }

    @Test
    fun regainedContactAwakesItAgain() {
        policy.setPaired(true)
        time += 5 * 60_000
        assertFalse(policy.isAwake())
        policy.contact()
        assertTrue(policy.isAwake())
        time += 119_000
        assertTrue(policy.isAwake())
    }

    @Test
    fun failuresAreNotContact() {
        policy.setPaired(true)
        time += 100_000
        policy.failure()
        time += 30_000
        assertFalse("100 s + 30 s since the last contact", policy.isAwake())
        policy.failure()
        assertFalse(policy.isAwake())
    }

    @Test
    fun aFailureDoesNotCancelARecentContact() {
        policy.setPaired(true)
        time += 10_000
        policy.contact()
        time += 10_000
        policy.failure()
        assertTrue(policy.isAwake())
        assertEquals(110_000L, policy.awakeForMs())
    }

    @Test
    fun unpairingEndsItAndForgetsContacts() {
        policy.setPaired(true)
        policy.setPaired(false)
        assertFalse(policy.isAwake())
        policy.contact()
        assertFalse(policy.isAwake())
        time += 60_000
        policy.setPaired(true)
        assertTrue(policy.isAwake())
        assertEquals(120_000L, policy.awakeForMs())
    }

    @Test
    fun settingTheSamePairedValueIsNotAContact() {
        policy.setPaired(true)
        time += 100_000
        policy.setPaired(true)
        time += 30_000
        assertFalse(policy.isAwake())
    }

    @Test
    fun awakeForTheTimeLeft() {
        policy.setPaired(true)
        assertEquals(120_000L, policy.awakeForMs())
        time += 30_000
        assertEquals(90_000L, policy.awakeForMs())
        policy.contact()
        assertEquals(120_000L, policy.awakeForMs())
    }

    @Test
    fun aCustomWindow() {
        val short = ScreenAwakePolicy({ time }, windowMs = 1_000)
        short.setPaired(true)
        time += 1_000
        assertTrue(short.isAwake())
        time += 1
        assertFalse(short.isAwake())
    }

    @Test
    fun aClockThatGoesBackwardsDoesNotBreakIt() {
        policy.setPaired(true)
        time -= 5_000
        assertTrue(policy.isAwake())
    }
}
