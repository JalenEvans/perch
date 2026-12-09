package dev.perch.shell.wifi

import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

/**
 * The Wi-Fi protocol (version 1), as `wifi/Protocol.kt`. It follows the same
 * golden files as the Dart side (packages/perch_cli/test/fixtures/protocol).
 *
 * Pinned API (package dev.perch.shell.wifi, pure JVM; org.json only):
 * - `const val PROTOCOL_VERSION = 1`; `class ProtocolException(message: String) :
 *   Exception(message)`, thrown by every `fromJson` for anything that is not a
 *   valid message (also text that is not JSON, or not a JSON object);
 * - data classes, each with `fun toJson(): JSONObject` (`protocolVersion` is
 *   included, optional fields that are null are left out) and a companion
 *   `fun fromJson(text: String)`:
 *   `DeviceInfo(model: String, androidSdk: Int, shellVersionName: String,
 *   installId: String? = null)` (`installId`: the random id the shell keeps, 16..64
 *   characters of `A-Za-z0-9_-`, see `isValidInstallId`; optional on the wire:
 *   absent or JSON null reads as null and `toJson` leaves it out; an invalid one
 *   is a `ProtocolException` naming `installId`),
 *   `PairRequest(code: String, attemptId: String, device: DeviceInfo)` (the
 *   `attemptId` is the phone's own random id of one pairing attempt: 16..64
 *   characters of `A-Za-z0-9_-`, see `isValidAttemptId`; the golden file has
 *   it, a missing or invalid one is a `ProtocolException` naming it),
 *   `PairResponse(token: String, serverName: String)`,
 *   `FileDigest(sha256: String, size: Long)`,
 *   `AssetEntry(path: String, sha256: String, size: Long)`,
 *   `SessionManifest(rev: Int, projectId: String, projectName: String,
 *   engineRev: String, kernel: FileDigest, assets: List<AssetEntry>)`,
 *   `DeviceStatus(projectId: String, rev: Int, state: DeviceState,
 *   vmServiceUri: String? = null, message: String? = null)` with
 *   `enum class DeviceState(val wire: String) { LAUNCHER("launcher"),
 *   SYNCING("syncing"), RUNNING("running"), ERROR("error") }`;
 *   (`DeviceInfo.fromJson` and `FileDigest.fromJson` read an object that has
 *   no `protocolVersion` of its own; they are exercised through the messages.)
 * - an unknown field is ignored; a missing, non-integer or other
 *   `protocolVersion` is a `ProtocolException` whose message contains
 *   `protocolVersion`; a missing or mistyped field is one that names it;
 * - `SessionManifest.shellKey: String?` (declared right after `engineRev`, default
 *   null): the 8 lowercase hex characters of the generic shell the project
 *   needs; optional on the wire (a manifest stored before it existed has none:
 *   null = unknown); absent or JSON null reads as null and `toJson` leaves it
 *   out; any other value that is not 8 lowercase hex characters is a
 *   `ProtocolException` naming `shellKey`;
 * - `fun isSafeAssetPath(path: String): Boolean`, `fun isSha256Hex(text:
 *   String): Boolean`, `fun isSafeProjectId(id: String): Boolean`.
 *
 * The rules are the Dart ones: manifest `rev` is an integer >= 1, a status
 * `rev` an integer >= 0; ids and names are non-empty; a project id is 1..64
 * characters of letters, digits, `.`, `_`, `-` and not only dots; sha256 is 64
 * lowercase hex characters; sizes are integers >= 0; asset paths are relative,
 * `/`-separated, no empty, `.` or `..` segment, no backslash, no drive
 * letter, no control characters, at most 1024 characters, not repeated;
 * `vmServiceUri` is an http, https, ws or wss URL.
 */
private const val SHA1 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"

private fun manifest(): SessionManifest = SessionManifest(
    rev = 3,
    projectId = "3f9a1c2b",
    projectName = "hello_app",
    engineRev = "371f77202a73",
    shellKey = "a1b2c3d4",
    kernel = FileDigest(
        "a3f5c1e2b4d6978081726354a3f5c1e2b4d6978081726354a3f5c1e2b4d69780",
        33554432,
    ),
    assets = listOf(
        AssetEntry("AssetManifest.bin", SHA1, 812),
        AssetEntry(
            "fonts/Roboto-Regular.ttf",
            "fedcba9876543210fedcba9876543210fedcba9876543210fedcba9876543210",
            168260,
        ),
        AssetEntry(
            "images/logo.png",
            "00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff",
            9034,
        ),
    ),
)

