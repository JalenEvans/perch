package dev.perch.shell.wifi

import java.io.Closeable
import java.io.File
import java.io.InputStream
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.security.MessageDigest
import java.util.concurrent.CopyOnWriteArrayList
import org.json.JSONObject

/*
 * Helpers shared by the Wi-Fi launcher's JVM tests. Nothing here is under
 * test; the classes under test are in src/main/kotlin/dev/perch/shell/wifi/.
 */

/** The golden protocol files the Dart CLI and this client both follow. */
object Fixtures {
    // Unit tests run with the module directory (apps/perch_shell/android/app)
    // as the working directory.
    private val dir = File("../../../../packages/perch_cli/test/fixtures/protocol")

    fun text(name: String): String {
        val file = File(dir, "$name.json")
        check(file.isFile) {
            "Golden fixture missing: ${file.absolutePath}. The Wi-Fi protocol " +
                "tests read packages/perch_cli/test/fixtures/protocol/*.json " +
                "relative to ${File(".").absoluteFile.normalize()}"
        }
        return file.readText()
    }

    fun json(name: String): JSONObject = JSONObject(text(name))
}

fun sha256Hex(bytes: ByteArray): String =
    MessageDigest.getInstance("SHA-256").digest(bytes)
        .joinToString("") { "%02x".format(it) }

fun sha256Hex(text: String): String = sha256Hex(text.toByteArray())

/**
 * Deep equality of two JSON values, ignoring key order and the width of
 * numbers. (The compile classpath sees Android's org.json stub, which has no
 * `similar`.)
 */
fun jsonEquals(a: Any?, b: Any?): Boolean = when {
    a is JSONObject && b is JSONObject ->
        a.length() == b.length() &&
            a.keys().asSequence().all { b.has(it) && jsonEquals(a.get(it), b.get(it)) }
    a is org.json.JSONArray && b is org.json.JSONArray ->
        a.length() == b.length() && (0 until a.length()).all { jsonEquals(a.get(it), b.get(it)) }
    a is Number && b is Number -> a.toDouble() == b.toDouble()
    else -> a == b
}

/** A copy of [json] that a test may edit. */
fun copyOf(json: JSONObject): JSONObject = JSONObject(json.toString())

// ---------------------------------------------------------------------------
// A tiny in-process HTTP/1.1 server over a raw ServerSocket, for PerchHttp and
// SyncEngine. It answers each connection once (Connection: close).
// ---------------------------------------------------------------------------

class FakeRequest(
    val method: String,
    val target: String,
    val headers: Map<String, String>,
    val body: ByteArray,
) {
    /** The path without the query. */
    val path: String get() = target.substringBefore('?')
    val query: String get() = target.substringAfter('?', "")
    val bodyText: String get() = String(body, Charsets.UTF_8)
    fun header(name: String): String? = headers[name.lowercase()]
}

sealed class Reply {
    /** A response with a Content-Length (when [contentLength]). */
    class Plain(
        val status: Int,
        val body: ByteArray = ByteArray(0),
        val headers: Map<String, String> = emptyMap(),
        val contentLength: Boolean = true,
        val reason: String = "OK",
        /** Keep the connection open this long after the response. */
        val holdOpenMs: Long = 0,
    ) : Reply()

    /** Transfer-Encoding: chunked, one chunk per element. */
    class Chunked(
        val status: Int,
        val chunks: List<ByteArray>,
        val headers: Map<String, String> = emptyMap(),
        /** Write every piece (size line, data, CRLF) separately, with a pause. */
        val splitWrites: Boolean = false,
        /** A chunk extension (`;name=value`) after each size, and a trailer. */
        val extensionsAndTrailer: Boolean = false,
        val upperCaseHex: Boolean = false,
    ) : Reply()

    /** No length at all: the body ends when the server closes. */
    class UntilClose(val status: Int, val body: ByteArray) : Reply()

    /** These bytes exactly, then close. */
    class Raw(val bytes: ByteArray) : Reply()

