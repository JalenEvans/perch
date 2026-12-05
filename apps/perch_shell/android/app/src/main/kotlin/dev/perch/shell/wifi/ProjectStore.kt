package dev.perch.shell.wifi

import java.io.File
import java.io.FileInputStream
import java.io.FileOutputStream
import java.io.IOException
import java.nio.file.AtomicMoveNotSupportedException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/** A file whose content is not the SHA-256 (or size) it should have. */
class IntegrityException(message: String) : IOException(message)

/** A blob the manifest needs that is not in the cache. */
class MissingFileException(val sha256: String) :
    IOException("The file $sha256 is not in the cache")

/** A project the shell ran, for the launcher's list. */
data class Recent(val id: String, val name: String, val server: String, val lastUsed: Long)

/**
 * What the shell keeps of the projects it synced, under [root] (in the app:
 * `filesDir/perch`):
 * ```
 * <root>/cache/<sha256>                          content-addressed blobs
 * <root>/projects/<id>/kernel_blob.bin
 * <root>/projects/<id>/res/assets/flutter_assets/<path>
 * <root>/projects/<id>/manifest.json             the manifest, as toJson()
 * <root>/current                                 the id of the current project
 * <root>/recents.json                            [{id, name, server, lastUsed}]
 * ```
 * Every replacement is a rename, so a reader never sees half a file. Pure
 * JVM: no Android types.
 */
class ProjectStore(val root: File, private val clock: () -> Long = System::currentTimeMillis) {
    private val cacheDir get() = File(root, "cache")
    private val projectsDir get() = File(root, "projects")
    private val recentsFile get() = File(root, "recents.json")

    // -- the cache ---------------------------------------------------------

    /** `<root>/cache/<sha256>`; [IllegalArgumentException] for anything else. */
    fun cachePath(sha256: String): File {
        require(isSha256Hex(sha256)) { "Not a lower-case SHA-256: \"$sha256\"" }
        return File(cacheDir, sha256)
    }

    fun isCached(sha256: String): Boolean = cachePath(sha256).isFile

    /**
     * Moves [source] into the cache as [sha256] after checking its hash. A
     * mismatch is an [IntegrityException] and nothing is cached. [source] is
     * gone afterwards either way.
     */
    fun addToCache(sha256: String, source: File) {
        try {
            val target = cachePath(sha256)
            val actual = hashOf(source)
            if (actual != sha256) {
                throw IntegrityException("The file for $sha256 has the hash $actual")
            }
            if (target.isFile) return // already there (same content by name)
            target.parentFile?.mkdirs()
            try {
                atomicMove(source, target)
            } catch (e: AtomicMoveNotSupportedException) {
                // Another file system: copy beside the target, then rename.
                val temp = File(target.parentFile, ".${target.name}.part-${System.nanoTime()}")
                try {
                    source.copyTo(temp, overwrite = true)
                    atomicMove(temp, target)
                } finally {
                    temp.delete()
                }
            }
        } finally {
            source.delete()
        }
    }

    // -- projects ----------------------------------------------------------

    fun projectDir(id: String): File {
        requireSafeId(id)
        return File(projectsDir, id)
    }

    fun kernelFile(id: String): File = File(projectDir(id), KERNEL)

    /** The directory the shell's AssetOverlay serves: `<project>/res`. */
    fun assetsRoot(id: String): File = File(projectDir(id), "res")

    /** The project's manifest, or null when there is none or it is unreadable. */
    fun manifest(id: String): SessionManifest? {
        val file = File(projectDir(id), MANIFEST)
        if (!file.isFile) return null
        return try {
            SessionManifest.fromJson(file.readText())
        } catch (e: ProtocolException) {
            null
        } catch (e: IOException) {
            null
        }
    }

    /**
     * Builds the project of [manifest] from the cache, checking every blob's
     * hash and size: beside the old one, then swapped in. A failure leaves the
     * old project as it was. The cache is not changed, except that a blob
     * whose content no longer matches its name is removed.
     */
    fun materialize(manifest: SessionManifest) {
        val id = manifest.projectId
        requireSafeId(id)
        val paths = HashSet<String>()
        for (asset in manifest.assets) {
            require(isSafeAssetPath(asset.path)) { "Unsafe asset path: \"${asset.path}\"" }
            require(paths.add(asset.path)) { "Two assets with the path \"${asset.path}\"" }
        }
        projectsDir.mkdirs()
        val stamp = System.nanoTime()
        val staging = File(projectsDir, "$id~new~$stamp")
        try {
            copyVerified(manifest.kernel.sha256, manifest.kernel.size, File(staging, KERNEL))
            val assets = File(staging, "res/assets/flutter_assets")
            for (asset in manifest.assets) {
                copyVerified(asset.sha256, asset.size, File(assets, asset.path))
            }
            assets.mkdirs()
            File(staging, MANIFEST).writeText(manifest.toJson().toString())

            val live = File(projectsDir, id)
            if (live.exists()) {
                val old = File(projectsDir, "$id~old~$stamp")
                atomicMove(live, old)
                try {
                    atomicMove(staging, live)
                } catch (e: IOException) {
                    atomicMove(old, live) // put the old project back
                    throw e
                }
                old.deleteRecursively()
            } else {
                atomicMove(staging, live)
            }
        } finally {
            if (staging.exists()) staging.deleteRecursively()
        }
    }

