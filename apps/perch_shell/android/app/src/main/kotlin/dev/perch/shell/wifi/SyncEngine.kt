package dev.perch.shell.wifi

import java.io.File
import java.io.IOException

/** How a sync went: [downloaded] distinct files fetched; [message] on failure. */
data class SyncResult(val ok: Boolean, val downloaded: Int, val message: String?)

/**
 * Makes the phone hold a session the server published, then restarts into
 * it. [http] carries the server address and the token; [server] is the name
 * shown in the recents. Blocking: run it off the main thread.
 */
class SyncEngine(
    private val store: ProjectStore,
    private val http: PerchHttp,
    private val server: String,
    /** The installed shell's version name: its `-t<key>` must be the project's. */
    private val shellVersionName: String,
    private val restart: () -> Unit,
) {
    /**
     * Fetches what [manifest] needs and is not cached, builds the project,
     * makes it current and calls `restart`. Never throws for a network, HTTP
     * or integrity problem: those are `ok = false` (and an `error` status to
     * the server), with `current` and the stored projects as they were.
     *
     * A manifest that is already the current project's (same revision) is
     * done at once: nothing fetched, no restart.
     */
    fun sync(manifest: SessionManifest): SyncResult {
        val id = manifest.projectId
        if (!isSafeProjectId(id)) {
            return fail(manifest, "The project id \"$id\" is not usable", 0)
        }
        if (store.current() == id && store.manifest(id) == manifest) {
            return SyncResult(true, 0, null)
        }
        // A project for another shell (another kind or key: other native
        // code), or of an unknown one, would crash: refuse it before fetching
        // anything.
        incompatibleShellMessage(
            manifest.shellKey, shellVersionName, manifest.shellKind, manifest.flavor,
        )?.let {
            return fail(manifest, it, 0)
        }

        // Every distinct blob, the kernel first, with its declared size.
        val wanted = LinkedHashMap<String, Long>()
        wanted[manifest.kernel.sha256] = manifest.kernel.size
        for (asset in manifest.assets) wanted.putIfAbsent(asset.sha256, asset.size)
        val missing = wanted.filterKeys { isSha256Hex(it) && !store.isCached(it) }

        val staging = File(store.root, "tmp")
        var downloaded = 0
        try {
            if (missing.isNotEmpty()) {
                val count = missing.size
                post(
                    DeviceStatus(
                        id, manifest.rev, DeviceState.SYNCING,
                        message = "Downloading $count ${if (count == 1) "file" else "files"}",
                    ),
                )
            }
            for ((sha256, size) in missing) {
                val target = File(staging, sha256)
                // Never more than the manifest declares for the file.
                val response = http.download("/v1/files/$sha256", target, maxBytes = size)
                if (response.status != 200) {
                    target.delete()
                    return fail(
                        manifest,
                        "Could not download a file of the project (HTTP ${response.status})",
                        downloaded,
                    )
                }
                if (target.length() != size) {
                    val actual = target.length()
                    target.delete()
                    return fail(
                        manifest,
                        "A downloaded file is $actual bytes, the manifest says $size",
                        downloaded,
                    )
                }
                store.addToCache(sha256, target)
                downloaded++
            }
            store.materialize(manifest)
            store.touch(id, manifest.projectName, server)
            store.setCurrent(id)
        } catch (e: IntegrityException) {
            return fail(manifest, "A downloaded file is damaged: ${e.message}", downloaded)
        } catch (e: MissingFileException) {
            return fail(manifest, "A file of the project is missing: ${e.sha256}", downloaded)
        } catch (e: IOException) {
            return fail(manifest, "Download failed: ${e.message ?: e.javaClass.simpleName}", downloaded)
        } catch (e: IllegalArgumentException) {
            return fail(manifest, "The session is not usable: ${e.message}", downloaded)
        } finally {
            staging.deleteRecursively()
        }
        restart()
        return SyncResult(true, downloaded, null)
    }

    private fun fail(manifest: SessionManifest, message: String, downloaded: Int): SyncResult {
        post(DeviceStatus(manifest.projectId, manifest.rev, DeviceState.ERROR, message = message))
        return SyncResult(false, downloaded, message)
    }

    /** Best effort: a status the server can't take never fails the sync. */
    private fun post(status: DeviceStatus) {
        try {
            http.postJson("/v1/status", status.toJson().toString())
        } catch (e: IOException) {
            // The server will hear from the next status.
        }
    }
}
