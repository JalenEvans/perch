package dev.perch.shell.wifi

import java.math.BigInteger
import java.net.URI
import java.net.URISyntaxException
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject

/*
 * The Perch Wi-Fi protocol, version 1: the messages the shell and
 * `perch serve` exchange. The golden files in
 * packages/perch_cli/test/fixtures/protocol are the contract; the Dart side
 * (packages/perch_cli/lib/src/protocol/protocol.dart) follows the same rules.
 */

/** The protocol version this shell speaks. Every message carries it. */
const val PROTOCOL_VERSION = 1

/** A message that is not valid Perch protocol; the message names the field. */
class ProtocolException(message: String) : Exception(message)

// ---------------------------------------------------------------------------
// Reading JSON
// ---------------------------------------------------------------------------

/** The fields of a JSON object, with readers that name the field at fault. */
internal class Fields(val json: JSONObject, val where: String) {
    fun fail(what: String): Nothing = throw ProtocolException("$where: $what")

    /** The raw value; null when absent or JSON null. */
    fun raw(field: String): Any? {
        if (!json.has(field)) return null
        val value = json.opt(field)
        return if (value == null || value == JSONObject.NULL) null else value
    }

    private fun required(field: String): Any {
        if (!json.has(field)) fail("missing field \"$field\"")
        return raw(field) ?: fail("\"$field\" must not be null")
    }

    fun string(field: String): String {
        val value = required(field) as? String ?: fail("\"$field\" must be a string")
        if (value.isEmpty()) fail("\"$field\" must not be empty")
        return value
    }

    fun optionalString(field: String): String? {
        val value = raw(field) ?: return null
        return value as? String ?: fail("\"$field\" must be a string")
    }

    fun long(field: String, min: Long): Long {
        val value = integerOf(required(field)) ?: fail("\"$field\" must be an integer")
        if (value < min) fail("\"$field\" must be at least $min, got $value")
        return value
    }

    fun int(field: String, min: Int): Int {
        val value = long(field, min.toLong())
        if (value > Int.MAX_VALUE) fail("\"$field\" is too large: $value")
        return value.toInt()
    }

    fun obj(field: String): Fields {
        val value = required(field) as? JSONObject ?: fail("\"$field\" must be an object")
        return Fields(value, "$where.$field")
    }

    fun array(field: String): JSONArray =
        required(field) as? JSONArray ?: fail("\"$field\" must be a list")
}

/** [value] as a whole number, or null for anything else (a fraction too). */
private fun integerOf(value: Any?): Long? = when (value) {
    is Int -> value.toLong()
    is Long -> value
    is Short -> value.toLong()
    is Byte -> value.toLong()
    is BigInteger -> if (value.bitLength() < 64) value.toLong() else null
    else -> null
}

/** Parses [text] as a JSON object. */
private fun parseObject(text: String, name: String): JSONObject {
    val trimmed = text.trim()
    if (!trimmed.startsWith("{")) throw ProtocolException("$name: expected a JSON object")
    return try {
        JSONObject(trimmed)
    } catch (e: JSONException) {
        throw ProtocolException("$name: not valid JSON (${e.message})")
    } catch (e: RuntimeException) {
        throw ProtocolException("$name: not valid JSON")
    }
}

/** The fields of a top-level message, after checking `protocolVersion`. */
private fun message(text: String, name: String): Fields {
    val json = parseObject(text, name)
    if (!json.has("protocolVersion")) {
        throw ProtocolException("$name: missing field \"protocolVersion\"")
    }
    val raw = json.opt("protocolVersion")
    val version = integerOf(raw)
    if (version != PROTOCOL_VERSION.toLong()) {
        throw ProtocolException(
            "$name: unsupported protocolVersion $raw (this shell speaks $PROTOCOL_VERSION)",
        )
    }
    return Fields(json, name)
}

// ---------------------------------------------------------------------------
// Messages
// ---------------------------------------------------------------------------