private fun assertRejected(mentions: String? = null, block: () -> Unit) {
    try {
        block()
    } catch (e: ProtocolException) {
        if (mentions != null) {
            assertTrue(
                "message \"${e.message}\" should mention \"$mentions\"",
                (e.message ?: "").contains(mentions),
            )
        }
        return
    }
    fail("expected a ProtocolException")
}

/** Every message's reader, by the golden file it reads. */
private val readers: Map<String, (String) -> Any> = mapOf(
    "pair_request" to { text -> PairRequest.fromJson(text) },
    "pair_response" to { text -> PairResponse.fromJson(text) },
    "session_manifest" to { text -> SessionManifest.fromJson(text) },
    "device_status_running" to { text -> DeviceStatus.fromJson(text) },
)

class ProtocolTest {
    // -- golden files ------------------------------------------------------

    @Test
    fun theVersionIsOne() {
        assertEquals(1, PROTOCOL_VERSION)
    }

    @Test
    fun pairRequestMatchesTheGoldenFile() {
        val message = PairRequest(
            "K7MQ3X",
            "attempt-0123456789ab",
            DeviceInfo("SM-S936U", 36, "3.50.0-perch-371f77202a73-t65d7b7ea", "install-0123456789abcdef"),
        )
        assertTrue(jsonEquals(message.toJson(), Fixtures.json("pair_request")))
        assertEquals(message, PairRequest.fromJson(Fixtures.text("pair_request")))
    }

    @Test
    fun pairResponseMatchesTheGoldenFile() {
        val message = PairResponse("AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8", "dev-laptop")
        assertTrue(jsonEquals(message.toJson(), Fixtures.json("pair_response")))
        assertEquals(message, PairResponse.fromJson(Fixtures.text("pair_response")))
    }

    @Test
    fun sessionManifestMatchesTheGoldenFile() {
        assertTrue(jsonEquals(manifest().toJson(), Fixtures.json("session_manifest")))
        assertEquals(manifest(), SessionManifest.fromJson(Fixtures.text("session_manifest")))
    }

    @Test
    fun everyDeviceStatusMatchesItsGoldenFile() {
        val expected = mapOf(
            "device_status_launcher" to DeviceStatus("3f9a1c2b", 0, DeviceState.LAUNCHER),
            "device_status_syncing" to DeviceStatus(
                "3f9a1c2b", 3, DeviceState.SYNCING, message = "Downloading 12 of 40 files",
            ),
            "device_status_running" to DeviceStatus(
                "3f9a1c2b", 3, DeviceState.RUNNING,
                vmServiceUri = "http://192.168.1.50:41234/AbC123dEf4g=/",
            ),
            "device_status_error" to DeviceStatus(
                "3f9a1c2b", 3, DeviceState.ERROR, message = "Download failed: connection reset",
            ),
        )
        for ((name, status) in expected) {
            assertTrue(name, jsonEquals(status.toJson(), Fixtures.json(name)))
            assertEquals(name, status, DeviceStatus.fromJson(Fixtures.text(name)))
        }
    }

    @Test
    fun optionalFieldsAreLeftOutNotNull() {
        val json = DeviceStatus("p", 1, DeviceState.LAUNCHER).toJson()
        assertFalse(json.has("vmServiceUri"))
        assertFalse(json.has("message"))
    }

    @Test
    fun theVersionIsInEveryObject() {
        for (json in listOf(
            PairRequest("K7MQ3X", "attempt-0123456789ab", DeviceInfo("m", 30, "v")).toJson(),
            PairResponse("t", "s").toJson(),
            manifest().toJson(),
            DeviceStatus("p", 1, DeviceState.RUNNING).toJson(),
        )) {
            assertEquals(1, json.getInt("protocolVersion"))
        }
    }

    @Test
    fun theWireNamesOfTheStates() {
        assertEquals(
            listOf("launcher", "syncing", "running", "error"),
            DeviceState.values().map { it.wire },
        )
    }

    @Test
    fun theGoldenFilesAreThereAndNotEmpty() {
        for (name in listOf(
            "pair_request", "pair_response", "session_manifest",
            "device_status_launcher", "device_status_syncing",
            "device_status_running", "device_status_error",
        )) {
            assertTrue(name, Fixtures.text(name).isNotBlank())
        }
    }

