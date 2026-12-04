package dev.perch.shell.wifi

import java.io.IOException
import org.json.JSONException
import org.json.JSONObject

/*
 * The launcher's conversations with `perch serve`, as pure functions over
 * PerchHttp, plus the state map the `dev.perch/launcher` channel sends to Dart.
 * Blocking: run them off the main thread.
 */

/** How a pairing went: paired, or failed with an error for the launcher UI. */
sealed class PairOutcome {
    data class Paired(val session: PairedSession) : PairOutcome()

    /**
     * [error] is `wrong_code`, `expired`, `locked`, `unreachable`, or a
     * message to show as it is.
     */
    data class Failed(val error: String) : PairOutcome()
}

/**
 * `POST /v1/pair` to [host]:[port] with [code] (anything [parsePairingCode]
 * reads) for [device].
 */
fun pair(
    host: String,
    port: Int,
    code: String,
    device: DeviceInfo,
    connectTimeoutMs: Int = 5_000,
    readTimeoutMs: Int = 10_000,
): PairOutcome {
    val normalized = parsePairingCode(code) ?: return PairOutcome.Failed("wrong_code")
    val http = PerchHttp(host, port, null, connectTimeoutMs, readTimeoutMs)
    val response = try {
        http.postJson("/v1/pair", PairRequest(normalized, device).toJson().toString())
    } catch (e: IOException) {
        return PairOutcome.Failed("unreachable")
    }
    return when (response.status) {
        200 -> try {
            val answer = PairResponse.fromJson(response.text)
            PairOutcome.Paired(PairedSession(host, port, answer.token, answer.serverName))
        } catch (e: ProtocolException) {
            PairOutcome.Failed("The server's answer was not understood: ${e.message}")
        }
        403 -> PairOutcome.Failed("wrong_code")
        410 -> PairOutcome.Failed("expired")
        429 -> PairOutcome.Failed("locked")
        else -> PairOutcome.Failed(
            errorMessageOf(response.text) ?: "Unexpected answer from the server (HTTP ${response.status})",
        )
    }
}

/** The `message` (else `error`) of a JSON error body, if any. */
private fun errorMessageOf(text: String): String? = try {
    val json = JSONObject(text)
    json.optString("message").ifEmpty { json.optString("error") }.ifEmpty { null }
} catch (e: JSONException) {
    null
}

/** What one `GET /v1/session?since=` long poll gave. */
sealed class SessionPoll {
    /** Nothing newer than `since` (the server's wait ran out). */
    object NoChange : SessionPoll()

    /** A session newer than `since`. */
    data class Changed(val manifest: SessionManifest) : SessionPoll()

    /** The server does not know this phone's token (401/403): pair again. */
    object Unauthorized : SessionPoll()

    /** The server answered something unusable; [message] says what. */
    data class Failed(val message: String) : SessionPoll()
}

/**
 * One long poll of `GET /v1/session?since=<since>` with [http] (which holds
 * the token). A network failure is an [IOException] (the caller retries).
 */
fun pollSession(http: PerchHttp, since: Int, readTimeoutMs: Int): SessionPoll {
    val response = http.get("/v1/session?since=$since", readTimeoutMs)
    return when (response.status) {
        204 -> SessionPoll.NoChange
        200 -> try {
            val manifest = SessionManifest.fromJson(response.text)
            if (manifest.rev == since) SessionPoll.NoChange else SessionPoll.Changed(manifest)
        } catch (e: ProtocolException) {
            SessionPoll.Failed("The session from the server is not valid: ${e.message}")
        }
        401, 403 -> SessionPoll.Unauthorized
        else -> SessionPoll.Failed("Unexpected answer from the server (HTTP ${response.status})")
    }
}

/**
 * Retry delays after network failures: [initialMs], doubled each time up to
 * [maxMs]; [reset] after a success.
 */
class Backoff(private val initialMs: Long = 1_000, private val maxMs: Long = 15_000) {
    private var next = initialMs

    /** The delay before the next try (and doubles the one after it). */
    fun nextDelayMs(): Long {
        val delay = next
        next = (next * 2).coerceAtMost(maxMs)
        return delay
    }

    fun reset() {
        next = initialMs
    }
}

/**
 * The map `getState` answers and `onState` sends (standard codec types only),
 * as pinned by the Dart side (apps/perch_shell/test/support/fake_host.dart).
 */
fun launcherStateMap(
    paired: Boolean,
    server: ServerInfo?,
    recents: List<Recent>,
    shellVersion: String,
    lastError: String?,
    link: String?,
): Map<String, Any?> = mapOf(
    "paired" to paired,
    "server" to server?.let { mapOf("host" to it.host, "port" to it.port, "name" to it.name) },
    "recents" to recents.map {
        mapOf("id" to it.id, "name" to it.name, "server" to it.server, "lastUsed" to it.lastUsed)
    },
    "shellVersion" to shellVersion,
    "engineRev" to (engineRevOf(shellVersion) ?: ""),
    "lastError" to lastError,
    "link" to link,
)