/** The device a pairing request comes from. */
data class DeviceInfo(
    val model: String,
    val androidSdk: Int,
    val shellVersionName: String,
    /**
     * The random id this shell made once and keeps ([InstallIdStore]), so that
     * pairing again replaces the phone on `perch serve` instead of adding it;
     * null when unknown. Private: kept out of [toString].
     */
    val installId: String? = null,
) {
    /** The JSON object (nested: no `protocolVersion`). */
    fun toJson(): JSONObject = JSONObject()
        .put("model", model)
        .put("androidSdk", androidSdk)
        .put("shellVersionName", shellVersionName)
        .apply { if (installId != null) put("installId", installId) }

    override fun toString(): String = "DeviceInfo($model, sdk $androidSdk)"

    companion object {
        /** Reads the nested `device` object. */
        fun fromJson(text: String): DeviceInfo = fromJson(parseObject(text, "DeviceInfo"))

        /** Reads the nested `device` object. */
        fun fromJson(json: JSONObject): DeviceInfo = read(Fields(json, "DeviceInfo"))

        internal fun read(f: Fields): DeviceInfo {
            val installId = f.raw("installId")?.let {
                it as? String ?: f.fail("\"installId\" must be a string")
            }
            if (installId != null && !isValidInstallId(installId)) {
                f.fail("\"installId\" must be 16 to 64 characters of A-Z, a-z, 0-9, _ and -")
            }
            return DeviceInfo(
                model = f.string("model"),
                androidSdk = f.int("androidSdk", 1),
                shellVersionName = f.string("shellVersionName"),
                installId = installId,
            )
        }
    }
}

/**
 * `POST /v1/pair`: a device asks to pair with the code it was shown.
 * [attemptId] is the phone's own random id of this pairing attempt
 * ([isValidAttemptId]), the same on every try: a try whose answer was lost
 * asks again with it and gets the same token back.
 */
data class PairRequest(val code: String, val attemptId: String, val device: DeviceInfo) {
    fun toJson(): JSONObject = JSONObject()
        .put("protocolVersion", PROTOCOL_VERSION)
        .put("code", code)
        .put("attemptId", attemptId)
        .put("device", device.toJson())

    // Never the attempt id: it is a capability.
    override fun toString(): String = "PairRequest(${device.model})"

    companion object {
        fun fromJson(text: String): PairRequest {
            val f = message(text, "PairRequest")
            val code = f.string("code")
            if (!f.json.has("attemptId")) f.fail("missing field \"attemptId\"")
            val attemptId = f.raw("attemptId") as? String
                ?: f.fail("\"attemptId\" must be a string")
            if (!isValidAttemptId(attemptId)) {
                f.fail("\"attemptId\" must be 16 to 64 characters of A-Z, a-z, 0-9, _ and -")
            }
            return PairRequest(code, attemptId, DeviceInfo.read(f.obj("device")))
        }
    }
}

private val shellKeyPattern = Regex("^[0-9a-f]{8}$")

/** Whether [key] is a generic shell key: exactly 8 lowercase hex characters. */
fun isValidShellKey(key: String): Boolean = shellKeyPattern.matches(key)

private val flavorPattern = Regex("^[A-Za-z0-9_-]{1,64}$")

/** Whether [flavor] is a manifest flavor: 1..64 of `A-Za-z0-9_-`. */
fun isValidFlavor(flavor: String): Boolean = flavorPattern.matches(flavor)

private val attemptIdPattern = Regex("^[A-Za-z0-9_-]{16,64}$")

/** Whether [id] is a pairing attempt id: 16..64 letters, digits, `_` and `-`. */
fun isValidAttemptId(id: String): Boolean = attemptIdPattern.matches(id)

/** The answer to a successful pairing: the device's session token. */
data class PairResponse(val token: String, val serverName: String) {
    fun toJson(): JSONObject = JSONObject()
        .put("protocolVersion", PROTOCOL_VERSION)
        .put("token", token)
        .put("serverName", serverName)

    // Never the token.
    override fun toString(): String = "PairResponse(serverName=$serverName)"