    // -- value equality ----------------------------------------------------

    @Test
    fun aDifferentFieldIsADifferentMessage() {
        assertNotEquals(manifest(), manifest().copy(rev = 4))
        assertNotEquals(
            manifest(),
            manifest().copy(assets = manifest().assets.reversed()),
        )
    }

    // -- protocolVersion ---------------------------------------------------

    @Test
    fun aMissingVersionIsRejectedByEveryMessage() {
        for ((name, read) in readers) {
            val json = copyOf(Fixtures.json(name)).also { it.remove("protocolVersion") }
            assertRejected("protocolVersion") { read(json.toString()) }
        }
    }

    @Test
    fun otherVersionsAreRejectedByEveryMessage() {
        val bad: List<Any?> = listOf(0, 2, 99, -1, "1", 1.5, JSONObject.NULL, true)
        for ((name, read) in readers) {
            for (value in bad) {
                val json = copyOf(Fixtures.json(name)).also { it.put("protocolVersion", value) }
                assertRejected("protocolVersion") { read(json.toString()) }
            }
        }
    }

    @Test
    fun anUnsupportedVersionSaysWhich() {
        val json = copyOf(Fixtures.json("pair_request")).also { it.put("protocolVersion", 7) }
        assertRejected("7") { PairRequest.fromJson(json.toString()) }
    }

    @Test
    fun whatIsNotAJsonObjectIsRejected() {
        for ((_, read) in readers) {
            for (text in listOf("", "nope", "null", "[]", "1", "\"x\"", "true", "{")) {
                assertRejected { read(text) }
            }
        }
    }

    @Test
    fun unknownFieldsAreIgnored() {
        for ((name, read) in readers) {
            val json = copyOf(Fixtures.json(name)).also {
                it.put("somethingNew", JSONArray(listOf("x")))
            }
            read(json.toString())
        }
    }

    // -- PairRequest / PairResponse ---------------------------------------

    @Test
    fun aMissingFieldIsNamed() {
        for (field in listOf("code", "attemptId", "device")) {
            val json = copyOf(Fixtures.json("pair_request")).also { it.remove(field) }
            assertRejected(field) { PairRequest.fromJson(json.toString()) }
        }
        for (field in listOf("model", "androidSdk", "shellVersionName")) {
            val json = copyOf(Fixtures.json("pair_request"))
            json.getJSONObject("device").remove(field)
            assertRejected(field) { PairRequest.fromJson(json.toString()) }
        }
        for (field in listOf("token", "serverName")) {
            val json = copyOf(Fixtures.json("pair_response")).also { it.remove(field) }
            assertRejected(field) { PairResponse.fromJson(json.toString()) }
        }
    }

    @Test
    fun anInstallIdIsOptionalAndLeftOutWhenNull() {
        for (edit in listOf<(JSONObject) -> Unit>(
            { it.getJSONObject("device").remove("installId") },
            { it.getJSONObject("device").put("installId", JSONObject.NULL) },
        )) {
            val json = copyOf(Fixtures.json("pair_request"))
            edit(json)
            val parsed = PairRequest.fromJson(json.toString())
            assertNull(parsed.device.installId)
            assertFalse(parsed.toJson().getJSONObject("device").has("installId"))
            assertEquals("SM-S936U", parsed.device.model)
        }
    }

    @Test
    fun anInstallIdIsSixteenToSixtyFourSafeCharacters() {
        for (value in listOf<Any?>(
            "", "short", "a".repeat(15), "a".repeat(65), "install id 0123456789",
            "install/0123456789abc", "install.0123456789abc", "install-0123456789ab\n", 7, true,
            JSONArray(),
        )) {
            val json = copyOf(Fixtures.json("pair_request"))
            json.getJSONObject("device").put("installId", value)
            assertRejected("installId") { PairRequest.fromJson(json.toString()) }
        }
        for (good in listOf("a".repeat(16), "a".repeat(64), "Install_ID-0123456789")) {
            val json = copyOf(Fixtures.json("pair_request"))
            json.getJSONObject("device").put("installId", good)
            assertEquals(good, PairRequest.fromJson(json.toString()).device.installId)
        }
    }