    /** Promises [promised] bytes, sends [sent], then closes. */
    class Truncated(val promised: Int, val sent: ByteArray) : Reply()

    /** Starts a chunked body, then closes without the last chunk. */
    class TruncatedChunked(val first: ByteArray) : Reply()

    /** Closes the connection with a TCP reset. */
    object Reset : Reply()

    /**
     * Reads the request and closes the connection (a normal close, no bytes):
     * the reply "was lost", for a server that did act on the request.
     */
    object Drop : Reply()

    /**
     * Dart's `HttpServer` answer to `response.write(json)`, byte for byte as
     * captured from a real `dart:io` server (a request with `Connection:
     * close`): the headers in Dart's order, `transfer-encoding: chunked` with
     * ONE chunk, and the connection closed right after `0\r\n\r\n`. With
     * [split] the head, the chunk and the end go in separate writes.
     */
    class DartJson(
        val status: Int,
        val reason: String,
        val json: String,
        val split: Boolean = false,
    ) : Reply()

    /** Dart's `204 No Content`: `content-length: 0`, closes right after. */
    object Dart204 : Reply()

    /** Reads the request and never answers. */
    object Hang : Reply()
}

class FakeHttpServer(private val handler: (FakeRequest) -> Reply) : Closeable {
    private val socket = ServerSocket(0, 50, InetAddress.getByName("127.0.0.1"))
    val port: Int get() = socket.localPort
    val requests = CopyOnWriteArrayList<FakeRequest>()

    @Volatile
    private var closed = false
    private val sockets = CopyOnWriteArrayList<Socket>()

    init {
        Thread {
            while (!closed) {
                val client = try {
                    socket.accept()
                } catch (e: Exception) {
                    break
                }
                sockets.add(client)
                Thread { serve(client) }.apply { isDaemon = true }.start()
            }
        }.apply { isDaemon = true }.start()
    }

    private fun serve(client: Socket) {
        try {
            val input = client.getInputStream()
            val request = readRequest(input) ?: return
            requests.add(request)
            val reply = handler(request)
            write(client, reply)
        } catch (e: Exception) {
            // The client went away; nothing to do.
        } finally {
            try {
                client.close()
            } catch (e: Exception) {
            }
        }
    }

    private fun readLine(input: InputStream): String? {
        val buf = StringBuilder()
        while (true) {
            val b = input.read()
            if (b == -1) return if (buf.isEmpty()) null else buf.toString()
            if (b == '\n'.code) return buf.toString().trimEnd('\r')
            buf.append(b.toChar())
        }
    }

    private fun readRequest(input: InputStream): FakeRequest? {
        val line = readLine(input) ?: return null
        val parts = line.split(' ')
        val headers = LinkedHashMap<String, String>()
        while (true) {
            val h = readLine(input) ?: break
            if (h.isEmpty()) break
            headers[h.substringBefore(':').trim().lowercase()] = h.substringAfter(':').trim()
        }
        val length = headers["content-length"]?.toIntOrNull() ?: 0
        val body = ByteArray(length)
        var read = 0
        while (read < length) {
            val n = input.read(body, read, length - read)
            if (n == -1) break
            read += n
        }
        return FakeRequest(parts[0], parts.getOrElse(1) { "/" }, headers, body)
    }

    private fun head(status: Int, reason: String, headers: Map<String, String>): String =
        buildString {
            append("HTTP/1.1 $status $reason\r\n")
            headers.forEach { (k, v) -> append("$k: $v\r\n") }
            append("\r\n")
        }

