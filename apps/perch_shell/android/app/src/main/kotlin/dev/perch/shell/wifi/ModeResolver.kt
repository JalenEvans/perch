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

private val shellVersionPattern = Regex("^[0-9][^\\s]*-perch-([0-9a-f]{12})-t([0-9a-f]{8})$")

/** The 12 hex characters of the engine of a perch shell version name, or null. */
fun engineRevOf(shellVersionName: String): String? =
    shellVersionPattern.matchEntire(shellVersionName)?.groupValues?.get(1)

/** The 8 hex characters after `-t` of a perch shell version name, or null. */
fun shellKeyOf(shellVersionName: String): String? =
    shellVersionPattern.matchEntire(shellVersionName)?.groupValues?.get(2)

/**
 * Null when a project whose manifest says [manifestShellKey] can boot in the
 * installed shell [shellVersionName] (the keys are equal and known); else
 * what to tell the user. A project cached for another generic shell expects
 * other native plugin versions and would crash (ClassNotFoundException).
 */
fun incompatibleShellMessage(manifestShellKey: String?, shellVersionName: String): String? {
    if (manifestShellKey == null) {
        return "Perch does not know which shell this project was built for. " +
            "Rebuild this project from your laptop (flutter run -d perch-wifi)."
    }
    if (manifestShellKey == shellKeyOf(shellVersionName)) return null
    return "This project needs a different Perch shell: its native plugins " +
        "differ from the installed one. Run `flutter run -d perch` once from " +
        "that project (over adb) to install its shell."
}

/**
 * Null when a project built for Flutter engine [manifestEngineRev] can run in
 * the installed shell [shellVersionName] (the same engine); else what to tell
 * the user. An unknown (null) project engine is never compatible.
 */
fun incompatibleEngineMessage(manifestEngineRev: String?, shellVersionName: String): String? {
    if (manifestEngineRev == null) {
        return "Perch does not know which Flutter engine this project was built for. " +
            "Rebuild this project from your laptop (flutter run -d perch-wifi)."
    }
    val engine = engineRevOf(shellVersionName)
    if (manifestEngineRev == engine) return null
    return "This project needs Flutter engine $manifestEngineRev; this Perch is for " +
        "${engine ?: "an unknown engine"}."
}

/**
 * What the launcher says about a stored project, null when it can run here:
 * the engine first (another engine needs another Flutter, so a shell rebuild
 * cannot help), then the generic shell's key.
 */
fun incompatibleProjectMessage(
    manifestEngineRev: String?,
    manifestShellKey: String?,
    shellVersionName: String,
): String? =
    incompatibleEngineMessage(manifestEngineRev, shellVersionName)
        ?: incompatibleShellMessage(manifestShellKey, shellVersionName)

/**
 * What MainActivity boots, from what [ModeResolver] said ([resolved]): the
 * launcher when it was requested, or when the app was started by a valid
 * connect or landing link ([launchLink]: the user scanned a code to pair,
 * which the launcher does); else [resolved].
 */
fun resolveStartMode(resolved: Mode, launchLink: String?, launcherRequested: Boolean): Mode {
    if (launcherRequested) return Mode.Launcher
    if (launchLink != null && parseLink(launchLink) != null) return Mode.Launcher
    return resolved
}

/** Whether [manifestShellKey] can boot in [shellVersionName]. */
fun isShellCompatible(manifestShellKey: String?, shellVersionName: String): Boolean =
    incompatibleShellMessage(manifestShellKey, shellVersionName) == null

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
        // Built for another generic shell (other native plugins), or unknown:
        // booting it would crash. Fall back to adb or the launcher.
        if (!isShellCompatible(manifest.shellKey, shellVersionName)) return null
        return id to store.currentFile().lastModified()
    }
}