    @Test
    fun aDifferentInstallIdIsADifferentRequest() {
        val a = PairRequest.fromJson(Fixtures.text("pair_request"))
        assertNotEquals(a, a.copy(device = a.device.copy(installId = "another-install-id-0001")))
        assertNotEquals(a, a.copy(device = a.device.copy(installId = null)))
    }

    private fun projectManifest(edit: (JSONObject) -> Unit = {}): SessionManifest {
        val json = copyOf(Fixtures.json("session_manifest_project"))
        edit(json)
        return SessionManifest.fromJson(json.toString())
    }

    @Test
    fun theProjectManifestGoldenFileRoundTrips() {
        val parsed = projectManifest()
        assertEquals(ShellKind.PROJECT, parsed.shellKind)
        assertEquals("dev", parsed.flavor)
        assertEquals("a1b2c3d4", parsed.shellKey)
        assertTrue(jsonEquals(parsed.toJson(), Fixtures.json("session_manifest_project")))
    }

    @Test
    fun aGenericManifestHasNeitherFieldOnTheWire() {
        for (edit in listOf<(JSONObject) -> Unit>(
            {},
            { it.put("shellKind", JSONObject.NULL) },
            { it.put("shellKind", "generic") },
        )) {
            val json = copyOf(Fixtures.json("session_manifest"))
            edit(json)
            val parsed = SessionManifest.fromJson(json.toString())
            assertEquals(ShellKind.GENERIC, parsed.shellKind)
            assertNull(parsed.flavor)
            assertFalse(parsed.toJson().has("shellKind"))
            assertFalse(parsed.toJson().has("flavor"))
        }
    }

    @Test
    fun anUnknownKindOrABadFlavorIsNamed() {
        for (value in listOf<Any>("", "Project", "other", 1, true)) {
            assertRejected("shellKind") { projectManifest { it.put("shellKind", value) } }
        }
        for (value in listOf<Any>("", "a b", "a;rm", "`x`", "a".repeat(65), 3)) {
            assertRejected("flavor") { projectManifest { it.put("flavor", value) } }
        }
    }

    @Test
    fun theTypesAreChecked() {
        val code = copyOf(Fixtures.json("pair_request")).also { it.put("code", 7) }
        assertRejected("code") { PairRequest.fromJson(code.toString()) }
        val sdk = copyOf(Fixtures.json("pair_request"))
        sdk.getJSONObject("device").put("androidSdk", "36")
        assertRejected("androidSdk") { PairRequest.fromJson(sdk.toString()) }
        val token = copyOf(Fixtures.json("pair_response")).also { it.put("token", JSONArray()) }
        assertRejected("token") { PairResponse.fromJson(token.toString()) }
    }

    @Test
    fun theAttemptIdMustBeAString() {
        for (value in listOf<Any?>(7, JSONObject.NULL, true, JSONArray(listOf("x")), 1.5)) {
            val json = copyOf(Fixtures.json("pair_request")).also { it.put("attemptId", value) }
            assertRejected("attemptId") { PairRequest.fromJson(json.toString()) }
        }
    }

    @Test
    fun theAttemptIdIsSixteenToSixtyFourSafeCharacters() {
        for (bad in listOf(
            "", "short", "a".repeat(15), "a".repeat(65), "attempt 0123456789ab",
            "attempt/0123456789ab", "attempt.0123456789ab", "attempt=0123456789ab",
            "attempt-0123456789\u00e9", "attempt-0123456789a\n", "../../../../etc/passwd",
        )) {
            val json = copyOf(Fixtures.json("pair_request")).also { it.put("attemptId", bad) }
            assertRejected("attemptId") { PairRequest.fromJson(json.toString()) }
        }
        for (good in listOf(
            "a".repeat(16), "a".repeat(64), "AbC_dEf-0123456789",
            "Zz9_-Zz9_-Zz9_-Zz9_-", "x7Qk2v9LmN0pRtUwYz_-Ab",
        )) {
            val json = copyOf(Fixtures.json("pair_request")).also { it.put("attemptId", good) }
            assertEquals(good, PairRequest.fromJson(json.toString()).attemptId)
        }
    }

