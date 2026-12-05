package dev.perch.shell.wifi

/**
 * "A request may start only when the app is resumed AND the network is
 * available." Right after the shell restarts itself Android keeps the app off
 * the network for a moment; a request fired then can reach the server and
 * lose its answer. Pure JVM: the Android side (the lifecycle and
 * ConnectivityManager) is the two lambdas, asked fresh every time.
 */
class NetworkGate(
    private val isResumed: () -> Boolean,
    private val isNetworkAvailable: () -> Boolean,
    private val now: () -> Long = System::currentTimeMillis,
    private val sleep: (Long) -> Unit = { Thread.sleep(it) },
    private val pollMs: Long = 50,
) {
    /** Whether a request may start now. */
    fun canStart(): Boolean = isResumed() && isNetworkAvailable()

    /**
     * True as soon as [canStart] (at once when it already is); else it looks
     * again every [pollMs] and gives up with false after [timeoutMs].
     */
    fun awaitReady(timeoutMs: Long): Boolean {
        if (canStart()) return true
        if (timeoutMs <= 0) return false
        val deadline = now() + timeoutMs
        while (true) {
            val left = deadline - now()
            if (left <= 0) return false
            sleep(minOf(pollMs, left))
            if (canStart()) return true
        }
    }
}
