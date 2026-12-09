package dev.perch.shell.wifi

/**
 * This process's VM service URI, from its own log ([readLines]). Android's
 * log rotates, so the one "listening on" line may soon be gone: every [get]
 * reads once until a URI is found, then keeps it for good without reading
 * again. A source that throws is "not found yet". It never waits. Keep ONE
 * per process.
 */
class VmServiceUriCache(private val readLines: () -> Iterable<String>) {
    @Volatile private var found: String? = null

    /** The URI, or null when it is not in the log (yet). */
    fun get(): String? {
        found?.let { return it }
        val uri = try {
            lastVmServiceUri(readLines())
        } catch (e: Exception) {
            null
        }
        if (uri != null) found = uri
        return uri
    }
}

/**
 * Tells `perch serve` this process's [status] once: [announce] posts it
 * ([post]) unless it was already sent, and says whether it has been. A null
 * status (not known yet, e.g. no VM service URI) posts nothing and is not
 * sent, so the next call tries again; a [post] that throws propagates (the
 * caller backs off) and is not sent either. [reset] after a network error
 * sends it again.
 */
class StatusAnnouncer(
    private val status: () -> DeviceStatus?,
    private val post: (DeviceStatus) -> Unit,
) {
    @Volatile private var sent = false

    fun announce(): Boolean {
        if (sent) return true
        val current = status() ?: return false
        post(current)
        sent = true
        return true
    }

    fun reset() {
        sent = false
    }
}