    @Test
    fun theAttemptIdValidator() {
        for (id in listOf("a".repeat(16), "a".repeat(64), "AbC_dEf-0123456789", "-".repeat(16), "_".repeat(16))) {
            assertTrue(id, isValidAttemptId(id))
        }
        for (id in listOf(
            "", "a", "a".repeat(15), "a".repeat(65), "${"a".repeat(63)} ", " ${"a".repeat(16)}",
            "${"a".repeat(15)}.", "${"a".repeat(15)}/", "${"a".repeat(15)}=", "${"a".repeat(15)}\n",
            "${"a".repeat(15)}\u00e9", "${"a".repeat(15)}\u0000",
        )) {
            assertFalse(id.replace("\n", "\\n"), isValidAttemptId(id))
        }
    }

    @Test
    fun aDifferentAttemptIdIsADifferentRequest() {
        val a = PairRequest.fromJson(Fixtures.text("pair_request"))
        assertNotEquals(a, a.copy(attemptId = "another-attempt-0001"))
    }

    @Test
    fun anEmptyCodeOrTokenIsRejected() {
        val code = copyOf(Fixtures.json("pair_request")).also { it.put("code", "") }
        assertRejected("code") { PairRequest.fromJson(code.toString()) }
        val token = copyOf(Fixtures.json("pair_response")).also { it.put("token", "") }
        assertRejected("token") { PairResponse.fromJson(token.toString()) }
    }

    @Test
    fun theMessageDoesNotJudgeTheCode() {
        val json = copyOf(Fixtures.json("pair_request")).also { it.put("code", "not a code") }
        assertEquals("not a code", PairRequest.fromJson(json.toString()).code)
    }

    // -- SessionManifest ---------------------------------------------------

    private fun readManifest(edit: (JSONObject) -> Unit): SessionManifest {
        val json = copyOf(Fixtures.json("session_manifest"))
        edit(json)
        return SessionManifest.fromJson(json.toString())
    }

    private fun firstAsset(json: JSONObject): JSONObject =
        json.getJSONArray("assets").getJSONObject(0)

    @Test
    fun theManifestsRequiredFields() {
        for (field in listOf("rev", "projectId", "projectName", "engineRev", "kernel", "assets")) {
            assertRejected(field) { readManifest { it.remove(field) } }
        }
    }

    @Test
    fun theShellKeyIsReadAndWritten() {
        assertEquals("a1b2c3d4", SessionManifest.fromJson(Fixtures.text("session_manifest")).shellKey)
        assertEquals("a1b2c3d4", manifest().toJson().getString("shellKey"))
    }

    @Test
    fun aMissingOrNullShellKeyIsUnknownAndLeftOut() {
        for (edit in listOf<(JSONObject) -> Unit>(
            { it.remove("shellKey") },
            { it.put("shellKey", JSONObject.NULL) },
        )) {
            val parsed = readManifest(edit)
            assertNull(parsed.shellKey)
            assertEquals(3, parsed.rev)
            assertFalse(parsed.toJson().has("shellKey"))
        }
    }

    @Test
    fun aShellKeyIsEightLowercaseHexCharacters() {
        for (value in listOf<Any?>(
            "", "abc", "a1b2c3d", "a1b2c3d45", "A1B2C3D4", "g1b2c3d4", "a1b2c3d ", 7, true, JSONArray(),
        )) {
            assertRejected("shellKey") { readManifest { it.put("shellKey", value) } }
        }
        for (good in listOf("00000000", "ffffffff", "49e1d99b")) {
            assertEquals(good, readManifest { it.put("shellKey", good) }.shellKey)
        }
    }

    @Test
    fun aDifferentShellKeyIsADifferentManifest() {
        assertTrue(manifest() != manifest().copy(shellKey = "deadbeef"))
        assertTrue(manifest() != manifest().copy(shellKey = null))
    }

    // perch serve's revisions are epoch milliseconds (about 1.8e12): `rev` is a
    // Long in `SessionManifest` and `DeviceStatus`; small ones still parse.
    @Test
    fun revisionsAbove2Pow31RoundTrip() {
        for (rev in listOf(1L, 2_147_483_647L, 2_147_483_648L, 1_796_722_200_000L, 9_007_199_254_740_991L)) {
            val m = readManifest { it.put("rev", rev) }
            assertEquals(rev, m.rev)
            assertEquals(rev, m.toJson().getLong("rev"))
            assertEquals(m, SessionManifest.fromJson(m.toJson().toString()))
            val json = copyOf(Fixtures.json("device_status_running")).also { it.put("rev", rev) }
            val status = DeviceStatus.fromJson(json.toString())
            assertEquals(rev, status.rev)
            assertEquals(rev, status.toJson().getLong("rev"))
        }
    }

