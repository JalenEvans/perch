package dev.perch.shell.wifi

import java.io.File
import java.io.IOException

/**
 * One-shot hand-offs across a restart, under [root] (`filesDir/perch`):
 * - a launcher request (`launcher.request`): the next start shows the
 *   launcher whatever [ModeResolver] says (the dev menu's "Back to Perch",
 *   which must also win over a valid adb kernel);
 * - a pending link (`link.pending`): a `perch://connect` link that arrived
 *   while a project ran, for the launcher to pair with after the restart.
 * Each is consumed by its `take` call. Pure JVM.
 */
class LaunchFlags(val root: File) {
    private val launcherFile get() = File(root, "launcher.request")
    private val linkFile get() = File(root, "link.pending")

    fun requestLauncher() {
        root.mkdirs()
        launcherFile.writeText("1")
    }

    /** Whether a launcher was requested; the request is used up. */
    fun takeLauncherRequest(): Boolean {
        val requested = launcherFile.isFile
        if (requested) launcherFile.delete()
        return requested
    }

    fun savePendingLink(url: String) {
        root.mkdirs()
        linkFile.writeText(url)
    }

    /** The pending link, if any; it is used up. */
    fun takePendingLink(): String? {
        if (!linkFile.isFile) return null
        val url = try {
            linkFile.readText().trim()
        } catch (e: IOException) {
            null
        }
        linkFile.delete()
        return url?.ifEmpty { null }
    }
}
