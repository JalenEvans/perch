package dev.perch.shell.wifi

import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.io.InputStream
import java.io.OutputStream
import java.net.InetSocketAddress
import java.net.Socket
import java.nio.file.Files
import java.nio.file.StandardCopyOption

/** What a client says it is: its build's versionName and its app's package. */
data class ClientIdentity(val shellVersionName: String?, val packageName: String?)

private val safeHeaderValue = Regex("^[\\x21-\\x7E]{1,128}$")

/** 1..128 printable ASCII characters, no spaces or controls: never breaks a request. */
private fun isSafeHeaderValue(value: String): Boolean = safeHeaderValue.matches(value)

/** A download whose body is longer than the size it may have. */
class ResponseTooLargeException(message: String) : IOException(message) {
    constructor(maxBytes: Long) : this("The file is larger than the $maxBytes bytes it should have")
}

/** Passes writes to [out] until more than [maxBytes] in all would be written. */
private class LimitedOutputStream(
    private val out: OutputStream,
    private val maxBytes: Long,
    private val tooLarge: () -> ResponseTooLargeException = { ResponseTooLargeException(maxBytes) },
) : OutputStream() {
    private var written = 0L

    private fun reserve(n: Int) {
        if (written + n > maxBytes) throw tooLarge()
        written += n
    }

    override fun write(b: Int) {
        reserve(1)
        out.write(b)
    }

    override fun write(b: ByteArray, off: Int, len: Int) {
        reserve(len)
        out.write(b, off, len)
    }

    override fun flush() = out.flush()
}

/** An HTTP response; header names are lower case, repeated ones joined by `,`. */
class HttpResponse(val status: Int, val headers: Map<String, String>, val body: ByteArray) {
    /** The body as UTF-8. */
    val text: String get() = String(body, Charsets.UTF_8)

    override fun toString(): String = "HttpResponse($status, ${body.size} bytes)"
}

/**
 * A minimal HTTP/1.1 client over a plain socket, one request per connection
 * (`Connection: close`). Android blocks cleartext for its own HTTP clients,
 * and `perch serve` is plain HTTP on the LAN.
 *
 * Blocking: run it off the main thread. Any status is a result (redirects
 * are not followed); failures are [IOException]s.
 */
