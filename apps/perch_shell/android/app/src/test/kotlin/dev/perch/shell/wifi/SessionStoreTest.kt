package dev.perch.shell.wifi

import java.io.File
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * `SessionStore` (`wifi/SessionStore.kt`): the pairing, under one root (in the
 * app `filesDir/perch`). Pure JVM.
 *
 * - `data class ServerInfo(host, port, name)`;
 * - `data class PairedSession(host, port, token, serverName, lastRev = 0)` with
 *   `val server: ServerInfo`; its `toString()` never contains the token;
 * - `SessionStore(root)`: `session(): PairedSession?` (null for none, a file
 *   that is unreadable or not an object, a missing host or token, an empty
 *   host or token, a port outside 1..65535; `serverName` defaults to the host,
 *   `lastRev` to 0 and is never negative), `save(session)` (also records its
 *   server as the last one), `markRev(rev)` (raises `lastRev`, never lowers
 *   it; nothing without a session), `recordRev(rev)` (sets `lastRev` exactly,
 *   lower too; nothing without a session), `clear()` (ends the pairing, KEEPS the last
 *   server), `lastServer(): ServerInfo?` (`server.json`; without it, or when it
 *   is unreadable, the session's server, else null) and `saveServer(server)`;
 * - files: `session.json` `{host, port, token, serverName, lastRev}` and
 *   `server.json` `{host, port, name}`; writes are atomic (temp file, rename)
 *   and leave no temporary file; the root is created on the first write.
 */
class SessionStoreTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var root: File
    private lateinit var store: SessionStore
    private val session = PairedSession("192.168.1.50", 8787, "tok-secret-7f3a", "dev-laptop")

    @Before
    fun setUp() {
        root = File(tmp.root, "perch")
        store = SessionStore(root)
    }

    private fun sessionFile() = File(root, "session.json")
    private fun serverFile() = File(root, "server.json")

    private fun writeSession(json: String) {
        root.mkdirs()
        sessionFile().writeText(json)
    }

    // -- the session -------------------------------------------------------

    @Test
    fun nothingAtFirst() {
        assertNull(store.session())
        assertNull(store.lastServer())
        assertFalse(root.exists())
    }

    @Test
    fun saveAndReadBack() {
        store.save(session)
        assertEquals(session, store.session())
        assertEquals(session, SessionStore(root).session())
    }

    @Test
    fun theFilesLookLikeThis() {
        store.save(session.copy(lastRev = 4))
        val s = JSONObject(sessionFile().readText())
        assertEquals("192.168.1.50", s.getString("host"))
        assertEquals(8787, s.getInt("port"))
        assertEquals("tok-secret-7f3a", s.getString("token"))
        assertEquals("dev-laptop", s.getString("serverName"))
        assertEquals(4, s.getInt("lastRev"))
        val server = JSONObject(serverFile().readText())
        assertEquals("192.168.1.50", server.getString("host"))
        assertEquals(8787, server.getInt("port"))
        assertEquals("dev-laptop", server.getString("name"))
    }

    @Test
    fun savingAgainReplaces() {
        store.save(session)
        store.save(session.copy(host = "10.0.0.9", token = "other-token", lastRev = 2))
        assertEquals("10.0.0.9", store.session()!!.host)
        assertEquals("other-token", store.session()!!.token)
        assertEquals(2, store.session()!!.lastRev)
        assertEquals("10.0.0.9", store.lastServer()!!.host)
    }

    @Test
    fun noTemporaryFileIsLeft() {
        store.save(session)
        store.save(session.copy(lastRev = 1))
        store.markRev(5)
        store.saveServer(ServerInfo("h", 1, "n"))
        assertEquals(listOf("server.json", "session.json"), root.list()!!.sorted())
    }

    @Test
    fun theRootIsCreated() {
        assertFalse(root.exists())
        store.saveServer(ServerInfo("h", 1, "n"))
        assertTrue(File(root, "server.json").isFile)
    }

    @Test
    fun theServerNameDefaultsToTheHost() {
        writeSession("""{"host":"h.local","port":8787,"token":"t"}""")
        assertEquals("h.local", store.session()!!.serverName)
    }

    @Test
    fun aMissingOrNegativeLastRevIsZero() {
        writeSession("""{"host":"h","port":1,"token":"t"}""")
        assertEquals(0, store.session()!!.lastRev)
        writeSession("""{"host":"h","port":1,"token":"t","lastRev":-3}""")
        assertEquals(0, store.session()!!.lastRev)
    }

    // -- lastRev -----------------------------------------------------------

    @Test
    fun markRevRaisesLastRev() {
        store.save(session)
        store.markRev(3)
        assertEquals(3, store.session()!!.lastRev)
        store.markRev(7)
        assertEquals(7, store.session()!!.lastRev)
    }

    @Test
    fun markRevNeverLowersIt() {
        store.save(session.copy(lastRev = 5))
        store.markRev(2)
        store.markRev(5)
        assertEquals(5, store.session()!!.lastRev)
    }

    // `recordRev(rev)` sets `lastRev` exactly, lower included: after a `perch
    // serve` restart its revisions start again at 1, below what this phone had
    // seen, and `markRev` would never record them.
    @Test
    fun recordRevSetsItExactlyAlsoLower() {
        store.save(session.copy(lastRev = 5))
        store.recordRev(1)
        assertEquals(1, store.session()!!.lastRev)
        store.recordRev(7)
        assertEquals(7, store.session()!!.lastRev)
        store.recordRev(7)
        assertEquals(7, store.session()!!.lastRev)
        store.recordRev(0)
        assertEquals(0, store.session()!!.lastRev)
    }

    @Test
    fun recordRevDoesNothingWithoutASession() {
        store.recordRev(3)
        assertNull(store.session())
        assertFalse(File(root, "session.json").exists())
        store.save(session)
        store.clear()
        store.recordRev(3)
        assertNull(store.session())
    }

    @Test
    fun recordRevKeepsTheRestOfTheSession() {
        store.save(session.copy(lastRev = 5))
        store.recordRev(1)
        assertEquals(session.copy(lastRev = 1), store.session())
        assertEquals(session.server, store.lastServer())
        assertEquals(listOf("server.json", "session.json"), root.list()!!.sorted())
    }

    @Test
    fun markRevStillOnlyRaises() {
        store.save(session.copy(lastRev = 5))
        store.markRev(1)
        assertEquals(5, store.session()!!.lastRev)
    }

    @Test
    fun lastRevIsALongAndSurvivesAFile() {
        val big = 1_796_722_200_000L
        store.save(session.copy(lastRev = big))
        assertEquals(big, SessionStore(root).session()!!.lastRev)
        store.recordRev(big + 1)
        assertEquals(big + 1, store.session()!!.lastRev)
        store.markRev(big + 5)
        assertEquals(big + 5, store.session()!!.lastRev)
        store.markRev(1)
        assertEquals(big + 5, store.session()!!.lastRev)
        assertEquals(big + 5, JSONObject(File(root, "session.json").readText()).getLong("lastRev"))
    }

    @Test
    fun anOldSmallLastRevStillLoads() {
        File(root, "session.json").also { it.parentFile.mkdirs() }.writeText(
            """{"host":"h","port":1,"token":"t","serverName":"n","lastRev":7}""",
        )
        assertEquals(7L, store.session()!!.lastRev)
    }

    @Test
    fun markRevKeepsTheRestOfTheSession() {
        store.save(session)
        store.markRev(9)
        assertEquals(session.copy(lastRev = 9), store.session())
    }

    @Test
    fun markRevWithoutASessionDoesNothing() {
        store.markRev(4)
        assertNull(store.session())
        assertFalse(sessionFile().exists())
    }

    // -- clear and the last server ----------------------------------------

    @Test
    fun clearEndsThePairing() {
        store.save(session)
        store.clear()
        assertNull(store.session())
        assertFalse(sessionFile().exists())
    }

    @Test
    fun theLastServerSurvivesAClear() {
        store.save(session)
        store.clear()
        assertEquals(ServerInfo("192.168.1.50", 8787, "dev-laptop"), store.lastServer())
        assertTrue(serverFile().isFile)
    }

    @Test
    fun clearTwiceOrWithNothingIsFine() {
        store.clear()
        store.save(session)
        store.clear()
        store.clear()
    }

    @Test
    fun aNewPairingReplacesTheLastServer() {
        store.save(session)
        store.clear()
        store.save(PairedSession("10.1.1.1", 9000, "t2", "office"))
        assertEquals(ServerInfo("10.1.1.1", 9000, "office"), store.lastServer())
    }

    @Test
    fun withoutServerJsonTheSessionsServerIsTheLast() {
        store.save(session)
        serverFile().delete()
        assertEquals(session.server, store.lastServer())
    }

    @Test
    fun anUnreadableServerJsonFallsBackToTheSession() {
        store.save(session)
        serverFile().writeText("{{{ not json")
        assertEquals(session.server, store.lastServer())
        store.clear()
        assertNull(store.lastServer())
    }

    @Test
    fun saveServerAloneWorks() {
        store.saveServer(ServerInfo("h.local", 8787, "laptop"))
        assertEquals(ServerInfo("h.local", 8787, "laptop"), store.lastServer())
        assertNull(store.session())
    }

    @Test
    fun theLastServerNameDefaultsToTheHost() {
        root.mkdirs()
        serverFile().writeText("""{"host":"h.local","port":8787}""")
        assertEquals(ServerInfo("h.local", 8787, "h.local"), store.lastServer())
    }

    @Test
    fun aServerWithABadPortIsNotUsed() {
        root.mkdirs()
        for (port in listOf(0, -1, 65536, 99999)) {
            serverFile().writeText("""{"host":"h","port":$port,"name":"n"}""")
            assertNull("port $port", store.lastServer())
        }
    }

    // -- corrupt files -----------------------------------------------------

    @Test
    fun corruptSessionFilesAreNull() {
        for (text in listOf(
            "", "   ", "not json", "{", "[]", "null", "\"x\"", "12",
            "{}",
            """{"host":"h","port":1}""",
            """{"host":"h","token":"t"}""",
            """{"port":1,"token":"t"}""",
            """{"host":"","port":1,"token":"t"}""",
            """{"host":"h","port":1,"token":""}""",
            """{"host":"h","port":0,"token":"t"}""",
            """{"host":"h","port":65536,"token":"t"}""",
            """{"host":"h","port":-5,"token":"t"}""",
            """{"host":"h","port":"x","token":"t"}""",
            """{"host":"h","port":1,"token":null}""",
        )) {
            writeSession(text)
            assertNull("session.json = $text", store.session())
        }
    }

    @Test
    fun aBinarySessionFileIsNull() {
        root.mkdirs()
        sessionFile().writeBytes(byteArrayOf(0xff.toByte(), 0xfe.toByte(), 0x00, 0x01, 0x7b))
        assertNull(store.session())
    }

    @Test
    fun aCorruptSessionCanBeOverwritten() {
        writeSession("garbage")
        store.save(session)
        assertEquals(session, store.session())
    }

    @Test
    fun markRevOnACorruptSessionDoesNothing() {
        writeSession("garbage")
        store.markRev(3)
        assertEquals("garbage", sessionFile().readText())
    }

    // -- the token ---------------------------------------------------------

    @Test
    fun theTokenIsNeverInToString() {
        val text = session.toString()
        assertFalse(text, text.contains("tok-secret-7f3a"))
        assertFalse(text.contains("token"))
        assertTrue(text.contains("192.168.1.50"))
        assertTrue(text.contains("8787"))
        assertTrue(text.contains("dev-laptop"))
    }

    @Test
    fun theTokenIsNeverInTheServerFileOrTheServerInfo() {
        store.save(session)
        assertFalse(serverFile().readText().contains("tok-secret-7f3a"))
        assertFalse(session.server.toString().contains("tok-secret-7f3a"))
    }

    @Test
    fun theTokenIsNeverInAStringOfTheStoreItself() {
        assertFalse(store.toString().contains("tok"))
    }

    // -- values ------------------------------------------------------------

    @Test
    fun valueEquality() {
        assertEquals(session, session.copy())
        assertNotEquals(session, session.copy(token = "other"))
        assertNotEquals(session, session.copy(lastRev = 1))
        assertEquals(ServerInfo("h", 1, "n"), ServerInfo("h", 1, "n"))
        assertEquals(session.server, ServerInfo("192.168.1.50", 8787, "dev-laptop"))
    }
}