    companion object {
        fun fromJson(text: String): PairResponse {
            val f = message(text, "PairResponse")
            return PairResponse(f.string("token"), f.string("serverName"))
        }
    }
}

/** The content of a file: its SHA-256 and its size. */
data class FileDigest(val sha256: String, val size: Long) {
    fun toJson(): JSONObject = JSONObject().put("sha256", sha256).put("size", size)

    companion object {
        /** Reads a digest object (nested: no `protocolVersion`). */
        fun fromJson(text: String): FileDigest = fromJson(parseObject(text, "FileDigest"))

        /** Reads a digest object (nested: no `protocolVersion`). */
        fun fromJson(json: JSONObject): FileDigest = read(Fields(json, "FileDigest"))

        internal fun read(f: Fields): FileDigest {
            val sha256 = f.string("sha256")
            if (!isSha256Hex(sha256)) f.fail("\"sha256\" must be 64 lowercase hex digits")
            return FileDigest(sha256, f.long("size", 0))
        }
    }
}

/** One file of the Flutter assets of a session. */
data class AssetEntry(val path: String, val sha256: String, val size: Long) {
    fun toJson(): JSONObject =
        JSONObject().put("path", path).put("sha256", sha256).put("size", size)
}

/** `GET /v1/session`: what the device should run, revision [rev]. */
data class SessionManifest(
    val rev: Long,
    val projectId: String,
    val projectName: String,
    val engineRev: String,
    /**
     * The key of the generic shell the project needs (8 lowercase hex, the
     * `-t<key>` of that shell's version name); null when unknown (a manifest
     * stored before it existed). A shell with another key has other native
     * plugins and must not run the project.
     */
    val shellKey: String? = null,
    val kernel: FileDigest,
    val assets: List<AssetEntry>,
    /**
     * The kind of shell [shellKey] names: a generic shell's `-t<key>` (the
     * default, left out on the wire) or a project shell's `-p<fingerprint>`.
     * The two are never interchangeable.
     */
    val shellKind: ShellKind = ShellKind.GENERIC,
    /** The project shell's product flavor ([isValidFlavor]), or null. */
    val flavor: String? = null,
) {
    fun toJson(): JSONObject {
        val list = JSONArray()
        for (asset in assets) list.put(asset.toJson())
        return JSONObject()
            .put("protocolVersion", PROTOCOL_VERSION)
            .put("rev", rev)
            .put("projectId", projectId)
            .put("projectName", projectName)
            .put("engineRev", engineRev)
            .apply { if (shellKey != null) put("shellKey", shellKey) }
            .apply { if (shellKind != ShellKind.GENERIC) put("shellKind", shellKind.wireName) }
            .apply { if (flavor != null) put("flavor", flavor) }
            .put("kernel", kernel.toJson())
            .put("assets", list)
    }

    companion object {
        fun fromJson(text: String): SessionManifest {
            val f = message(text, "SessionManifest")
            val rev = f.long("rev", 1)
            val projectId = f.string("projectId")
            if (!isSafeProjectId(projectId)) f.fail("unsafe \"projectId\": \"$projectId\"")
            val projectName = f.string("projectName")
            val engineRev = f.string("engineRev")
            val shellKey = f.raw("shellKey")?.let {
                it as? String ?: f.fail("\"shellKey\" must be a string")
            }
            if (shellKey != null && !isValidShellKey(shellKey)) {
                f.fail("\"shellKey\" must be 8 lowercase hex characters")
            }
            val shellKind = when (val kind = f.raw("shellKind")) {
                null -> ShellKind.GENERIC
                is String -> ShellKind.fromWireName(kind)
                    ?: f.fail("\"shellKind\" must be \"generic\" or \"project\"")
                else -> f.fail("\"shellKind\" must be \"generic\" or \"project\"")
            }
            val flavor = f.raw("flavor")?.let {
                it as? String ?: f.fail("\"flavor\" must be a string")
            }
            if (flavor != null && !isValidFlavor(flavor)) {
                f.fail("\"flavor\" must be 1 to 64 characters of A-Z, a-z, 0-9, _ and -")
            }
            val kernel = FileDigest.read(f.obj("kernel"))
            val list = f.array("assets")
            val assets = ArrayList<AssetEntry>(list.length())
            val paths = HashSet<String>()
            for (i in 0 until list.length()) {
                val item = list.opt(i) as? JSONObject ?: f.fail("\"assets\"[$i] must be an object")
                val a = Fields(item, "${f.where}.assets[$i]")
                val path = a.string("path")
                if (!isSafeAssetPath(path)) a.fail("unsafe \"path\": \"$path\"")
                val digest = FileDigest.read(a)
                if (!paths.add(path)) f.fail("two assets with the path \"$path\"")
                assets.add(AssetEntry(path, digest.sha256, digest.size))
            }
            return SessionManifest(
                rev, projectId, projectName, engineRev, shellKey, kernel, assets, shellKind, flavor,
            )
        }
    }
}

