package dev.perch.shell.wifi

/**
 * When the shell may keep the screen on: only while in contact with `perch
 * serve` (paired, and a successful exchange within [windowMs]), so a paired phone that
 * left the laptop's network, or a laptop that went away, does not stay lit all
 * night. Pure JVM; [now] is epoch milliseconds. Thread-safe.
 */
class ScreenAwakePolicy(private val now: () -> Long, val windowMs: Long = 120_000) {
    private var paired = false
    private var lastContact: Long? = null

    /**
     * Becoming paired counts as a contact (the pairing answer just came);
     * un-pairing forgets every contact. The same value again changes nothing.
     */
    @Synchronized
    fun setPaired(paired: Boolean) {
        if (paired == this.paired) return
        this.paired = paired
        lastContact = if (paired) now() else null
    }

    /** A successful exchange with `perch serve` just happened (ignored unpaired). */
    @Synchronized
    fun contact() {
        if (paired) lastContact = now()
    }

    /** A network error or an unexpected answer: never a contact. */
    @Synchronized
    fun failure() {
        // Deliberately nothing: only the lapse of contact ends the awake time.
    }

    /** Paired and the last contact is at most [windowMs] old. */
    fun isAwake(): Boolean = awakeForMs() != null

    /** Null when not awake, else the milliseconds left before it stops being. */
    @Synchronized
    fun awakeForMs(): Long? {
        if (!paired) return null
        val last = lastContact ?: return null
        val age = (now() - last).coerceAtLeast(0)
        return if (age <= windowMs) windowMs - age else null
    }
}
