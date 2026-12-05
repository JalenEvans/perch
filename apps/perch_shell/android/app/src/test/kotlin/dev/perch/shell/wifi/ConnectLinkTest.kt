package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pairing codes and the two links that carry them (`wifi/ConnectLink.kt`),
 * the Kotlin counterpart of the Dart `protocol_codes_test.dart`.
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM):
 * - `const val PAIRING_CODE_ALPHABET = "ABCDEFGHJKMNPQRSTUVWXYZ23456789"` (31
 *   characters, no 0 O 1 I L) and `const val PAIRING_CODE_LENGTH = 6`;
 * - `fun parsePairingCode(input: String): String?`: trims, ignores spaces and
 *   hyphens, upper-cases; null unless that gives six alphabet characters;
 * - `fun formatPairingCode(code: String): String`: `K7M-Q3X`;
 * - `data class ConnectLink(val host: String, val port: Int, val code: String)`;
 * - `fun parseConnectLink(text: String): ConnectLink?` for
 *   `perch://connect?host=<h>&port=<p>&code=<c>` (any query order, extra
 *   parameters ignored); `fun parseLandingUrl(text: String): ConnectLink?` for
 *   `http://<h>:<p>/c/<CODE>` (an explicit port, nothing else in the path, no
 *   user info); `fun parseLink(text: String): ConnectLink?`: the text trimmed,
 *   then either of them;
 * - a host is letters, numbers, dots and hyphens; a port is 1..65535; the code
 *   goes through `parsePairingCode` (lower case is fine, the result is
 *   upper case); anything else gives null, never an exception.
 */
class ConnectLinkTest {
    private val link = ConnectLink("192.168.1.50", 8787, "K7MQ3X")

    // -- the code ----------------------------------------------------------

    @Test
    fun theAlphabetIsTheUnambiguousOne() {
        assertEquals("ABCDEFGHJKMNPQRSTUVWXYZ23456789", PAIRING_CODE_ALPHABET)
        assertEquals(31, PAIRING_CODE_ALPHABET.length)
        assertEquals(31, PAIRING_CODE_ALPHABET.toSet().size)
        assertEquals(6, PAIRING_CODE_LENGTH)
        for (bad in "0O1IL") assertTrue(!PAIRING_CODE_ALPHABET.contains(bad))
    }

    @Test
    fun aCodeAsGenerated() {
        assertEquals("K7MQ3X", parsePairingCode("K7MQ3X"))
    }

    @Test
    fun lowerCaseIsAcceptedAndUpperCased() {
        assertEquals("K7MQ3X", parsePairingCode("k7mq3x"))
    }

    @Test
    fun spacesAndHyphensAreIgnored() {
        assertEquals("K7MQ3X", parsePairingCode("K7M-Q3X"))
        assertEquals("K7MQ3X", parsePairingCode("K7M Q3X"))
        assertEquals("K7MQ3X", parsePairingCode("  k7m-q3x \n"))
    }

    @Test
    fun whatIsNotACodeIsNull() {
        for (bad in listOf(
            "", "K7MQ3", "K7MQ3XA", "K7MQ3O", "K7MQ30", "K7MQ31", "K7MQ3I", "K7MQ3L",
            "K7MQ3!", "K7MQ3é", "------", "K7M\tQ3X!",
        )) {
            assertNull("\"$bad\"", parsePairingCode(bad))
        }
    }

    @Test
    fun theFormattedCodeParsesBack() {
        assertEquals("K7M-Q3X", formatPairingCode("K7MQ3X"))
        assertEquals("K7MQ3X", parsePairingCode(formatPairingCode("K7MQ3X")))
    }

    @Test
    fun everyAlphabetCharacterIsAccepted() {
        for (c in PAIRING_CODE_ALPHABET) {
            assertEquals("$c$c$c$c$c$c", parsePairingCode("$c$c$c$c$c$c"))
        }
    }

    // -- perch://connect ---------------------------------------------------

    @Test
    fun theConnectLink() {
        assertEquals(link, parseConnectLink("perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X"))
    }

    @Test
    fun aConnectLinkInAnyQueryOrderWithALowerCaseCode() {
        assertEquals(
            ConnectLink("10.0.0.2", 8787, "K7MQ3X"),
            parseConnectLink("perch://connect?code=k7mq3x&port=8787&host=10.0.0.2"),
        )
    }

    @Test
    fun extraConnectParametersAreIgnored() {
        assertNotNull(parseConnectLink("perch://connect?host=10.0.0.2&port=8787&code=K7MQ3X&utm=x"))
    }

