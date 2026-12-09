package dev.perch.shell.wifi

import java.io.IOException

/** How [takeSession] ended. */
enum class TakeResult {
    /** Synced; the rev is marked and `restart()` was called. */
    RESTARTED,

    /** Nothing more to do with this rev (refused, or already current). */
    DONE,

    /** The sync failed; the rev is not marked (back off, try again). */
    FAILED,
}

/** [result], and what to tell the user (a refusal or a failed sync), if anything. */
data class TakeOutcome(val result: TakeResult, val message: String?)

/**
 * What a shell (generic or project) does with a session `perch serve`
 * published, [manifest], as the build [shellVersionName]:
 * - one this build cannot run ([incompatibleProjectMessage]: another engine,
 *   key or kind, or an unknown key): ONE `error` status with why, nothing
 *   fetched, no restart; once that status is delivered the rev is marked so
 *   the poll no longer sees it: [TakeResult.DONE] with the message. Not
 *   delivered (a network error or a non-2xx answer): [TakeResult.FAILED]
 *   with the message, the rev not marked;
 * - a compatible one is synced ([SyncEngine]); its rev is marked BEFORE
 *   [restart]: [TakeResult.RESTARTED]; synced without a restart (already
 *   current): marked, [TakeResult.DONE];
 * - a failed sync is [TakeResult.FAILED] with its message, the rev not marked.
 *
 * A network error from [http] propagates (the caller backs off).
 */
fun takeSession(
    manifest: SessionManifest,
    shellVersionName: String,
    sessions: SessionStore,
    store: ProjectStore,
    http: PerchHttp,
    serverName: String,
    restart: () -> Unit,
): TakeOutcome {
    val problem = incompatibleProjectMessage(
        manifest.engineRev, manifest.shellKey, shellVersionName, manifest.shellKind, manifest.flavor,
    )
    if (problem != null) {
        // Say why first; only once perch serve has it is the rev marked (the
        // same session would fail again). A refusal that did not get through
        // is FAILED, unmarked: the caller backs off and the next poll brings
        // it again, so `flutter run` does hear of it.
        val status = DeviceStatus(manifest.projectId, manifest.rev, DeviceState.ERROR, message = problem)
        val delivered = try {
            http.postJson("/v1/status", status.toJson().toString()).status in 200..299
        } catch (e: IOException) {
            false
        }
        if (!delivered) return TakeOutcome(TakeResult.FAILED, problem)
        sessions.recordRev(manifest.rev)
        return TakeOutcome(TakeResult.DONE, problem)
    }
    var restarted = false
    val result = SyncEngine(store, http, serverName, shellVersionName) {
        sessions.recordRev(manifest.rev)
        restarted = true
        restart()
    }.sync(manifest)
    if (restarted) return TakeOutcome(TakeResult.RESTARTED, null)
    if (result.ok) {
        sessions.recordRev(manifest.rev)
        return TakeOutcome(TakeResult.DONE, null)
    }
    return TakeOutcome(TakeResult.FAILED, result.message ?: "The sync failed")
}
