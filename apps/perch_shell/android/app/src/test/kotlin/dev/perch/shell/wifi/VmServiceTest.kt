package dev.perch.shell.wifi

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/**
 * Finding the shell's own VM service (`wifi/VmService.kt`).
 *
 * The shell binds the Dart VM service to its Wi-Fi address with a free port
 * (engine args), reads its own URI from its own logcat, and reports it to
 * `perch serve`.
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM, no Android types):
 * - `fun parseVmServiceUri(line: String): String?`: the URI in a line
 *   containing `The Dart VM service is listening on <uri>` (any logcat prefix
 *   before it; the URI is the http/https text up to the next white space,
 *   returned as is, trailing slash included); null for every other line;
 * - `fun lastVmServiceUri(lines: Iterable<String>): String?`: the URI of the
 *   LAST matching line (a restarted VM prints a new one), null if none;
 * - `fun vmServiceEngineArgs(interfaces: Map<String, List<String>>):
 *   List<String>`: the interface names (in the map's order) with their
 *   addresses as text. The address is that of `wlan0` when it has a usable
 *   IPv4 address, else the first usable private IPv4 address of any other
 *   interface; the result is `["--vm-service-host=<ip>",
 *   "--vm-service-port=0"]`, or an empty list when there is none (no Wi-Fi
 *   binding: the shell then runs as before). Usable: IPv4, not loopback
 *   (`127.*`), not link-local (`169.254.*`), not `0.0.0.0`; private: `10/8`,
 *   `172.16/12`, `192.168/16`. Interfaces that are not Wi-Fi or Ethernet are
 *   skipped: `lo`, `rmnet*` and `ccmni*` (mobile data), `tun*`, `ppp*`,
 *   `dummy*`, `p2p*`, `docker*`, `veth*`. IPv6 text is ignored.
 */
class VmServiceTest {
    private val line = "The Dart VM service is listening on http://192.168.1.50:41234/AbC123dEf4g=/"

    // -- one line ----------------------------------------------------------

    @Test
    fun aPlainLine() {
        assertEquals("http://192.168.1.50:41234/AbC123dEf4g=/", parseVmServiceUri(line))
    }

    @Test
    fun withALogcatPrefix() {
        assertEquals(
            "http://192.168.1.50:41234/AbC123dEf4g=/",
            parseVmServiceUri("12-05 12:00:00.123  4242  4242 I flutter : $line"),
        )
        assertEquals(
            "http://192.168.1.50:41234/AbC123dEf4g=/",
            parseVmServiceUri("I/flutter ( 4242): $line"),
        )
    }

    @Test
    fun trailingWhiteSpaceIsNotPartOfTheUri() {
        assertEquals(
            "http://192.168.1.50:41234/AbC=/",
            parseVmServiceUri("The Dart VM service is listening on http://192.168.1.50:41234/AbC=/  \r\n"),
        )
    }

    @Test
    fun httpsToo() {
        assertEquals(
            "https://host:1/x/",
            parseVmServiceUri("The Dart VM service is listening on https://host:1/x/"),
        )
    }

    @Test
    fun otherLinesGiveNull() {
        for (other in listOf(
            "",
            "flutter: hello",
            "The Dart VM service is listening on",
            "The Dart VM service is listening on ",
            "The Dart VM service is listening on not-a-url",
            "Observatory listening on http://127.0.0.1:1234/x=/",
            "Dart VM service listening on http://127.0.0.1:1234/x=/",
            "the dart vm service is listening on http://127.0.0.1:1234/x=/",
            "The Dart VM service is listening on ftp://host/x",
        )) {
            assertNull("\"$other\"", parseVmServiceUri(other))
        }
    }

    // -- many lines --------------------------------------------------------

    @Test
    fun theLastOneWins() {
        val lines = listOf(
            "I/flutter: The Dart VM service is listening on http://10.0.0.5:1111/first=/",
            "I/flutter: unrelated",
            "I/flutter: The Dart VM service is listening on http://10.0.0.5:2222/second=/",
            "I/flutter: also unrelated",
        )
        assertEquals("http://10.0.0.5:2222/second=/", lastVmServiceUri(lines))
    }

    @Test
    fun noneIsNull() {
        assertNull(lastVmServiceUri(emptyList()))
        assertNull(lastVmServiceUri(listOf("a", "b", "")))
    }

    @Test
    fun aSequenceIsFine() {
        assertEquals(
            "http://192.168.1.50:41234/AbC123dEf4g=/",
            lastVmServiceUri(sequenceOf("x", line, "y").asIterable()),
        )
    }

    // -- the engine args ---------------------------------------------------

    private fun args(ip: String) = listOf("--vm-service-host=$ip", "--vm-service-port=0")

