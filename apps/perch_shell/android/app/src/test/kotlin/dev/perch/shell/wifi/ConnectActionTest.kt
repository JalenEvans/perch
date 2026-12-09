package dev.perch.shell.wifi

import java.io.File
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Before
import org.junit.Rule
import org.junit.Test
import org.junit.rules.TemporaryFolder

/**
 * What the project app does with a connect link (T-3, SF2). Any app or web
 * page can open `perch://connect`, so nothing pairs until the user confirms,
 * and only a server on the local network is offered.
 *
 * - `fun isLanServerHost(host: String): Boolean`: a dotted IPv4 literal (no
 *   leading zeros, nothing around it) in 10/8, 172.16/12, 192.168/16 or
 *   169.254/16;
 * - `sealed class ConnectAction`: `data class Prompt(val host: String,
 *   val port: Int, val code: String)`, `data class Restart(val serverName:
 *   String)`, `data class ShowError(val message: String)`, `object Ignore`;
 * - `fun connectPrompt(link: String?): ConnectAction`: Ignore for what
 *   `parseLink` rejects, ShowError naming the host for a host that is not
 *   LAN, else Prompt. It pairs and saves nothing;
 * - `fun confirmConnect(prompt: ConnectAction.Prompt, sessions: SessionStore,
 *   pairWith: (ConnectLink) -> PairOutcome): ConnectAction`: the only way to
 *   pair, called when the user confirms. It checks the host again; Paired
 *   saves the session BEFORE returning Restart; Failed or an exception is
 *   ShowError (never thrown), keeping an earlier pairing;
 * - `handleConnectLink` is removed.
 */
class ConnectActionTest {
    @get:Rule
    val tmp = TemporaryFolder()

    private lateinit var sessions: SessionStore
    private val link = "perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X"
    private val prompt = ConnectAction.Prompt("192.168.1.50", 8787, "K7MQ3X")
    private val session = PairedSession("192.168.1.50", 8787, "token-1", "dev-laptop")

    @Before
    fun setUp() {
        sessions = SessionStore(File(tmp.root, "perch"))
    }

    // -- which servers ------------------------------------------------------

    @Test
    fun privateAndLinkLocalAddressesAreLan() {
        for (host in listOf(
            "10.0.0.1", "10.255.255.255", "172.16.0.1", "172.31.255.254", "192.168.0.1",
            "192.168.255.255", "169.254.1.1",
        )) {
            assertTrue(host, isLanServerHost(host))
        }
    }

    @Test
    fun everythingElseIsNot() {
        for (host in listOf(
            "8.8.8.8", "11.0.0.1", "9.255.255.255", "172.15.255.255", "172.32.0.1",
            "192.167.1.1", "192.169.1.1", "169.253.1.1", "169.255.1.1", "100.64.0.1",
            "127.0.0.1", "127.1.2.3", "0.0.0.0", "255.255.255.255", "224.0.0.1",
            "localhost", "laptop.local", "192.168.1.50.evil.example", "10.example.com",
            "::1", "fe80::1", "[fd00::1]", "::ffff:192.168.1.1",
            "", " ", "192.168.1", "192.168.1.1.1", "192.168.1.256", "192.168.1.-1",
            "192.168.01.1", "010.0.0.1", "0x0a.0.0.1", "3232235777", " 192.168.1.1",
            "192.168.1.1 ", "192.168.1.1\n", "192.168..1", "\u0661\u0660.0.0.1",
        )) {
            assertFalse("\"$host\"", isLanServerHost(host))
        }
    }

    // -- the prompt ---------------------------------------------------------

    @Test
    fun aLanLinkAsksFirst() {
        assertEquals(prompt, connectPrompt(link))
        assertEquals(prompt, connectPrompt("http://192.168.1.50:8787/c/K7MQ3X"))
        assertNull(sessions.session())
    }

    @Test
    fun aServerOutsideTheLanIsRefusedByName() {
        for (host in listOf("8.8.8.8", "evil.example", "127.0.0.1")) {
            val action = connectPrompt("perch://connect?host=$host&port=8787&code=K7MQ3X")
            assertTrue("$action", action is ConnectAction.ShowError)
            assertTrue((action as ConnectAction.ShowError).message.contains(host))
        }
    }

    @Test
    fun anInvalidLinkIsIgnored() {
        for (bad in listOf(null, "", "nonsense", "perch://connect", "https://x/c/K7MQ3X")) {
            assertEquals("$bad", ConnectAction.Ignore, connectPrompt(bad))
        }
    }

    @Test
    fun theOldOneStepPairingIsGone() {
        val methods = Class.forName("dev.perch.shell.wifi.ConnectActionKt").declaredMethods
        assertTrue(methods.none { it.name == "handleConnectLink" })
    }

    // -- confirmed -----------------------------------------------------------

    private fun failed(error: String): String =
        (confirmConnect(prompt, sessions) { PairOutcome.Failed(error) } as ConnectAction.ShowError).message

    @Test
    fun confirmingPairsSavesAndRestarts() {
        var seen: ConnectLink? = null
        val action = confirmConnect(prompt, sessions) { seen = it; PairOutcome.Paired(session) }
        assertEquals(ConnectLink("192.168.1.50", 8787, "K7MQ3X"), seen)
        assertEquals(ConnectAction.Restart("dev-laptop"), action)
        assertEquals(session, sessions.session())
    }

    @Test
    fun aPromptForAPublicServerNeverPairs() {
        var calls = 0
        val action = confirmConnect(ConnectAction.Prompt("8.8.8.8", 8787, "K7MQ3X"), sessions) {
            calls++
            PairOutcome.Paired(session)
        }
        assertTrue(action is ConnectAction.ShowError)
        assertEquals(0, calls)
        assertNull(sessions.session())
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
        val action = confirmConnect(prompt, sessions) { throw IllegalStateException("boom") }
        assertTrue((action as ConnectAction.ShowError).message.contains("boom"))
        assertNull(sessions.session())
    }
}
