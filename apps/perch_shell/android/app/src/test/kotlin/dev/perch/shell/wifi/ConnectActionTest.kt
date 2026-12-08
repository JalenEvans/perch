package dev.perch.shell.wifi

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * What the project app does with a connect link (T-3).
 *
 * - `sealed class ConnectAction`: `data class Restart(val serverName: String)`,
 *   `data class ShowError(val message: String)`, `object Ignore`;
 * - `fun handleConnectLink(link: String?, sessions: SessionStore,
 *   pairWith: (ConnectLink) -> PairOutcome): ConnectAction`: a link `parseLink`
 *   rejects is Ignore and nothing is paired; Paired saves the session BEFORE
 *   returning Restart; Failed or an exception is ShowError (never thrown),
 *   saving nothing and keeping an earlier pairing.
 */
class ConnectActionTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var sessions: SessionStore
    private val link = "perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X"
    private val session = PairedSession("192.168.1.50", 8787, "token-1", "dev-laptop")

    @Before
    fun setUp() {
        sessions = SessionStore(File(tmp.root, "perch"))
    }

    private fun failed(error: String): String =
        (handleConnectLink(link, sessions) { PairOutcome.Failed(error) } as ConnectAction.ShowError).message

    @Test
    fun anInvalidLinkIsIgnoredWithoutPairing() {
        for (bad in listOf(null, "", "nonsense", "perch://connect", "https://x/c/K7MQ3X")) {
            var calls = 0
            val action = handleConnectLink(bad, sessions) { calls++; PairOutcome.Paired(session) }
            assertEquals("$bad", ConnectAction.Ignore, action)
            assertEquals(0, calls)
            assertNull(sessions.session())
        }
    }

    @Test
    fun pairingSavesAndRestarts() {
        var seen: ConnectLink? = null
        val action = handleConnectLink(link, sessions) { seen = it; PairOutcome.Paired(session) }
        assertEquals(ConnectLink("192.168.1.50", 8787, "K7MQ3X"), seen)
        assertEquals(ConnectAction.Restart("dev-laptop"), action)
        assertEquals(session, sessions.session())
    }

    @Test
    fun theKnownErrorsReadAsSentences() {
        assertTrue(failed("wrong_code").contains("code", ignoreCase = true))
        assertTrue(failed("expired").contains("expired"))
        assertTrue(failed("locked").contains("Too many"))
        val unreachable = failed("unreachable")
        assertTrue(unreachable, unreachable.contains("192.168.1.50:8787"))
        assertTrue(unreachable, unreachable.contains("Wi-Fi"))
        assertTrue(failed("wrong_code") != "wrong_code")
        assertTrue(failed("Server said no").contains("Server said no"))
    }

    @Test
    fun aFailureKeepsAnEarlierPairing() {
        sessions.save(session)
        failed("expired")
        assertEquals(session, sessions.session())
    }

    @Test
    fun anExceptionIsAnError() {
        val action = handleConnectLink(link, sessions) { throw IllegalStateException("boom") }
        assertTrue((action as ConnectAction.ShowError).message.contains("boom"))
        assertNull(sessions.session())
    }
}
