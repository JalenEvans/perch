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

/** The 12 hex characters of the engine of a perch version name (`-t` or `-p`), or null. */
fun engineRevOf(shellVersionName: String): String? = parseShellBuild(shellVersionName)?.engineRev

/** The 8 hex characters after `-t` (or `-p`) of a perch version name, or null. */
fun shellKeyOf(shellVersionName: String): String? = parseShellBuild(shellVersionName)?.key

/** `perch setup --shell project[ --flavor <f>]`, then `flutter run -d perch`. */
private fun projectShellCommands(flavor: String?): String =
    "`perch setup --shell project${if (flavor == null) "" else " --flavor $flavor"}`, " +
        "then `flutter run -d perch`"

/** How [shellVersionName] reads in a message: its `-t`/`-p` part, or what it is. */
private fun describeBuild(shellVersionName: String): String {
    val build = parseShellBuild(shellVersionName) ?: return "not a Perch build"
    return when (build.kind) {
        ShellKind.GENERIC -> "the generic Perch shell -t${build.key}"
        ShellKind.PROJECT -> "the project shell -p${build.key}"
    }
}

/**
 * Null when a project whose manifest says [manifestShellKey] of [kind] can
 * boot in the installed build [shellVersionName] (the same kind and key);
 * else what to tell the user. A `-t` and a `-p` build are never
 * interchangeable, whatever their keys (other native code). When either
 * side is a project shell the message gives the commands that rebuild it
 * (with [flavor] when known); a purely generic mismatch never speaks of
 * `--shell`.
 */
fun incompatibleShellMessage(
    manifestShellKey: String?,
    shellVersionName: String,
    kind: ShellKind = ShellKind.GENERIC,
    flavor: String? = null,
): String? {
    val installed = parseShellBuild(shellVersionName)
    val project = kind == ShellKind.PROJECT || installed?.kind == ShellKind.PROJECT
    if (manifestShellKey == null) {
        return if (project) {
            "Perch does not know which build this project needs. Rebuild this project " +
                "from your laptop: run ${projectShellCommands(flavor)} (over adb) to install " +
                "its project shell, then `flutter run -d perch-wifi`."
        } else {
            "Perch does not know which shell this project was built for. " +
                "Rebuild this project from your laptop (flutter run -d perch-wifi)."
        }
    }
    if (isShellCompatible(manifestShellKey, shellVersionName, kind)) return null
    val needed = "-${kind.versionLetter}$manifestShellKey"
    if (!project) {
        return "This project needs a different Perch shell ($needed): its native plugins " +
            "differ from the installed one. Run `flutter run -d perch` once from " +
            "that project (over adb) to install its shell."
    }
    val what = if (kind == ShellKind.PROJECT) "its project shell" else "the generic Perch shell"
    return "This project needs $what $needed, but this app is " +
        "${describeBuild(shellVersionName)}. From that project, run " +
        "${projectShellCommands(flavor)} (over adb) to install the matching project shell."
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
 * What the launcher (or a project app) says about a stored project, null when
 * it can run here: the engine first (another engine needs another Flutter, so
 * a shell rebuild alone cannot help), then the shell's kind and key. For a
 * project shell, the engine message also gives the rebuild commands.
 */
fun incompatibleProjectMessage(
    manifestEngineRev: String?,
    manifestShellKey: String?,
    shellVersionName: String,
    kind: ShellKind = ShellKind.GENERIC,
    flavor: String? = null,
): String? {
    incompatibleEngineMessage(manifestEngineRev, shellVersionName)?.let { message ->
        val project = kind == ShellKind.PROJECT ||
            parseShellBuild(shellVersionName)?.kind == ShellKind.PROJECT
        return if (project) {
            "$message Rebuild the project shell with that Flutter: ${projectShellCommands(flavor)}."
        } else {
            message
        }
    }
    return incompatibleShellMessage(manifestShellKey, shellVersionName, kind, flavor)
}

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

/**
 * Whether a project needing [manifestShellKey] of [kind] can boot in
 * [shellVersionName]: the installed build is of that kind with that key.
 */
fun isShellCompatible(
    manifestShellKey: String?,
    shellVersionName: String,
    kind: ShellKind = ShellKind.GENERIC,
): Boolean {
    if (manifestShellKey == null) return false
    val build = parseShellBuild(shellVersionName) ?: return false
    return build.kind == kind && build.key == manifestShellKey
}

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
        if (!isShellCompatible(manifest.shellKey, shellVersionName, manifest.shellKind)) return null
        return id to store.currentFile().lastModified()
    }
}
