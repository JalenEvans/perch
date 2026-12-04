package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Shake-to-open-the-launcher (`wifi/ShakeDetector.kt`): pure logic over
 * accelerometer samples (the sensor listener of the activity just forwards
 * them).
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM):
 * - `class ShakeDetector(thresholdG: Double = 2.7, peaksNeeded: Int = 3,
 *   windowNanos: Long = 1_000_000_000L, cooldownNanos: Long = 2_000_000_000L)`
 *   with `fun onSample(x: Float, y: Float, z: Float, timestampNanos: Long):
 *   Boolean` and `fun reset()`;
 * - samples are in m/s^2 as Android reports them (gravity included, 9.80665
 *   m/s^2 is 1 g); the force is the length of (x, y, z) in g;
 * - a PEAK is a sample whose force is above [thresholdG] while the one before
 *   it was not (a rising edge: shaking hard for half a second without letting
 *   go is one peak); the very first sample counts as having a calm one before;
 * - `onSample` returns true on the sample that completes a shake: the
 *   [peaksNeeded]-th peak with the first of those peaks no more than
 *   [windowNanos] ago (a sliding window: older peaks fall out), and no shake
 *   within [cooldownNanos] after the previous one;
 * - after a shake the detector forgets its peaks, and for [cooldownNanos] it
 *   returns false and ignores peaks (they don't count towards the next shake);
 * - `reset()` forgets peaks and the cooldown.
 */
class ShakeDetectorTest {
    private val g = 9.80665f
    private val stepMs = 20L

    /** A sample of [forceG] along z. */
    private fun feed(detector: ShakeDetector, forceG: Double, atMs: Long): Boolean =
        detector.onSample(0f, 0f, (forceG * g).toFloat(), atMs * 1_000_000L)

    /**
     * A 50 Hz stream from 0 to [untilMs]: calm (1 g) except at the times in
     * [peakAtMs], where it is [peakG]. Returns the times (ms) at which the
     * detector said "shake".
     */
    private fun stream(
        detector: ShakeDetector,
        peakAtMs: List<Long>,
        untilMs: Long = (peakAtMs.maxOrNull() ?: 0L) + 200,
        peakG: Double = 3.5,
    ): List<Long> {
        val shakes = mutableListOf<Long>()
        var t = 0L
        while (t <= untilMs) {
            val force = if (t in peakAtMs) peakG else 1.0
            if (feed(detector, force, t)) shakes.add(t)
            t += stepMs
        }
        return shakes
    }

    @Test
    fun threeQuickPeaksAreAShake() {
        assertEquals(listOf(800L), stream(ShakeDetector(), listOf(200, 500, 800)))
    }

    @Test
    fun itFiresOnTheThirdPeakNotBefore() {
        val detector = ShakeDetector()
        assertFalse(feed(detector, 1.0, 0))
        assertFalse(feed(detector, 3.5, 100))
        assertFalse(feed(detector, 1.0, 200))
        assertFalse(feed(detector, 3.5, 300))
        assertFalse(feed(detector, 1.0, 400))
        assertTrue(feed(detector, 3.5, 500))
    }

    @Test
    fun twoPeaksAreNotAShake() {
        assertEquals(emptyList<Long>(), stream(ShakeDetector(), listOf(200, 500), untilMs = 5_000))
    }

    @Test
    fun aSingleBigJoltIsNotAShake() {
        assertEquals(emptyList<Long>(), stream(ShakeDetector(), listOf(200), peakG = 12.0, untilMs = 3_000))
    }

    @Test
    fun restingAndCarryingNeverShake() {
        val detector = ShakeDetector()
        var t = 0L
        while (t < 10_000) {
            // 1 g with a little wobble and the phone tilted.
            val x = (Math.sin(t / 300.0) * 0.8).toFloat()
            assertFalse(detector.onSample(x, 3f, 9.3f, t * 1_000_000L))
            t += stepMs
        }
    }

    @Test
    fun peaksTooFarApartAreNotAShake() {
        // 0.75 s apart: three peaks span 1.5 s.
        assertEquals(emptyList<Long>(), stream(ShakeDetector(), listOf(200, 960, 1720), untilMs = 3_000))
    }

    @Test
    fun threePeaksJustInsideTheWindowAreAShake() {
        assertEquals(listOf(1080L), stream(ShakeDetector(), listOf(200, 640, 1080)))
    }

    @Test
    fun threePeaksJustOutsideTheWindowAreNot() {
        assertEquals(emptyList<Long>(), stream(ShakeDetector(), listOf(200, 740, 1300), untilMs = 3_000))
    }

    @Test
    fun theWindowSlides() {
        // 200, 700, 1400, 1600: the first falls out; 700, 1400, 1600 span 0.9 s.
        assertEquals(listOf(1600L), stream(ShakeDetector(), listOf(200, 700, 1400, 1600)))
    }

    @Test
    fun anOldPeakDoesNotCountForever() {
        // One early peak, a long calm, then two peaks: only two in any window.
        assertEquals(
            emptyList<Long>(),
            stream(ShakeDetector(), listOf(200, 5_000, 5_300), untilMs = 6_000),
        )
    }

    @Test
    fun aPeakNeedsToBeAboveTheThreshold() {
        assertEquals(
            emptyList<Long>(),
            stream(ShakeDetector(), listOf(200, 400, 600, 800), peakG = 2.5, untilMs = 2_000),
        )
        assertEquals(
            listOf(600L),
            stream(ShakeDetector(), listOf(200, 400, 600), peakG = 2.8),
        )
    }

    @Test
    fun theForceUsesAllThreeAxes() {
        val detector = ShakeDetector()
        // Each peak is 3 g spread over x, y and z: (1.8, 1.8, 1.8) g = 3.12 g.
        val peak = 1.8f * g
        var fired = false
        var t = 0L
        for (n in 0 until 3) {
            fired = detector.onSample(0f, 0f, g, t * 1_000_000L)
            t += 100
            fired = detector.onSample(peak, -peak, peak, t * 1_000_000L)
            t += 100
        }
        assertTrue(fired)
    }

    @Test
    fun negativeAxesCountToo() {
        val detector = ShakeDetector()
        var fired = false
        var t = 0L
        repeat(3) {
            detector.onSample(0f, 0f, g, t * 1_000_000L)
            t += 100
            fired = detector.onSample(-3.5f * g, 0f, 0f, t * 1_000_000L)
            t += 100
        }
        assertTrue(fired)
    }

    @Test
    fun holdingAHardShakeIsOnePeak() {
        val detector = ShakeDetector()
        var fired = false
        var t = 0L
        feed(detector, 1.0, t)
        // Half a second above the threshold without a calm sample between.
        repeat(25) {
            t += stepMs
            if (feed(detector, 3.5, t)) fired = true
        }
        assertFalse(fired)
    }

    @Test
    fun aCalmSampleBetweenSeparatesTwoPeaks() {
        val detector = ShakeDetector()
        var fired = false
        var t = 0L
        repeat(3) {
            feed(detector, 1.0, t)
            t += 100
            fired = feed(detector, 3.5, t)
            t += 100
        }
        assertTrue(fired)
    }

    @Test
    fun theFirstSampleCanBeAPeak() {
        val detector = ShakeDetector()
        assertFalse(feed(detector, 3.5, 0))
        feed(detector, 1.0, 100)
        assertFalse(feed(detector, 3.5, 200))
        feed(detector, 1.0, 300)
        assertTrue(feed(detector, 3.5, 400))
    }

    // -- cooldown ----------------------------------------------------------

    @Test
    fun noSecondShakeDuringTheCooldown() {
        // A shake at 800 ms, three more peaks right after, within 2 s.
        val shakes = stream(
            ShakeDetector(),
            listOf(200, 500, 800, 1000, 1200, 1400),
            untilMs = 2_000,
        )
        assertEquals(listOf(800L), shakes)
    }

    @Test
    fun aShakeAfterTheCooldownCounts() {
        val shakes = stream(
            ShakeDetector(),
            listOf(200, 500, 800, 3_200, 3_500, 3_800),
        )
        assertEquals(listOf(800L, 3_800L), shakes)
    }

    @Test
    fun peaksDuringTheCooldownDoNotCountTowardsTheNextShake() {
        // Two peaks inside the cooldown, then one just after it ends: that is
        // one peak for the new shake, not three.
        val shakes = stream(
            ShakeDetector(),
            listOf(200, 500, 800, 1_200, 1_500, 2_900),
            untilMs = 4_000,
        )
        assertEquals(listOf(800L), shakes)
    }

    @Test
    fun afterAShakeThePeaksAreForgotten() {
        // Peaks 200, 500, 800 fire; 3.2 s later two peaks are not enough even
        // though they would complete a window with the old ones if kept.
        val shakes = stream(
            ShakeDetector(),
            listOf(200, 500, 800, 3_200, 3_500),
            untilMs = 5_000,
        )
        assertEquals(listOf(800L), shakes)
    }

    @Test
    fun resetForgetsPeaksAndTheCooldown() {
        val detector = ShakeDetector()
        assertEquals(listOf(800L), stream(detector, listOf(200, 500, 800)))
        detector.reset()
        // Timestamps start again from zero after a reset.
        assertEquals(listOf(800L), stream(detector, listOf(200, 500, 800)))
    }

    @Test
    fun resetForgetsPartialPeaks() {
        val detector = ShakeDetector()
        feed(detector, 1.0, 0)
        feed(detector, 3.5, 100)
        feed(detector, 1.0, 200)
        feed(detector, 3.5, 300)
        detector.reset()
        feed(detector, 1.0, 400)
        assertFalse(feed(detector, 3.5, 500))
    }

    // -- configuration -----------------------------------------------------

    @Test
    fun theLimitsAreConfigurable() {
        val firm = ShakeDetector(thresholdG = 4.0, peaksNeeded = 2, windowNanos = 500_000_000L, cooldownNanos = 100_000_000L)
        assertEquals(
            emptyList<Long>(),
            stream(firm, listOf(200, 400), peakG = 3.5, untilMs = 1_000),
        )
        val quick = ShakeDetector(thresholdG = 4.0, peaksNeeded = 2, windowNanos = 500_000_000L, cooldownNanos = 100_000_000L)
        assertEquals(listOf(400L), stream(quick, listOf(200, 400), peakG = 4.5))
    }

    @Test
    fun theDefaultsAreTheDocumentedOnes() {
        // 2.7 g: just below does nothing, just above counts.
        assertEquals(emptyList<Long>(), stream(ShakeDetector(), listOf(200, 400, 600), peakG = 2.65, untilMs = 1_500))
        assertEquals(listOf(600L), stream(ShakeDetector(), listOf(200, 400, 600), peakG = 2.75))
        // 1 s window: 0.48 s apart fits, 0.56 s apart does not.
        assertEquals(listOf(1_160L), stream(ShakeDetector(), listOf(200, 680, 1_160)))
        assertEquals(emptyList<Long>(), stream(ShakeDetector(), listOf(200, 760, 1_320), untilMs = 3_000))
    }
}
