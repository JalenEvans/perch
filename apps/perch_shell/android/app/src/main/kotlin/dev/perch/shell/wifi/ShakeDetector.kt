package dev.perch.shell.wifi

import kotlin.math.sqrt

/**
 * Shake-to-open-the-launcher, over accelerometer samples (m/s^2, gravity
 * included). A peak is a sample above [thresholdG] after one that was not; a
 * shake is [peaksNeeded] peaks within [windowNanos] (inclusive). After a shake
 * the peaks are forgotten and, for [cooldownNanos], peaks are ignored.
 */
class ShakeDetector(
    private val thresholdG: Double = 2.7,
    private val peaksNeeded: Int = 3,
    private val windowNanos: Long = 1_000_000_000L,
    private val cooldownNanos: Long = 2_000_000_000L,
) {
    private val peaks = ArrayDeque<Long>()
    private var wasAbove = false
    private var lastShake: Long? = null

    /** Feeds one sample; true when it completes a shake. */
    fun onSample(x: Float, y: Float, z: Float, timestampNanos: Long): Boolean {
        val force = sqrt(x.toDouble() * x + y.toDouble() * y + z.toDouble() * z) / STANDARD_GRAVITY
        val above = force > thresholdG
        val rising = above && !wasAbove
        wasAbove = above
        if (!rising) return false

        val last = lastShake
        if (last != null && timestampNanos - last < cooldownNanos) return false

        while (peaks.isNotEmpty() && timestampNanos - peaks.first() > windowNanos) {
            peaks.removeFirst()
        }
        peaks.addLast(timestampNanos)
        if (peaks.size < peaksNeeded) return false
        peaks.clear()
        lastShake = timestampNanos
        return true
    }

    /** Forgets the peaks and the cooldown. */
    fun reset() {
        peaks.clear()
        wasAbove = false
        lastShake = null
    }

    private companion object {
        const val STANDARD_GRAVITY = 9.80665
    }
}