    /** Copies the blob [sha256] to [target], checking its hash and [size]. */
    private fun copyVerified(sha256: String, size: Long, target: File) {
        val blob = cachePath(sha256)
        if (!blob.isFile) throw MissingFileException(sha256)
        target.parentFile?.mkdirs()
        val digest = MessageDigest.getInstance("SHA-256")
        var length = 0L
        FileInputStream(blob).use { input ->
            FileOutputStream(target).use { out ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n == -1) break
                    digest.update(buffer, 0, n)
                    out.write(buffer, 0, n)
                    length += n
                }
            }
        }
        val actual = hex(digest.digest())
        if (actual != sha256) {
            blob.delete() // corrupt: it must be fetched again
            throw IntegrityException("The cached file $sha256 is damaged")
        }
        if (length != size) {
            throw IntegrityException("The file $sha256 is $length bytes, the manifest says $size")
        }
    }

    // -- current -----------------------------------------------------------

    /** The pointer file; its time stamp tells when the current project was set. */
    fun currentFile(): File = File(root, "current")

    /** Makes [id] (an existing project) the current one, atomically. */
    fun setCurrent(id: String) {
        requireSafeId(id)
        require(kernelFile(id).isFile) { "There is no project \"$id\"" }
        writeAtomically(currentFile(), "$id\n")
    }

    /**
     * The current project, or null: no pointer, an empty, garbled or unsafe
     * one, or a project that is not completely there.
     */
    fun current(): String? {
        val id = pointer() ?: return null
        return if (kernelFile(id).isFile) id else null
    }

    fun clearCurrent() {
        currentFile().delete()
    }

    /** The safe id in the pointer file, whether or not the project is there. */
    private fun pointer(): String? {
        val file = currentFile()
        val bytes = try {
            if (!file.isFile || file.length() > 256) return null
            file.readBytes()
        } catch (e: IOException) {
            return null
        }
        val id = String(bytes, Charsets.UTF_8).trim()
        return if (isSafeProjectId(id)) id else null
    }

    // -- recents -----------------------------------------------------------

    /** Records the project as used now. */
    fun touch(id: String, name: String, server: String) {
        requireSafeId(id)
        val list = recents().filter { it.id != id } + Recent(id, name, server, clock())
        writeRecents(list)
    }

    /** The projects used, newest first; an unreadable file is an empty list. */
    fun recents(): List<Recent> {
        val file = recentsFile
        if (!file.isFile) return emptyList()
        val array = try {
            JSONArray(file.readText())
        } catch (e: JSONException) {
            return emptyList()
        } catch (e: IOException) {
            return emptyList()
        }
        val out = ArrayList<Recent>()
        for (i in 0 until array.length()) {
            val o = array.optJSONObject(i) ?: continue
            val id = o.optString("id", "")
            if (!isSafeProjectId(id)) continue
            val lastUsed = o.opt("lastUsed")
            if (lastUsed !is Number) continue
            out.add(Recent(id, o.optString("name", id), o.optString("server", ""), lastUsed.toLong()))
        }
        return out.sortedByDescending { it.lastUsed }
    }

    private fun writeRecents(list: List<Recent>) {
        val array = JSONArray()
        for (r in list) {
            array.put(
                JSONObject().put("id", r.id).put("name", r.name)
                    .put("server", r.server).put("lastUsed", r.lastUsed),
            )
        }
        writeAtomically(recentsFile, array.toString())
    }

    // -- forget ------------------------------------------------------------

    /**
     * Deletes [id]'s project and recents entry, and clears `current` if it
     * points at it. Nothing else: not the cache, not other projects.
     */
    fun forget(id: String) {
        requireSafeId(id)
        if (pointer() == id) clearCurrent()
        projectDir(id).deleteRecursively()
        val recents = recents()
        if (recents.any { it.id == id }) writeRecents(recents.filter { it.id != id })
    }

    // -- helpers -----------------------------------------------------------

    private fun requireSafeId(id: String) {
        require(isSafeProjectId(id)) { "Unsafe project id: \"$id\"" }
    }

    /** Writes [text] to a temp file in the root, then renames it over [target]. */
    private fun writeAtomically(target: File, text: String) {
        root.mkdirs()
        val temp = File.createTempFile(".${target.name}", ".tmp", root)
        try {
            temp.writeText(text)
            atomicMove(temp, target)
        } finally {
            temp.delete()
        }
    }

    private companion object {
        const val KERNEL = "kernel_blob.bin"
        const val MANIFEST = "manifest.json"

        fun atomicMove(from: File, to: File) {
            Files.move(
                from.toPath(),
                to.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        }

        fun hashOf(file: File): String {
            val digest = MessageDigest.getInstance("SHA-256")
            FileInputStream(file).use { input ->
                val buffer = ByteArray(64 * 1024)
                while (true) {
                    val n = input.read(buffer)
                    if (n == -1) break
                    digest.update(buffer, 0, n)
                }
            }
            return hex(digest.digest())
        }

        fun hex(bytes: ByteArray): String {
            val chars = "0123456789abcdef"
            val out = StringBuilder(bytes.size * 2)
            for (b in bytes) {
                val v = b.toInt() and 0xff
                out.append(chars[v shr 4]).append(chars[v and 0x0f])
            }
            return out.toString()
        }
    }
}
