package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * `NetworkGate` (`wifi/LauncherClient.kt` or its own file): "a request may
 * start only when the app is resumed AND the network is available". Right
 * after the shell restarts itself Android keeps the app off the network for a
 * moment; a request fired then can reach the server and lose its answer (the
 * device bug the pairing retry also covers). Pure JVM; the Android bits (the
 * lifecycle and `ConnectivityManager`) are the two lambdas.
 *
 * - `NetworkGate(isResumed: () -> Boolean, isNetworkAvailable: () -> Boolean,
 *   now: () -> Long = System::currentTimeMillis, sleep: (Long) -> Unit = {
 *   Thread.sleep(it) }, pollMs: Long = 50)`;
 * - `canStart(): Boolean`: both lambdas say true (asked fresh each time);
 * - `awaitReady(timeoutMs: Long): Boolean`: true as soon as `canStart()`
 *   (without sleeping when it already is); otherwise it sleeps `pollMs` at a
 *   time (never more) and asks again, and gives up with false once `timeoutMs`
 *   have passed on `now()` (a timeout of 0 or less never sleeps). It never
 *   sleeps after it has become ready.
 */
class NetworkGateTest {
    private class Clock {
        var now = 1_000L
        val slept = mutableListOf<Long>()
        fun sleep(ms: Long) {
            slept.add(ms)
            now += ms
        }
    }

    private fun gate(
        clock: Clock,
        resumed: () -> Boolean = { true },
        network: () -> Boolean = { true },
        pollMs: Long = 50,
    ) = NetworkGate(resumed, network, now = { clock.now }, sleep = clock::sleep, pollMs = pollMs)

    @Test
    fun canStartNeedsBoth() {
        val clock = Clock()
        for ((resumed, network, expected) in listOf(
            Triple(true, true, true),
            Triple(true, false, false),
            Triple(false, true, false),
            Triple(false, false, false),
        )) {
            assertEquals("resumed=$resumed network=$network", expected, gate(clock, { resumed }, { network }).canStart())
        }
    }

    @Test
    fun canStartAsksFreshEachTime() {
        val clock = Clock()
        var network = false
        val g = gate(clock, network = { network })
        assertFalse(g.canStart())
        network = true
        assertTrue(g.canStart())
        network = false
        assertFalse(g.canStart())
    }

    @Test
    fun readyAtOnceNeverSleeps() {
        val clock = Clock()
        assertTrue(gate(clock).awaitReady(10_000))
        assertEquals(emptyList<Long>(), clock.slept)
    }

    @Test
    fun itWaitsUntilTheNetworkComes() {
        val clock = Clock()
        val g = gate(clock, network = { clock.now >= 1_200 })
        assertTrue(g.awaitReady(10_000))
        assertEquals(listOf(50L, 50L, 50L, 50L), clock.slept)
    }

    @Test
    fun itWaitsUntilTheAppIsResumed() {
        val clock = Clock()
        val g = gate(clock, resumed = { clock.now >= 1_100 })
        assertTrue(g.awaitReady(10_000))
        assertEquals(2, clock.slept.size)
    }

    @Test
    fun bothMustHoldAtTheSameTime() {
        val clock = Clock()
        // resumed only while the network is down, then the network, never both
        val g = gate(
            clock,
            resumed = { clock.now < 1_300 },
            network = { clock.now >= 1_300 },
        )
        assertFalse(g.awaitReady(1_000))
    }

    @Test
    fun itGivesUpAtTheTimeout() {
        val clock = Clock()
        val g = gate(clock, network = { false })
        assertFalse(g.awaitReady(500))
        val total = clock.slept.sum()
        assertTrue("waited $total ms", total in 500..550)
        assertTrue(clock.slept.all { it in 1..50 })
    }

    @Test
    fun aTimeoutOfZeroOrLessNeverSleeps() {
        val clock = Clock()
        assertFalse(gate(clock, network = { false }).awaitReady(0))
        assertFalse(gate(clock, network = { false }).awaitReady(-5))
        assertEquals(emptyList<Long>(), clock.slept)
    }

    @Test
    fun aTimeoutOfZeroStillLetsAReadyGateThrough() {
        val clock = Clock()
        assertTrue(gate(clock).awaitReady(0))
    }

    @Test
    fun thePollIntervalIsConfigurable() {
        val clock = Clock()
        val g = gate(clock, network = { clock.now >= 1_100 }, pollMs = 10)
        assertTrue(g.awaitReady(10_000))
        assertEquals(List(10) { 10L }, clock.slept)
    }

    @Test
    fun theLastSleepIsNotLongerThanWhatIsLeft() {
        val clock = Clock()
        val g = gate(clock, network = { false }, pollMs = 300)
        assertFalse(g.awaitReady(500))
        assertTrue("slept ${clock.slept}", clock.slept.sum() in 500..600)
        assertTrue(clock.slept.all { it <= 300 })
    }

    @Test
    fun itAsksAgainOnEveryCall() {
        val clock = Clock()
        var network = true
        val g = gate(clock, network = { network })
        assertTrue(g.awaitReady(1_000))
        network = false
        assertFalse(g.awaitReady(100))
        network = true
        assertTrue(g.awaitReady(100))
    }

    @Test
    fun theDefaultsUseTheRealClock() {
        assertTrue(NetworkGate({ true }, { true }).awaitReady(1_000))
        val started = System.nanoTime()
        assertFalse(NetworkGate({ true }, { false }, pollMs = 20).awaitReady(200))
        val ms = (System.nanoTime() - started) / 1_000_000
        assertTrue("took $ms ms", ms in 190..3_000)
    }
}