    @Test
    fun aHostnameWorks() {
        assertEquals(
            ConnectLink("dev-laptop.local", 8787, "K7MQ3X"),
            parseConnectLink("perch://connect?host=dev-laptop.local&port=8787&code=K7MQ3X"),
        )
    }

    @Test
    fun portsAtTheEdges() {
        assertEquals(1, parseConnectLink("perch://connect?host=h&port=1&code=K7MQ3X")?.port)
        assertEquals(65535, parseConnectLink("perch://connect?host=h&port=65535&code=K7MQ3X")?.port)
    }

    @Test
    fun badConnectLinksAreNull() {
        for (bad in listOf(
            "", "nonsense", "http://connect?host=h&port=1&code=K7MQ3X",
            "perch://other?host=h&port=1&code=K7MQ3X", "perch://connect",
            "perch://connect?host=h&port=1", "perch://connect?host=h&code=K7MQ3X",
            "perch://connect?port=1&code=K7MQ3X", "perch://connect?host=h&port=0&code=K7MQ3X",
            "perch://connect?host=h&port=65536&code=K7MQ3X",
            "perch://connect?host=h&port=x&code=K7MQ3X", "perch://connect?host=h&port=-1&code=K7MQ3X",
            "perch://connect?host=&port=1&code=K7MQ3X", "perch://connect?host=h&port=1&code=SHORT",
            "perch://connect?host=h&port=1&code=K7MQ30", "perch://connect?host=a/b&port=1&code=K7MQ3X",
            "perch://connect?host=h%20x&port=1&code=K7MQ3X",
        )) {
            assertNull("\"$bad\"", parseConnectLink(bad))
        }
    }

    // -- the landing URL ---------------------------------------------------

    @Test
    fun theLandingUrl() {
        assertEquals(link, parseLandingUrl("http://192.168.1.50:8787/c/K7MQ3X"))
    }

    @Test
    fun aLandingUrlWithALowerCaseCode() {
        assertEquals(
            ConnectLink("10.0.0.2", 8787, "K7MQ3X"),
            parseLandingUrl("http://10.0.0.2:8787/c/k7mq3x"),
        )
    }

    @Test
    fun aLandingUrlWithAHostname() {
        assertEquals(
            ConnectLink("dev-laptop.local", 8787, "K7MQ3X"),
            parseLandingUrl("http://dev-laptop.local:8787/c/K7MQ3X"),
        )
    }

    @Test
    fun badLandingUrlsAreNull() {
        for (bad in listOf(
            "", "nonsense", "https://10.0.0.2:8787/c/K7MQ3X", "http://10.0.0.2/c/K7MQ3X",
            "http://10.0.0.2:8787/c/", "http://10.0.0.2:8787/c/SHORT",
            "http://10.0.0.2:8787/x/K7MQ3X", "http://10.0.0.2:8787/c/K7MQ3X/extra",
            "http://10.0.0.2:0/c/K7MQ3X", "http://10.0.0.2:99999/c/K7MQ3X",
            "http://:8787/c/K7MQ3X", "http://user@10.0.0.2:8787/c/K7MQ3X",
            "perch://connect?host=h&port=1&code=K7MQ3X",
        )) {
            assertNull("\"$bad\"", parseLandingUrl(bad))
        }
    }

    // -- either ------------------------------------------------------------

    @Test
    fun parseLinkTakesEitherForm() {
        assertEquals(link, parseLink("perch://connect?host=192.168.1.50&port=8787&code=K7MQ3X"))
        assertEquals(link, parseLink("http://192.168.1.50:8787/c/K7MQ3X"))
    }

    @Test
    fun parseLinkTrimsTheText() {
        assertEquals(link, parseLink("  http://192.168.1.50:8787/c/K7MQ3X \n"))
    }

    @Test
    fun parseLinkRefusesTheRest() {
        for (bad in listOf("", "   ", "K7MQ3X", "https://example.com/", "perch://connect")) {
            assertNull("\"$bad\"", parseLink(bad))
        }
    }

    @Test
    fun aLinkHasValueEquality() {
        assertEquals(ConnectLink("h", 1, "K7MQ3X"), ConnectLink("h", 1, "K7MQ3X"))
        assertEquals(
            ConnectLink("h", 1, "K7MQ3X").hashCode(),
            ConnectLink("h", 1, "K7MQ3X").hashCode(),
        )
    }
}
