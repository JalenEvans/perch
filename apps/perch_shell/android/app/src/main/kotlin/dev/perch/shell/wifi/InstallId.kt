package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.SecureRandom
import java.util.Base64

private val installIdPattern = Regex("^[A-Za-z0-9_-]{16,64}$")

/** Whether [id] is an install id: 16..64 letters, digits, `_` and `-`. */
fun isValidInstallId(id: String): Boolean = installIdPattern.matches(id)

/** A new random install id (16 random bytes, URL-safe base64: 22 characters). */
fun newInstallId(): String {
    val bytes = ByteArray(16)
    SecureRandom().nextBytes(bytes)
    return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes)
}

/**
 * The id that tells `perch serve` it is the same phone when this shell pairs
 * again, kept in `<root>/install.id` ([root]: the shell's `filesDir/perch`).
 * Made once (by [generate]); a file without a valid id is replaced. Private:
 * never logged.
 */
class InstallIdStore(private val root: File, private val generate: () -> String = ::newInstallId) {
    private var cached: String? = null

    private val file get() = File(root, "install.id")

    /** The id, made and written on first use. */
    @Synchronized
    fun get(): String {
        cached?.let { return it }
        val stored = read()
        if (stored != null) return stored.also { cached = it }
        val id = generate()
        write(id)
        cached = id
        return id
    }

    private fun read(): String? = try {
        if (file.isFile) file.readText(Charsets.UTF_8).trim().takeIf(::isValidInstallId) else null
    } catch (e: IOException) {
        null
    }

    /** Written whole (a temp file renamed over it); a failure keeps it in memory only. */
    private fun write(id: String) {
        try {
            root.mkdirs()
            val temp = File(root, ".install.id.part-${System.nanoTime()}")
            try {
                temp.writeText(id, Charsets.UTF_8)
                Files.move(temp.toPath(), file.toPath(), StandardCopyOption.REPLACE_EXISTING)
            } finally {
                temp.delete()
            }
        } catch (e: IOException) {
            // This run still uses the id; the next start makes another.
        }
    }
}
