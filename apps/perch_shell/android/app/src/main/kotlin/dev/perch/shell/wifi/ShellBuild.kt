package dev.perch.shell.wifi

/** The two kinds of Perch builds a project can run in. */
enum class ShellKind(val wireName: String, val versionLetter: Char) {
    /** The generic Perch shell: `-t<key>` (template, recipe, plugins, manifest). */
    GENERIC("generic", 't'),

    /** A project shell (the app's own debug build): `-p<native fingerprint>`. */
    PROJECT("project", 'p');

    companion object {
        /** The kind named [name] on the wire, or null. */
        fun fromWireName(name: String): ShellKind? = values().firstOrNull { it.wireName == name }
    }
}

/** What an installed build's version name says it is. */
data class ShellBuild(val engineRev: String, val kind: ShellKind, val key: String)

private val shellBuildPattern = Regex("^[0-9][^\\s]*-perch-([0-9a-f]{12})-([tp])([0-9a-f]{8})$")

/**
 * The build a perch version name describes: `<flutter>-perch-<engine12>-t<key8>`
 * is a generic shell, `-p<fp8>` a project shell; anything else is null.
 */
fun parseShellBuild(shellVersionName: String): ShellBuild? {
    val match = shellBuildPattern.matchEntire(shellVersionName) ?: return null
    val (engine, letter, key) = match.destructured
    val kind = if (letter == "t") ShellKind.GENERIC else ShellKind.PROJECT
    return ShellBuild(engine, kind, key)
}