class PerchHttp(
    val host: String,
    val port: Int,
    private val token: String? = null,
    private val connectTimeoutMs: Int = 5_000,
    private val readTimeoutMs: Int = 30_000,
    /**
     * What this client is (asked on every request): sent as `X-Perch-Shell`
     * and `X-Perch-App` with the token, so `perch serve` knows the build a
     * reinstalled app runs without pairing again. A value that could break
     * the request is left out.
     */
    private val identity: (() -> ClientIdentity?)? = null,
) {
    /** `GET [path]`; [readTimeoutMs] replaces the default for this call. */
    fun get(path: String, readTimeoutMs: Int? = null): HttpResponse =
        exchange("GET", path, null, readTimeoutMs) { _, input, status, headers ->
            HttpResponse(status, headers, readBody(input, status, headers))
        }

    /** `POST [path]` with a JSON body. */
    fun postJson(path: String, json: String, readTimeoutMs: Int? = null): HttpResponse =
        exchange("POST", path, json.toByteArray(Charsets.UTF_8), readTimeoutMs) { _, input, status, headers ->
            HttpResponse(status, headers, readBody(input, status, headers))
        }

    /**
     * `GET [path]`, a 200's body streamed into [target] (parent directories
     * created) and an empty body returned. Any other status leaves [target]
     * alone and returns its body (at most 64 KiB). A failure half-way leaves [target]
     * as it was and no temporary file.
     */
    fun download(path: String, target: File, maxBytes: Long? = null): HttpResponse =
        exchange("GET", path, null, null) { _, input, status, headers ->
            if (status != 200) {
                return@exchange HttpResponse(status, headers, readBody(input, status, headers))
            }
            // A promised length above the limit is refused before any byte.
            val promised = headers["content-length"]?.trim()?.toLongOrNull()
            if (maxBytes != null && promised != null && promised > maxBytes) {
                throw ResponseTooLargeException(maxBytes)
            }
            val parent = target.absoluteFile.parentFile
            parent?.mkdirs()
            val temp = File(parent, ".${target.name}.part-${System.nanoTime()}")
            try {
                FileOutputStream(temp).use { file ->
                    // Chunked and close-delimited bodies are cut off as soon
                    // as they pass the limit.
                    val out = if (maxBytes == null) file else LimitedOutputStream(file, maxBytes)
                    copyBody(input, status, headers, out)
                }
                Files.move(
                    temp.toPath(),
                    target.toPath(),
                    StandardCopyOption.REPLACE_EXISTING,
                    StandardCopyOption.ATOMIC_MOVE,
                )
            } finally {
                temp.delete()
            }
            HttpResponse(status, headers, ByteArray(0))
        }

    private fun <T> exchange(
        method: String,
        path: String,
        body: ByteArray?,
        timeoutMs: Int?,
        read: (Socket, InputStream, Int, Map<String, String>) -> T,
    ): T {
        Socket().use { socket ->
            socket.connect(InetSocketAddress(host, port), connectTimeoutMs)
            socket.soTimeout = timeoutMs ?: readTimeoutMs
            val out = BufferedOutputStream(socket.getOutputStream())
            val head = StringBuilder()
                .append("$method $path HTTP/1.1\r\n")
                .append("Host: $host:$port\r\n")
                .append("Connection: close\r\n")
            if (token != null) {
                head.append("Authorization: Bearer $token\r\n")
                identity?.invoke()?.let { id ->
                    id.shellVersionName?.takeIf(::isSafeHeaderValue)
                        ?.let { head.append("X-Perch-Shell: $it\r\n") }
                    id.packageName?.takeIf(::isSafeHeaderValue)
                        ?.let { head.append("X-Perch-App: $it\r\n") }
                }
            }
            if (body != null) {
                head.append("Content-Type: application/json; charset=utf-8\r\n")
                head.append("Content-Length: ${body.size}\r\n")
            }
            head.append("\r\n")
            out.write(head.toString().toByteArray(Charsets.UTF_8))
            if (body != null) out.write(body)
            out.flush()

            val input = BufferedInputStream(socket.getInputStream())
            val statusLine = readLine(input)
                ?: throw IOException("The server closed the connection without an answer")
            val match = statusPattern.matchEntire(statusLine)
                ?: throw IOException("Malformed HTTP status line")
            val status = match.groupValues[1].toInt()
            val headers = LinkedHashMap<String, String>()
            while (true) {
                val line = readLine(input)
                    ?: throw IOException("The connection closed in the middle of the headers")
                if (line.isEmpty()) break
                val colon = line.indexOf(':')
                if (colon <= 0) throw IOException("Malformed HTTP header line")
                val name = line.substring(0, colon).trim().lowercase()
                val value = line.substring(colon + 1).trim()
                headers[name] = headers[name]?.let { "$it,$value" } ?: value
            }
            return read(socket, input, status, headers)
        }
    }

    /**
     * The body in memory. Only a 200's is unlimited: an error body (any other
     * status) is at most [MAX_ERROR_BODY] bytes, so a hostile or broken server
     * cannot fill the phone's memory with one.
     */
    private fun readBody(input: InputStream, status: Int, headers: Map<String, String>): ByteArray {
        val bytes = ByteArrayOutputStream()
        if (status == 200) {
            copyBody(input, status, headers, bytes)
        } else {
            val promised = headers["content-length"]?.trim()?.toLongOrNull()
            if (promised != null && promised > MAX_ERROR_BODY) throw errorBodyTooLarge()
            val limited = LimitedOutputStream(bytes, MAX_ERROR_BODY) { errorBodyTooLarge() }
            copyBody(input, status, headers, limited)
        }
        return bytes.toByteArray()
    }

    private fun errorBodyTooLarge() = ResponseTooLargeException(
        "The server's error answer is larger than $MAX_ERROR_BODY bytes",
    )

    /** Copies the body, framed by the status and headers, to [out]. */
    private fun copyBody(input: InputStream, status: Int, headers: Map<String, String>, out: OutputStream) {
        if (status in 100..199 || status == 204 || status == 304) return
        val buffer = ByteArray(64 * 1024)
        val encoding = headers["transfer-encoding"]?.lowercase()
        if (encoding != null && "chunked" in encoding) {
            while (true) {
                val sizeLine = readLine(input) ?: throw IOException("The chunked body ended early")
                val size = sizeLine.substringBefore(';').trim().toLongOrNull(16)
                    ?: throw IOException("Malformed chunk size")
                if (size < 0) throw IOException("Malformed chunk size")
                if (size == 0L) {
                    // Trailers, up to the empty line (or the end).
                    while (true) {
                        val trailer = readLine(input) ?: break
                        if (trailer.isEmpty()) break
                    }
                    return
                }
                copyExactly(input, out, size, buffer)
                if (readLine(input) == null) throw IOException("The chunked body ended early")
            }
        }
        val length = headers["content-length"]
        if (length != null) {
            val size = length.trim().toLongOrNull()
            if (size == null || size < 0) throw IOException("Malformed Content-Length")
            copyExactly(input, out, size, buffer)
            return
        }
        // Neither: the body ends when the server closes.
        while (true) {
            val n = input.read(buffer)
            if (n == -1) return
            out.write(buffer, 0, n)
        }
    }

    private fun copyExactly(input: InputStream, out: OutputStream, size: Long, buffer: ByteArray) {
        var left = size
        while (left > 0) {
            val n = input.read(buffer, 0, minOf(buffer.size.toLong(), left).toInt())
            if (n == -1) throw IOException("The body is shorter than promised")
            out.write(buffer, 0, n)
            left -= n
        }
    }

    /** One line without its CR LF; null at the end of the stream before any byte. */
    private fun readLine(input: InputStream): String? {
        val line = ByteArrayOutputStream()
        while (true) {
            val b = input.read()
            if (b == -1) {
                return if (line.size() == 0) null else line.toString(Charsets.UTF_8.name())
            }
            if (b == '\n'.code) {
                val bytes = line.toByteArray()
                val end = if (bytes.isNotEmpty() && bytes.last() == '\r'.code.toByte()) bytes.size - 1 else bytes.size
                return String(bytes, 0, end, Charsets.UTF_8)
            }
            line.write(b)
            if (line.size() > 64 * 1024) throw IOException("An HTTP line is too long")
        }
    }

    override fun toString(): String = "PerchHttp($host:$port)"

    private companion object {
        val statusPattern = Regex("^HTTP/1\\.[01] ([0-9]{3})(?: .*)?$")

        /** The most bytes of a non-200 body read into memory (64 KiB). */
        const val MAX_ERROR_BODY = 64L * 1024
    }
}
