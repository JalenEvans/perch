package dev.perch.shell.wifi

import java.io.IOException
import java.security.SecureRandom
import java.util.Base64
import java.util.Random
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
 * A fresh pairing attempt id: 16 bytes of [random], unpadded base64url (22
 * characters, [isValidAttemptId]).
 */
fun newAttemptId(random: Random = SecureRandom()): String {
    val bytes = ByteArray(16)
    random.nextBytes(bytes)
    return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
}

/**
 * `POST /v1/pair` to [host]:[port] with [code] (anything [parsePairingCode]
 * reads) for [device], as the pairing attempt [attemptId].
 *
 * A try that fails with an [IOException] (refused, reset, closed without an
 * answer, truncated, no answer in time) may have reached the server and lost
 * only its answer, so the SAME request is sent again, up to [attempts] tries,
 * with `sleep(backoff.nextDelayMs())` between them; the server answers a
 * repeated attempt with the same token. A try that gets an HTTP answer is
 * never repeated. With a [gate], every try waits for
 * `gate.awaitReady(gateTimeoutMs)` first; a gate that stays shut ends it
 * (nothing more is sent) as `unreachable`.
 *
 * Throws [IllegalArgumentException] for an invalid [attemptId] (nothing is
 * sent).
 */
fun pair(
    host: String,
    port: Int,
    code: String,
    device: DeviceInfo,
    attemptId: String,
    connectTimeoutMs: Int = 5_000,
    readTimeoutMs: Int = 10_000,
    attempts: Int = 3,
    backoff: Backoff = Backoff(500, 2_000),
    sleep: (Long) -> Unit = { Thread.sleep(it) },
    gate: NetworkGate? = null,
    gateTimeoutMs: Long = 10_000,
): PairOutcome {
    require(isValidAttemptId(attemptId)) { "Not a valid pairing attempt id" }
    val normalized = parsePairingCode(code) ?: return PairOutcome.Failed("wrong_code")
    val http = PerchHttp(host, port, null, connectTimeoutMs, readTimeoutMs)
    // One body for every try: the server must see the very same attempt.
    val body = PairRequest(normalized, attemptId, device).toJson().toString()
    var response: HttpResponse? = null
    for (attempt in 1..attempts.coerceAtLeast(1)) {
        if (attempt > 1) sleep(backoff.nextDelayMs())
        if (gate != null && !gate.awaitReady(gateTimeoutMs)) break
        try {
            response = http.postJson("/v1/pair", body)
            break
        } catch (e: IOException) {
            // The answer may be lost, not the pairing: ask again.
        }
    }
    if (response == null) return PairOutcome.Failed("unreachable")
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
 * One long poll of `GET /v1/session?since=<since>[&wait=<waitSeconds>]` with
 * [http] (which holds the token). A network failure is an [IOException] (the
 * caller retries).
 */
fun pollSession(http: PerchHttp, since: Long, readTimeoutMs: Int, waitSeconds: Int? = null): SessionPoll {
    // `wait`: hold this poll at most that long (a short one while a status
    // is still to be sent); an older perch serve ignores it.
    val wait = if (waitSeconds == null) "" else "&wait=$waitSeconds"
    val response = http.get("/v1/session?since=$since$wait", readTimeoutMs)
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
 *
 * [projectShellKeys] and [projectEngineRevs] map a project id to the
 * `shellKey` and `engineRev` of its stored manifest (null or no entry:
 * unknown); each recent says whether it can boot in this shell (`compatible`:
 * same engine and same key) and, when not, why (`reason`,
 * [incompatibleProjectMessage]).
 */
fun launcherStateMap(
    paired: Boolean,
    server: ServerInfo?,
    recents: List<Recent>,
    shellVersion: String,
    lastError: String?,
    link: String?,
    projectShellKeys: Map<String, String?> = emptyMap(),
    projectEngineRevs: Map<String, String?> = emptyMap(),
    projectShellKinds: Map<String, ShellKind> = emptyMap(),
): Map<String, Any?> = mapOf(
    "paired" to paired,
    "server" to server?.let { mapOf("host" to it.host, "port" to it.port, "name" to it.name) },
    "recents" to recents.map {
        val reason = incompatibleProjectMessage(
            projectEngineRevs[it.id],
            projectShellKeys[it.id],
            shellVersion,
            projectShellKinds[it.id] ?: ShellKind.GENERIC,
        )
        mapOf(
            "id" to it.id,
            "name" to it.name,
            "server" to it.server,
            "lastUsed" to it.lastUsed,
            "compatible" to (reason == null),
            "reason" to reason,
        )
    },
    "shellVersion" to shellVersion,
    "engineRev" to (engineRevOf(shellVersion) ?: ""),
    "lastError" to lastError,
    "link" to link,
)
