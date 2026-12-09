package dev.perch.shell.wifi

import java.io.File
import java.io.IOException
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import org.json.JSONException
import org.json.JSONObject

/** A `perch serve` as the launcher shows it. */
data class ServerInfo(val host: String, val port: Int, val name: String)

/**
 * The pairing with a `perch serve`: where it is, the bearer [token], its
 * name, and [lastRev], the newest session revision this phone has taken (so
 * going back to the launcher does not pull the same session again).
 */
data class PairedSession(
    val host: String,
    val port: Int,
    val token: String,
    val serverName: String,
    val lastRev: Long = 0,
) {
    val server: ServerInfo get() = ServerInfo(host, port, serverName)

    // Never the token.
    override fun toString(): String = "PairedSession($host:$port, $serverName, rev $lastRev)"
}

/**
 * The pairing, kept under [root] (`filesDir/perch`, app-private):
 * `session.json` while paired, and `server.json`, the last server used, which
 * stays after a disconnect so the launcher can offer it again. Writes are
 * atomic (a temp file, then a rename). Pure JVM.
 */
class SessionStore(val root: File) {
    private val sessionFile get() = File(root, "session.json")
    private val serverFile get() = File(root, "server.json")

    /** The pairing, or null (none, or an unreadable file). */
    fun session(): PairedSession? {
        val json = read(sessionFile) ?: return null
        return try {
            val host = json.getString("host")
            val port = json.getInt("port")
            val token = json.getString("token")
            if (host.isEmpty() || port !in 1..65535 || token.isEmpty()) return null
            PairedSession(
                host = host,
                port = port,
                token = token,
                serverName = json.optString("serverName", host),
                lastRev = json.optLong("lastRev", 0).coerceAtLeast(0),
            )
        } catch (e: JSONException) {
            null
        }
    }

    /** Stores [session] (and its server as the last one used). */
    fun save(session: PairedSession) {
        write(
            sessionFile,
            JSONObject()
                .put("host", session.host)
                .put("port", session.port)
                .put("token", session.token)
                .put("serverName", session.serverName)
                .put("lastRev", session.lastRev),
        )
        saveServer(session.server)
    }

    /** Records that the session [rev] was taken. */
    fun markRev(rev: Long) {
        val session = session() ?: return
        if (rev > session.lastRev) save(session.copy(lastRev = rev))
    }

    /**
     * Records that the session [rev] of the perch serve this phone talks to
     * now was taken: `lastRev` becomes exactly [rev], also when that is LOWER.
     * perch serve counts revisions in memory, so a restarted one publishes
     * rev 1 again; keeping a higher rev of the previous one would make every
     * poll (`since=<lastRev>`) differ from the published rev and be answered
     * at once with the same session, for ever.
     */
    fun recordRev(rev: Long) {
        val session = session() ?: return
        if (rev != session.lastRev) save(session.copy(lastRev = rev))
    }

    /** Ends the pairing; the last server is kept. */
    fun clear() {
        sessionFile.delete()
    }

    /** The last server used, paired or not. */
    fun lastServer(): ServerInfo? {
        val json = read(serverFile) ?: return session()?.server
        return try {
            val host = json.getString("host")
            val port = json.getInt("port")
            if (host.isEmpty() || port !in 1..65535) null
            else ServerInfo(host, port, json.optString("name", host))
        } catch (e: JSONException) {
            null
        }
    }

    fun saveServer(server: ServerInfo) {
        write(
            serverFile,
            JSONObject().put("host", server.host).put("port", server.port).put("name", server.name),
        )
    }

    private fun read(file: File): JSONObject? {
        if (!file.isFile) return null
        return try {
            JSONObject(file.readText())
        } catch (e: JSONException) {
            null
        } catch (e: IOException) {
            null
        }
    }

    private fun write(target: File, json: JSONObject) {
        root.mkdirs()
        val temp = File.createTempFile(".${target.name}", ".tmp", root)
        try {
            temp.writeText(json.toString())
            Files.move(
                temp.toPath(),
                target.toPath(),
                StandardCopyOption.ATOMIC_MOVE,
                StandardCopyOption.REPLACE_EXISTING,
            )
        } finally {
            temp.delete()
        }
    }
}