    @Test
    fun wlan0IsChosen() {
        assertEquals(
            args("192.168.1.50"),
            vmServiceEngineArgs(linkedMapOf("lo" to listOf("127.0.0.1"), "wlan0" to listOf("192.168.1.50"))),
        )
    }

    @Test
    fun wlan0WinsOverAnEarlierPrivateInterface() {
        assertEquals(
            args("192.168.1.50"),
            vmServiceEngineArgs(
                linkedMapOf("eth0" to listOf("10.0.0.9"), "wlan0" to listOf("192.168.1.50")),
            ),
        )
    }

    @Test
    fun wlan0WithAPublicAddressStillWins() {
        assertEquals(
            args("203.0.113.9"),
            vmServiceEngineArgs(
                linkedMapOf("eth0" to listOf("10.0.0.9"), "wlan0" to listOf("203.0.113.9")),
            ),
        )
    }

    @Test
    fun withoutWlan0TheFirstPrivateAddressIsUsed() {
        assertEquals(
            args("172.20.0.4"),
            vmServiceEngineArgs(
                linkedMapOf(
                    "lo" to listOf("127.0.0.1"),
                    "eth0" to listOf("203.0.113.9"),
                    "eth1" to listOf("172.20.0.4"),
                    "eth2" to listOf("10.0.0.2"),
                ),
            ),
        )
    }

    @Test
    fun theRangesOfPrivateAddresses() {
        for (ip in listOf("10.1.2.3", "172.16.0.1", "172.31.255.1", "192.168.5.5")) {
            assertEquals(ip, args(ip), vmServiceEngineArgs(linkedMapOf("eth0" to listOf(ip))))
        }
        for (ip in listOf("172.15.0.1", "172.32.0.1", "11.0.0.1", "192.169.0.1", "8.8.4.4")) {
            assertEquals(ip, emptyList<String>(), vmServiceEngineArgs(linkedMapOf("eth0" to listOf(ip))))
        }
    }

    @Test
    fun loopbackLinkLocalAndAnyAreNeverUsed() {
        for (ip in listOf("127.0.0.1", "127.1.2.3", "169.254.10.2", "0.0.0.0")) {
            assertEquals(ip, emptyList<String>(), vmServiceEngineArgs(linkedMapOf("wlan0" to listOf(ip))))
        }
    }

    @Test
    fun ipv6IsIgnored() {
        assertEquals(
            args("192.168.1.50"),
            vmServiceEngineArgs(
                linkedMapOf("wlan0" to listOf("fe80::1", "2001:db8::5", "192.168.1.50")),
            ),
        )
        assertEquals(
            emptyList<String>(),
            vmServiceEngineArgs(linkedMapOf("wlan0" to listOf("fe80::1", "2001:db8::5"))),
        )
    }

    @Test
    fun theFirstUsableAddressOfWlan0() {
        assertEquals(
            args("192.168.1.50"),
            vmServiceEngineArgs(
                linkedMapOf("wlan0" to listOf("169.254.3.3", "192.168.1.50", "192.168.1.51")),
            ),
        )
    }

    @Test
    fun mobileDataAndVpnInterfacesAreSkipped() {
        for (name in listOf(
            "lo", "rmnet0", "rmnet_data1", "ccmni1", "tun0", "ppp0", "dummy0",
            "p2p0", "docker0", "veth12ab",
        )) {
            assertEquals(
                name,
                emptyList<String>(),
                vmServiceEngineArgs(linkedMapOf(name to listOf("10.20.30.40"))),
            )
        }
    }

    @Test
    fun aCarrierAddressDoesNotBeatTheWifiOne() {
        assertEquals(
            args("192.168.1.50"),
            vmServiceEngineArgs(
                linkedMapOf("rmnet0" to listOf("10.20.30.40"), "wlan1" to listOf("192.168.1.50")),
            ),
        )
    }

    @Test
    fun otherWifiAndEthernetNamesAreFine() {
        for (name in listOf("wlan1", "eth0", "eth1", "ap0", "swlan0")) {
            assertEquals(name, args("192.168.9.9"), vmServiceEngineArgs(linkedMapOf(name to listOf("192.168.9.9"))))
        }
    }

    @Test
    fun noInterfacesNoArgs() {
        assertEquals(emptyList<String>(), vmServiceEngineArgs(emptyMap()))
        assertEquals(emptyList<String>(), vmServiceEngineArgs(linkedMapOf("wlan0" to emptyList())))
    }

    @Test
    fun theArgsAreExactlyTwoFlags() {
        val result = vmServiceEngineArgs(linkedMapOf("wlan0" to listOf("192.168.1.50")))
        assertEquals(2, result.size)
        assertEquals("--vm-service-host=192.168.1.50", result[0])
        assertEquals("--vm-service-port=0", result[1])
    }
}