/** What the app on a device is doing, with its name on the wire. */
enum class DeviceState(val wire: String) {
    LAUNCHER("launcher"),
    SYNCING("syncing"),
    RUNNING("running"),
    ERROR("error"),
}

/** `POST /v1/status`: what the device reports. */
data class DeviceStatus(
    val projectId: String,
    val rev: Long,
    val state: DeviceState,
    val vmServiceUri: String? = null,
    val message: String? = null,
) {
    fun toJson(): JSONObject {
        val json = JSONObject()
            .put("protocolVersion", PROTOCOL_VERSION)
            .put("projectId", projectId)
            .put("rev", rev)
            .put("state", state.wire)
        if (vmServiceUri != null) json.put("vmServiceUri", vmServiceUri)
        if (message != null) json.put("message", message)
        return json
    }

    companion object {
        fun fromJson(text: String): DeviceStatus {
            val f = message(text, "DeviceStatus")
            val projectId = f.string("projectId")
            val rev = f.long("rev", 0)
            if (!f.json.has("state")) f.fail("missing field \"state\"")
            val wire = f.raw("state")
            val state = DeviceState.values().firstOrNull { it.wire == wire }
                ?: f.fail("unknown \"state\": $wire")
            val uri = f.optionalString("vmServiceUri")
            if (uri != null && !isServiceUri(uri)) {
                f.fail("\"vmServiceUri\" must be an http(s) or ws(s) URL")
            }
            return DeviceStatus(projectId, rev, state, uri, f.optionalString("message"))
        }
    }
}

private fun isServiceUri(text: String): Boolean {
    val uri = try {
        URI(text)
    } catch (e: URISyntaxException) {
        return false
    }
    val scheme = uri.scheme?.lowercase() ?: return false
    return scheme in setOf("http", "https", "ws", "wss") && !uri.host.isNullOrEmpty()
}

// ---------------------------------------------------------------------------
// Names that become paths
// ---------------------------------------------------------------------------

private val controlCharacter = Regex("[\\u0000-\\u001f\\u007f]")

/**
 * Whether [path] is a safe relative asset path: `/`-separated, no empty, `.`
 * or `..` segment, no leading `/`, no `\`, no `:` (drive letters), no control
 * characters, at most 1024 characters.
 */
fun isSafeAssetPath(path: String): Boolean {
    if (path.isEmpty() || path.length > 1024) return false
    if ('\\' in path || ':' in path || controlCharacter.containsMatchIn(path)) return false
    return path.split('/').none { it.isEmpty() || it == "." || it == ".." }
}

private val sha256Pattern = Regex("^[0-9a-f]{64}$")

/** Whether [text] is a SHA-256 in 64 lowercase hex digits. */
fun isSha256Hex(text: String): Boolean = sha256Pattern.matches(text)

private val projectIdPattern = Regex("^[A-Za-z0-9._-]{1,64}$")

/** Whether [id] is 1..64 letters, digits, `.`, `_` and `-`, not only dots. */
fun isSafeProjectId(id: String): Boolean =
    projectIdPattern.matches(id) && id.any { it != '.' }