    @Test
    fun aBigRevIsStillRejectedWhenNotAnInteger() {
        for (value in listOf<Any?>(1.5e12, "1796722200000", JSONObject.NULL, 0)) {
            assertRejected("rev") { readManifest { it.put("rev", value) } }
        }
    }

    @Test
    fun revIsAnIntegerOfAtLeastOne() {
        for (value in listOf<Any?>(0, -3, "3", 3.5, JSONObject.NULL)) {
            assertRejected("rev") { readManifest { it.put("rev", value) } }
        }
        assertEquals(1, readManifest { it.put("rev", 1) }.rev)
    }

    @Test
    fun namesAreNotEmpty() {
        for (field in listOf("projectId", "projectName", "engineRev")) {
            assertRejected(field) { readManifest { it.put(field, "") } }
            assertRejected(field) { readManifest { it.put(field, 4) } }
        }
    }

    @Test
    fun aProjectIdIsASafeName() {
        for (id in listOf("..", ".", "a/b", "a\\b", "../x", " ", "a b", "x".repeat(65))) {
            assertRejected("projectId") { readManifest { it.put("projectId", id) } }
        }
        for (id in listOf("3f9a1c2b", "my_app-1.0", "A")) {
            assertEquals(id, readManifest { it.put("projectId", id) }.projectId)
        }
    }

    @Test
    fun theKernelDigest() {
        for (value in listOf<Any?>(JSONObject.NULL, "x", JSONArray())) {
            assertRejected("kernel") { readManifest { it.put("kernel", value) } }
        }
        assertRejected { readManifest { it.put("kernel", JSONObject()) } }
        assertRejected("sha256") { readManifest { it.getJSONObject("kernel").put("sha256", "abc") } }
        assertRejected("size") { readManifest { it.getJSONObject("kernel").put("size", -1) } }
    }

    @Test
    fun sha256IsSixtyFourLowercaseHexCharacters() {
        for (digest in listOf(
            "", "abc", "${SHA1}0", SHA1.substring(1), SHA1.uppercase(), "g${SHA1.substring(1)}",
        )) {
            assertRejected("sha256") { readManifest { firstAsset(it).put("sha256", digest) } }
        }
    }

    @Test
    fun sizesAreNonNegativeIntegers() {
        for (size in listOf<Any?>(-1, 1.5, "3", JSONObject.NULL)) {
            assertRejected("size") { readManifest { firstAsset(it).put("size", size) } }
        }
        assertEquals(0L, readManifest { firstAsset(it).put("size", 0) }.assets.first().size)
    }

    @Test
    fun aSizeBeyondIntRangeIsKept() {
        val m = readManifest { it.getJSONObject("kernel").put("size", 5_000_000_000L) }
        assertEquals(5_000_000_000L, m.kernel.size)
    }

    @Test
    fun assetsMustBeAListOfObjects() {
        for (value in listOf<Any?>(JSONObject.NULL, "x", 3, JSONArray(listOf(1)), JSONArray(listOf("a")))) {
            assertRejected("assets") { readManifest { it.put("assets", value) } }
        }
    }

    @Test
    fun noAssetsIsFine() {
        assertTrue(readManifest { it.put("assets", JSONArray()) }.assets.isEmpty())
    }

    @Test
    fun unsafeAssetPathsAreRefused() {
        for (path in listOf(
            "", "../x", "a/../x", "/etc/passwd", "a\\b", "C:\\x", "C:/x", "a//b",
            "a/./b", "./a", "a/", "a\u0000b", "a\nb",
        )) {
            assertRejected("path") { readManifest { firstAsset(it).put("path", path) } }
        }
    }

    @Test
    fun twoAssetsWithOnePathAreRefused() {
        assertRejected("AssetManifest.bin") {
            readManifest {
                it.getJSONArray("assets").getJSONObject(1).put("path", "AssetManifest.bin")
            }
        }
    }

    @Test
    fun pathsMayHaveSpacesDotsAndUnicode() {
        val m = readManifest { firstAsset(it).put("path", "a dir/file.name.v2/\u00fcn\u00ef.png") }
        assertEquals("a dir/file.name.v2/\u00fcn\u00ef.png", m.assets.first().path)
    }