    private fun write(client: Socket, reply: Reply) {
        val out = client.getOutputStream()
        when (reply) {
            is Reply.Plain -> {
                val headers = LinkedHashMap(reply.headers)
                if (reply.contentLength) headers["Content-Length"] = reply.body.size.toString()
                out.write(head(reply.status, reply.reason, headers).toByteArray())
                out.write(reply.body)
                out.flush()
                if (reply.holdOpenMs > 0) Thread.sleep(reply.holdOpenMs)
            }
            is Reply.Chunked -> {
                val headers = LinkedHashMap(reply.headers)
                headers["Transfer-Encoding"] = "chunked"
                out.write(head(reply.status, "OK", headers).toByteArray())
                out.flush()
                for (chunk in reply.chunks) {
                    var size = chunk.size.toString(16)
                    if (reply.upperCaseHex) size = size.uppercase()
                    val ext = if (reply.extensionsAndTrailer) ";name=value" else ""
                    out.write("$size$ext\r\n".toByteArray())
                    if (reply.splitWrites) {
                        out.flush()
                        Thread.sleep(5)
                    }
                    out.write(chunk)
                    if (reply.splitWrites) {
                        out.flush()
                        Thread.sleep(5)
                    }
                    out.write("\r\n".toByteArray())
                    if (reply.splitWrites) out.flush()
                }
                out.write("0\r\n".toByteArray())
                if (reply.extensionsAndTrailer) out.write("X-Trailer: yes\r\n".toByteArray())
                out.write("\r\n".toByteArray())
                out.flush()
            }
            is Reply.UntilClose -> {
                out.write(head(reply.status, "OK", mapOf("Connection" to "close")).toByteArray())
                out.write(reply.body)
                out.flush()
            }
            is Reply.Raw -> {
                out.write(reply.bytes)
                out.flush()
            }
            is Reply.Truncated -> {
                out.write(
                    head(200, "OK", mapOf("Content-Length" to reply.promised.toString()))
                        .toByteArray(),
                )
                out.write(reply.sent)
                out.flush()
            }
            is Reply.TruncatedChunked -> {
                out.write(head(200, "OK", mapOf("Transfer-Encoding" to "chunked")).toByteArray())
                out.write("${reply.first.size.toString(16)}\r\n".toByteArray())
                out.write(reply.first)
                out.write("\r\n".toByteArray())
                out.flush()
            }
            Reply.Reset -> {
                client.setSoLinger(true, 0)
                client.close()
            }
            Reply.Drop -> client.close()
            is Reply.DartJson -> {
                val body = reply.json.toByteArray(Charsets.UTF_8)
                val head = "HTTP/1.1 ${reply.status} ${reply.reason}\r\n" +
                    "connection: close\r\n" +
                    "content-type: application/json; charset=utf-8\r\n" +
                    "x-frame-options: SAMEORIGIN\r\n" +
                    "x-xss-protection: 1; mode=block\r\n" +
                    "transfer-encoding: chunked\r\n" +
                    "x-content-type-options: nosniff\r\n\r\n"
                val chunk = "${body.size.toString(16)}\r\n".toByteArray() + body + "\r\n".toByteArray()
                val end = "0\r\n\r\n".toByteArray()
                if (reply.split) {
                    for (piece in listOf(head.toByteArray(), chunk, end)) {
                        out.write(piece)
                        out.flush()
                        Thread.sleep(5)
                    }
                } else {
                    out.write(head.toByteArray() + chunk + end)
                    out.flush()
                }
                client.close()
            }
            Reply.Dart204 -> {
                out.write(
                    ("HTTP/1.1 204 No Content\r\n" +
                        "connection: close\r\n" +
                        "content-type: text/plain; charset=utf-8\r\n" +
                        "x-frame-options: SAMEORIGIN\r\n" +
                        "x-xss-protection: 1; mode=block\r\n" +
                        "x-content-type-options: nosniff\r\n" +
                        "content-length: 0\r\n\r\n").toByteArray(),
                )
                out.flush()
                client.close()
            }
            Reply.Hang -> {
                try {
                    Thread.sleep(30_000)
                } catch (e: InterruptedException) {
                }
            }
        }
    }

    override fun close() {
        closed = true
        try {
            socket.close()
        } catch (e: Exception) {
        }
        sockets.forEach {
            try {
                it.close()
            } catch (e: Exception) {
            }
        }
    }
}

/** A port nothing listens on. */
fun closedPort(): Int {
    val socket = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1"))
    val port = socket.localPort
    socket.close()
    return port
}
