package dev.perch.shell.wifi

import java.io.File
import java.io.IOException

/** What the shell boots. */
sealed class Mode {
    /** The kernel pushed over adb (`<root>/kernel_blob.bin`). */
    object Adb : Mode() {
        override fun toString(): String = "Adb"
    }

    /** The project synced over Wi-Fi. */
    data class Wifi(val projectId: String) : Mode()

    /** The shell's own launcher app. */
    object Launcher : Mode() {
        override fun toString(): String = "Launcher"
    }
}

private val shellVersionPattern = Regex("^[0-9][^\\s]*-perch-([0-9a-f]{12})-t[0-9a-f]{8}$")

/** The 12 hex characters of the engine of a perch shell version name, or null. */
fun engineRevOf(shellVersionName: String): String? =
    shellVersionPattern.matchEntire(shellVersionName)?.groupValues?.get(1)

/**
 * Decides what the shell boots, from the files under [root] (`filesDir/perch`).
 * Read-only.
 *
 * The newest wins, by time stamps, so neither side deletes the other's files:
 * the adb kernel (valid when stamped for [shellVersionName]) by its own time,
 * the Wi-Fi project (valid when current and built for this shell's engine) by
 * the time of the `current` pointer. A tie goes to Wi-Fi; neither valid: the
 * launcher.
 */
class ModeResolver(private val root: File, private val shellVersionName: String) {
    fun resolve(): Mode {
        val adb = adbTime()
        val wifi = wifiCandidate()
        return when {
            adb != null && wifi != null -> if (adb > wifi.second) Mode.Adb else Mode.Wifi(wifi.first)
            adb != null -> Mode.Adb
            wifi != null -> Mode.Wifi(wifi.first)
            else -> Mode.Launcher
        }
    }

    /** The time of a valid adb kernel, or null. */
    private fun adbTime(): Long? {
        val kernel = File(root, "kernel_blob.bin")
        val stamp = File(root, "kernel.shell")
        if (!kernel.isFile || !stamp.isFile) return null
        val text = try {
            stamp.readText().trim()
        } catch (e: IOException) {
            return null
        }
        return if (text == shellVersionName) kernel.lastModified() else null
    }

    /** The current Wi-Fi project and the pointer's time, or null. */
    private fun wifiCandidate(): Pair<String, Long>? {
        if (!root.isDirectory) return null
        val engine = engineRevOf(shellVersionName) ?: return null
        val store = ProjectStore(root)
        val id = store.current() ?: return null
        val manifest = store.manifest(id) ?: return null
        if (manifest.engineRev != engine) return null
        return id to store.currentFile().lastModified()
    }
}
