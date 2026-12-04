package dev.perch.shell.wifi

/*
 * The shell's own Dart VM service: bound to its Wi-Fi address (engine args)
 * so `flutter attach`-style tools on the laptop reach it, found again in the
 * shell's logcat, and reported to `perch serve`.
 */

private val listening = Regex("The Dart VM service is listening on (https?://\\S+)")

/** The URI of a `The Dart VM service is listening on <uri>` line, else null. */
fun parseVmServiceUri(line: String): String? = listening.find(line)?.groupValues?.get(1)

/** The URI of the LAST such line (a restarted VM prints a new one), else null. */
fun lastVmServiceUri(lines: Iterable<String>): String? {
    var last: String? = null
    for (line in lines) {
        parseVmServiceUri(line)?.let { last = it }
    }
    return last
}

// Mobile data, VPN, tethering-internal and container interfaces: the laptop
// is not behind them.
private val skippedInterface = Regex("^(lo\\d*$|rmnet|ccmni|tun|ppp|dummy|p2p|docker|veth)")

/** The four bytes of a dotted IPv4 address, or null. */
private fun ipv4(text: String): IntArray? {
    val parts = text.split('.')
    if (parts.size != 4) return null
    val bytes = IntArray(4)
    for ((i, part) in parts.withIndex()) {
        if (part.isEmpty() || part.length > 3 || !part.all { it in '0'..'9' }) return null
        val value = part.toInt()
        if (value > 255) return null
        bytes[i] = value
    }
    return bytes
}

private fun usable(b: IntArray): Boolean =
    b[0] != 127 && !(b[0] == 169 && b[1] == 254) && !b.all { it == 0 }

private fun isPrivate(b: IntArray): Boolean =
    b[0] == 10 || (b[0] == 172 && b[1] in 16..31) || (b[0] == 192 && b[1] == 168)

/**
 * The engine args that bind the VM service to the Wi-Fi address:
 * `--vm-service-host=<ip>` and `--vm-service-port=0`, or none when there is no
 * usable address. [interfaces] maps interface names (in order) to their
 * addresses as text. `wlan0`'s first usable IPv4 address wins; else the first
 * usable private IPv4 address of another Wi-Fi or Ethernet interface.
 */
fun vmServiceEngineArgs(interfaces: Map<String, List<String>>): List<String> {
    fun firstUsable(addresses: List<String>, privateOnly: Boolean): String? =
        addresses.firstOrNull { text ->
            val b = ipv4(text)
            b != null && usable(b) && (!privateOnly || isPrivate(b))
        }

    val ip = interfaces["wlan0"]?.let { firstUsable(it, privateOnly = false) }
        ?: interfaces.entries.firstNotNullOfOrNull { (name, addresses) ->
            if (name == "wlan0" || skippedInterface.containsMatchIn(name)) {
                null
            } else {
                firstUsable(addresses, privateOnly = true)
            }
        }
        ?: return emptyList()
    return listOf("--vm-service-host=$ip", "--vm-service-port=0")
}
