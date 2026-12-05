package dev.perch.shell.wifi

/*
 * The pairing code and the two links that carry it: the `perch://connect`
 * link the shell opens, and the landing page URL a phone camera opens
 * (`http://<host>:<port>/c/<CODE>`, served by `perch serve`).
 */

/** The characters of a pairing code: no 0 O 1 I L, which are easily confused. */
const val PAIRING_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"

/** The number of characters of a pairing code. */
const val PAIRING_CODE_LENGTH = 6

/**
 * [input] as a pairing code: trimmed, spaces and hyphens ignored, upper-cased.
 * Null unless that gives [PAIRING_CODE_LENGTH] characters of the alphabet.
 */
fun parsePairingCode(input: String): String? {
    val code = input.trim().replace(" ", "").replace("-", "").uppercase()
    if (code.length != PAIRING_CODE_LENGTH) return null
    return if (code.all { it in PAIRING_CODE_ALPHABET }) code else null
}

/** [code] for display: `K7M-Q3X`. */
fun formatPairingCode(code: String): String {
    val half = code.length / 2
    return "${code.substring(0, half)}-${code.substring(half)}"
}

/** Where a `perch serve` is and the code to pair with it. */
data class ConnectLink(val host: String, val port: Int, val code: String)

private val hostPattern = Regex("^[A-Za-z0-9.-]+$")
private val portPattern = Regex("^[0-9]{1,5}$")

private fun parsePort(text: String?): Int? {
    if (text == null || !portPattern.matches(text)) return null
    val port = text.toInt()
    return if (port in 1..65535) port else null
}

private fun link(host: String?, port: String?, code: String?): ConnectLink? {
    if (host == null || !hostPattern.matches(host)) return null
    val p = parsePort(port) ?: return null
    val c = parsePairingCode(code ?: return null) ?: return null
    return ConnectLink(host, p, c)
}

/** `perch://connect?host=<h>&port=<p>&code=<c>` (any order, extras ignored). */
fun parseConnectLink(text: String): ConnectLink? {
    val prefix = "perch://connect?"
    if (!text.startsWith(prefix)) return null
    val query = HashMap<String, String>()
    for (pair in text.substring(prefix.length).split('&')) {
        val name = pair.substringBefore('=')
        if ('=' in pair && name !in query) query[name] = pair.substringAfter('=')
    }
    return link(query["host"], query["port"], query["code"])
}

private val landingPattern = Regex("^http://([^/:@?#]*):([^/?#]*)/c/([^/?#]+)$")

/** `http://<host>:<port>/c/<CODE>`: an explicit port, nothing else in the path. */
fun parseLandingUrl(text: String): ConnectLink? {
    val match = landingPattern.matchEntire(text) ?: return null
    val (host, port, code) = match.destructured
    return link(host, port, code)
}

/** [text] (trimmed) as either link, or null. */
fun parseLink(text: String): ConnectLink? {
    val trimmed = text.trim()
    return parseConnectLink(trimmed) ?: parseLandingUrl(trimmed)
}
