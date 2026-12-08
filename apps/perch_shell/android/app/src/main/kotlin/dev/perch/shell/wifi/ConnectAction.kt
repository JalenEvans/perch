package dev.perch.shell.wifi

/** What the project app does with a connect link. */
sealed class ConnectAction {
    /** Ask the user whether to pair with `perch serve` at [host]:[port]. */
    data class Prompt(val host: String, val port: Int, val code: String) : ConnectAction()

    /** Paired with [serverName] (the session is saved): start afresh. */
    data class Restart(val serverName: String) : ConnectAction()

    /** Tell the user [message]. */
    data class ShowError(val message: String) : ConnectAction()

    /** Not a connect link: nothing to do. */
    object Ignore : ConnectAction() {
        override fun toString(): String = "Ignore"
    }
}

private val dottedIpv4 = Regex("^(0|[1-9][0-9]{0,2})\\.(0|[1-9][0-9]{0,2})\\.(0|[1-9][0-9]{0,2})\\.(0|[1-9][0-9]{0,2})$")

/**
 * Whether [host] is a `perch serve` the app may pair with: a plain dotted
 * IPv4 literal (no leading zeros, nothing around it) on the local network:
 * 10/8, 172.16/12, 192.168/16 or link-local 169.254/16. Names, IPv6,
 * loopback and public addresses are not.
 */
fun isLanServerHost(host: String): Boolean {
    val match = dottedIpv4.matchEntire(host) ?: return false
    val b = match.groupValues.drop(1).map { it.toInt() }
    if (b.any { it > 255 }) return false
    return b[0] == 10 ||
        (b[0] == 172 && b[1] in 16..31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 169 && b[1] == 254)
}

private fun notLanMessage(host: String): String =
    "Perch only connects to a computer on this Wi-Fi network; \"$host\" is not a local " +
        "network address. Scan the QR code that perch serve shows."

/**
 * The first step for a connect [link] (any app or web page can open one, so
 * it never pairs): [ConnectAction.Ignore] for what `parseLink` rejects,
 * [ConnectAction.ShowError] naming the host when it is not on the local
 * network ([isLanServerHost]), else [ConnectAction.Prompt] for the user to
 * confirm with [confirmConnect]. Nothing is saved.
 */
fun connectPrompt(link: String?): ConnectAction {
    val parsed = link?.let { parseLink(it) } ?: return ConnectAction.Ignore
    if (!isLanServerHost(parsed.host)) return ConnectAction.ShowError(notLanMessage(parsed.host))
    return ConnectAction.Prompt(parsed.host, parsed.port, parsed.code)
}

/**
 * Pairs as the user confirmed [prompt], with [pairWith] (blocking; [pair] in
 * the app); the only way the app pairs. The host is checked again. A pairing
 * saves its session in [sessions] BEFORE the answer is [ConnectAction.Restart];
 * a failure (or an exception, never thrown on) is [ConnectAction.ShowError],
 * saving nothing and keeping an earlier pairing.
 */
fun confirmConnect(
    prompt: ConnectAction.Prompt,
    sessions: SessionStore,
    pairWith: (ConnectLink) -> PairOutcome,
): ConnectAction {
    if (!isLanServerHost(prompt.host)) return ConnectAction.ShowError(notLanMessage(prompt.host))
    val link = ConnectLink(prompt.host, prompt.port, prompt.code)
    val outcome = try {
        pairWith(link)
    } catch (e: Exception) {
        return ConnectAction.ShowError(
            "Could not connect to ${link.host}:${link.port}: ${e.message ?: e.javaClass.simpleName}",
        )
    }
    return when (outcome) {
        is PairOutcome.Paired -> {
            sessions.save(outcome.session)
            ConnectAction.Restart(outcome.session.serverName)
        }
        is PairOutcome.Failed -> ConnectAction.ShowError(pairingErrorText(outcome.error, link))
    }
}

/** A pairing [error] (`wrong_code`, `expired`, `locked`, `unreachable` or a message) as a sentence. */
private fun pairingErrorText(error: String, link: ConnectLink): String = when (error) {
    "wrong_code" -> "That pairing code is not the one perch serve shows. Scan the QR code again."
    "expired" -> "That pairing code has expired. Scan the new QR code perch serve shows."
    "locked" -> "Too many wrong codes: pairing is locked for a while. Try again with the new code."
    "unreachable" -> "Could not reach perch serve at ${link.host}:${link.port}. Check that the " +
        "phone is on the same Wi-Fi as your computer and that perch serve is running."
    else -> "Pairing failed: $error"
}