    // -- DeviceStatus ------------------------------------------------------

    private fun readStatus(edit: (JSONObject) -> Unit): DeviceStatus {
        val json = copyOf(Fixtures.json("device_status_running"))
        edit(json)
        return DeviceStatus.fromJson(json.toString())
    }

    @Test
    fun everyStateByName() {
        for (state in DeviceState.values()) {
            assertEquals(state, readStatus { it.put("state", state.wire) }.state)
        }
    }

    @Test
    fun anUnknownOrMistypedStateIsRejected() {
        for (value in listOf<Any?>("stopped", "RUNNING", "", 1, JSONObject.NULL)) {
            assertRejected("state") { readStatus { it.put("state", value) } }
        }
    }

    @Test
    fun theStatusRequiredFields() {
        for (field in listOf("projectId", "rev", "state")) {
            assertRejected(field) { readStatus { it.remove(field) } }
        }
    }

    @Test
    fun aStatusRevIsNonNegative() {
        assertEquals(0, readStatus { it.put("rev", 0) }.rev)
        for (value in listOf<Any?>(-1, "3", 1.5, JSONObject.NULL)) {
            assertRejected("rev") { readStatus { it.put("rev", value) } }
        }
    }

    @Test
    fun vmServiceUriIsAWebUrl() {
        for (uri in listOf(
            "http://192.168.1.50:41234/AbC=/", "https://host/x/",
            "ws://192.168.1.50:41234/AbC=/ws", "wss://host/x/ws",
        )) {
            assertEquals(uri, readStatus { it.put("vmServiceUri", uri) }.vmServiceUri)
        }
        for (uri in listOf<Any?>("", "not a url", "ftp://host/", "file:///x", "/relative/path", 5)) {
            assertRejected("vmServiceUri") { readStatus { it.put("vmServiceUri", uri) } }
        }
    }

    @Test
    fun messageIsAStringWhenPresent() {
        assertEquals("hi", readStatus { it.put("message", "hi") }.message)
        assertRejected("message") { readStatus { it.put("message", 4) } }
    }

    @Test
    fun anExplicitNullIsTheSameAsAbsent() {
        val status = readStatus {
            it.put("message", JSONObject.NULL)
            it.put("vmServiceUri", JSONObject.NULL)
        }
        assertNull(status.message)
        assertNull(status.vmServiceUri)
    }

    // -- the helpers -------------------------------------------------------

    @Test
    fun safeAssetPaths() {
        for (path in listOf(
            "a", "AssetManifest.bin", "fonts/Roboto-Regular.ttf", "a/b/c/d.txt",
            "a dir/file name.png", "a/.hidden", ".hidden", "\u00fcn\u00ef/\u00e7.png",
            "...", "a/...", "100%.png", "%2e%2e/a",
        )) {
            assertTrue(path, isSafeAssetPath(path))
        }
    }

    @Test
    fun unsafeAssetPaths() {
        for (path in listOf(
            "", ".", "..", "../a", "a/..", "a/../b", "/a", "//a", "\\a", "a\\b",
            "..\\a", "C:/a", "C:\\a", "c:a", "a//b", "a/", "./a", "a/./b",
            "a\u0000b", "a\nb", "a\tb", "a\rb",
        )) {
            assertFalse(path.replace("\n", "\\n"), isSafeAssetPath(path))
        }
        assertFalse(isSafeAssetPath("a".repeat(1025)))
        assertTrue(isSafeAssetPath("a".repeat(200)))
    }

    @Test
    fun sha256Hex() {
        assertTrue(isSha256Hex(SHA1))
        for (bad in listOf(
            "", SHA1.substring(1), "${SHA1}0", SHA1.uppercase(), "g${SHA1.substring(1)}",
            " $SHA1", "$SHA1\n", "../${SHA1.substring(3)}",
        )) {
            assertFalse(bad, isSha256Hex(bad))
        }
    }

    @Test
    fun projectIds() {
        for (id in listOf("3f9a1c2b", "my_app-1.0", "A", "a".repeat(64), ".a", "a.")) {
            assertTrue(id, isSafeProjectId(id))
        }
        for (id in listOf("", ".", "..", "a/b", "a\\b", "a b", "a".repeat(65), "\u00e9", "a\u0000", "../x", "...")) {
            assertFalse(id, isSafeProjectId(id))
        }
    }
}
