package dev.perch.shell.wifi

/** What the project app does after a connect link. */
sealed class ConnectAction {
    /** Paired with [serverName] (the session is saved): start afresh. */
    data class Restart(val serverName: String) : ConnectAction()

    /** Pairing failed: tell the user [message]. */
    data class ShowError(val message: String) : ConnectAction()

    /** Not a connect link: nothing to do. */
    object Ignore : ConnectAction() {
        override fun toString(): String = "Ignore"
    }
}

/**
 * Pairs with the `perch serve` a connect [link] names, with [pairWith]
 * (blocking; [pair] in the app). A link `parseLink` rejects is
 * [ConnectAction.Ignore], with nothing paired. A pairing saves its session in
 * [sessions] BEFORE the answer is [ConnectAction.Restart]; a failure (or an
 * exception, never thrown on) is [ConnectAction.ShowError], saving nothing
 * and keeping an earlier pairing.
 */
fun handleConnectLink(
    link: String?,
    sessions: SessionStore,
    pairWith: (ConnectLink) -> PairOutcome,
): ConnectAction {
    val parsed = link?.let { parseLink(it) } ?: return ConnectAction.Ignore
    val outcome = try {
        pairWith(parsed)
    } catch (e: Exception) {
        return ConnectAction.ShowError(
            "Could not connect to ${parsed.host}:${parsed.port}: ${e.message ?: e.javaClass.simpleName}",
        )
    }
    return when (outcome) {
        is PairOutcome.Paired -> {
            sessions.save(outcome.session)
            ConnectAction.Restart(outcome.session.serverName)
        }
        is PairOutcome.Failed -> ConnectAction.ShowError(pairingErrorText(outcome.error, parsed))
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
