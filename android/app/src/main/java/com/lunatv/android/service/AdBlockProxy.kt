package com.lunatv.android.service

import java.io.BufferedReader
import java.io.InputStreamReader
import java.net.HttpURLConnection
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.net.URL
import java.net.URLDecoder
import java.net.URLEncoder
import java.util.concurrent.Executors

/**
 * 轻量级进程内 HLS 智能去广告代理（仅清洗 .m3u8 列表，视频分片 .ts 由 ExoPlayer 直接高速拉取）
 */
object AdBlockProxy {
    private val executor = Executors.newCachedThreadPool()
    private var serverSocket: ServerSocket? = null
    @Volatile
    var port: Int = 0
        private set

    private val adKeywords = listOf("adjump", "advert", "guanggao", "sponsor", "preroll", "midroll", "/ad/", "/ads/")

    @Synchronized
    fun start() {
        if (serverSocket != null) return
        runCatching {
            val ss = ServerSocket(0, 16, InetAddress.getByName("127.0.0.1"))
            serverSocket = ss
            port = ss.localPort
            executor.execute {
                while (!ss.isClosed) {
                    runCatching {
                        val client = ss.accept()
                        executor.execute { handleClient(client) }
                    }
                }
            }
        }
    }

    fun proxiedUrl(originalUrl: String, enableAdBlock: Boolean): String {
        if (!enableAdBlock || port <= 0) return originalUrl
        val enc = URLEncoder.encode(originalUrl, "UTF-8")
        return "http://127.0.0.1:$port/playlist.m3u8?url=$enc"
    }

    private fun handleClient(socket: Socket) {
        socket.use { s ->
            s.soTimeout = 10000
            val reader = BufferedReader(InputStreamReader(s.getInputStream()))
            val reqLine = reader.readLine() ?: return
            val parts = reqLine.split(" ")
            if (parts.size < 2) return
            val pathAndQuery = parts[1]
            val queryIdx = pathAndQuery.indexOf("url=")
            if (queryIdx < 0) {
                writeResponse(s, "400 Bad Request", "text/plain", ByteArray(0))
                return
            }
            val rawParam = pathAndQuery.substring(queryIdx + 4).substringBefore("&")
            val targetUrl = URLDecoder.decode(rawParam, "UTF-8")

            try {
                val conn = (URL(targetUrl).openConnection() as HttpURLConnection).apply {
                    requestMethod = "GET"
                    instanceFollowRedirects = true
                    connectTimeout = 10000
                    readTimeout = 15000
                    setRequestProperty(
                        "User-Agent",
                        "Mozilla/5.0 (Linux; Android 14) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/121.0.0.0 Mobile Safari/537.36"
                    )
                }
                val finalUrl = conn.url.toString()
                val rawBytes = conn.inputStream.use { it.readBytes() }
                conn.disconnect()

                val text = String(rawBytes, Charsets.UTF_8)
                if (!text.trimStart().startsWith("#EXTM3U")) {
                    writeResponse(s, "200 OK", "application/vnd.apple.mpegurl", rawBytes)
                    return
                }
                val cleaned = cleanAndRewriteM3u8(text, finalUrl)
                writeResponse(
                    s,
                    "200 OK",
                    "application/vnd.apple.mpegurl; charset=utf-8",
                    cleaned.toByteArray(Charsets.UTF_8)
                )
            } catch (_: Exception) {
                val redirect = "HTTP/1.1 302 Found\r\nLocation: $targetUrl\r\nConnection: close\r\n\r\n"
                s.getOutputStream().write(redirect.toByteArray(Charsets.UTF_8))
                s.getOutputStream().flush()
            }
        }
    }

    private fun writeResponse(socket: Socket, status: String, contentType: String, body: ByteArray) {
        val header = buildString {
            append("HTTP/1.1 $status\r\n")
            append("Content-Type: $contentType\r\n")
            append("Content-Length: ${body.size}\r\n")
            append("Access-Control-Allow-Origin: *\r\n")
            append("Cache-Control: no-cache\r\n")
            append("Connection: close\r\n\r\n")
        }
        val out = socket.getOutputStream()
        out.write(header.toByteArray(Charsets.UTF_8))
        out.write(body)
        out.flush()
    }

    private data class Segment(
        val lines: List<String>,
        val duration: Double,
        val signature: String,
        val isExplicitAd: Boolean
    )

    private data class Section(
        val hadDiscontinuity: Boolean,
        val segments: MutableList<Segment> = mutableListOf()
    )

    private fun cleanAndRewriteM3u8(content: String, baseUrl: String): String {
        val baseUri = runCatching { URI(baseUrl) }.getOrNull()

        // Master playlist -> rewrite sub-playlists back through local proxy
        if (content.contains("#EXT-X-STREAM-INF") && !content.contains("#EXTINF:")) {
            return content.lines().joinToString("\n") { line ->
                val t = line.trim()
                if (t.isEmpty() || t.startsWith("#")) line
                else {
                    val resolved = resolveUrl(t, baseUri)
                    proxiedUrl(resolved, true)
                }
            }
        }

        val headerLines = mutableListOf<String>()
        val footerLines = mutableListOf<String>()
        val sections = mutableListOf<Section>()
        var currentSection: Section? = null
        val pendingLines = mutableListOf<String>()
        var pendingDur = 0.0
        var inBody = false

        for (line in content.lines()) {
            val trimmed = line.trim()
            if (trimmed.isEmpty()) continue
            if (trimmed == "#EXT-X-ENDLIST") {
                footerLines.add(trimmed)
                continue
            }
            if (trimmed.startsWith("#EXT-X-DISCONTINUITY")) {
                inBody = true
                currentSection?.let { sections.add(it) }
                currentSection = Section(hadDiscontinuity = true)
                continue
            }
            if (trimmed.startsWith("#EXTINF:")) {
                inBody = true
                if (currentSection == null) currentSection = Section(hadDiscontinuity = false)
                pendingDur = trimmed.removePrefix("#EXTINF:").substringBefore(",").toDoubleOrNull() ?: 0.0
                pendingLines.add(line)
                continue
            }
            if (!inBody) {
                headerLines.add(rewriteTagUri(line, baseUri))
                continue
            }
            if (trimmed.startsWith("#")) {
                pendingLines.add(rewriteTagUri(line, baseUri))
                continue
            }

            val resolved = resolveUrl(trimmed, baseUri)
            pendingLines.add(resolved)
            val lower = resolved.lowercase()
            val isAd = adKeywords.any { lower.contains(it) }
            val sig = segmentSignature(resolved)
            if (currentSection == null) currentSection = Section(hadDiscontinuity = false)
            currentSection.segments.add(Segment(pendingLines.toList(), pendingDur, sig, isAd))
            pendingLines.clear()
            pendingDur = 0.0
        }
        currentSection?.let { sections.add(it) }

        val sigDur = HashMap<String, Double>()
        for (sec in sections) {
            for (seg in sec.segments) {
                if (seg.isExplicitAd) continue
                sigDur[seg.signature] = (sigDur[seg.signature] ?: 0.0) + maxOf(seg.duration, 1.0)
            }
        }
        val dominantSig = sigDur.maxByOrNull { it.value }?.key ?: ""

        val out = mutableListOf<String>()
        out.addAll(headerLines)
        val multi = sections.size > 1

        for (sec in sections) {
            if (sec.segments.isEmpty()) continue
            val totalDur = sec.segments.sumOf { it.duration }
            val hasDominant = sec.segments.any { it.signature == dominantSig }
            if (multi && dominantSig.isNotEmpty() && !hasDominant && totalDur <= 65.0 && sec.segments.size <= 25) {
                continue
            }
            val kept = sec.segments.filter { !it.isExplicitAd }
            if (kept.isEmpty()) continue
            if (sec.hadDiscontinuity && out.size > headerLines.size) {
                out.add("#EXT-X-DISCONTINUITY")
            }
            for (seg in kept) out.addAll(seg.lines)
        }
        out.addAll(footerLines)
        return out.joinToString("\n")
    }

    private fun resolveUrl(raw: String, baseUri: URI?): String {
        return runCatching {
            baseUri?.resolve(raw)?.toString() ?: raw
        }.getOrDefault(raw)
    }

    private fun rewriteTagUri(line: String, baseUri: URI?): String {
        val start = line.indexOf("URI=\"")
        if (start < 0) return line
        val uriStart = start + 5
        val uriEnd = line.indexOf('"', uriStart)
        if (uriEnd < 0) return line
        val raw = line.substring(uriStart, uriEnd)
        val resolved = resolveUrl(raw, baseUri)
        return line.substring(0, uriStart) + resolved + line.substring(uriEnd)
    }

    private fun segmentSignature(urlStr: String): String {
        return runCatching {
            val u = URI(urlStr)
            val path = u.path ?: "/"
            val slash = path.lastIndexOf('/')
            val dir = if (slash >= 0) path.substring(0, slash + 1) else "/"
            val file = (if (slash >= 0) path.substring(slash + 1) else path).substringBeforeLast('.')
            val shape = when {
                file.length in 16..64 && file.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' } ->
                    "hex:${file.length}"
                file.any { it.isDigit() } && file.dropWhile { !it.isDigit() }.all { it.isDigit() } ->
                    "seq:${file.takeWhile { !it.isDigit() }}"
                else -> "other"
            }
            "${u.host}$dir|$shape"
        }.getOrDefault("unknown")
    }
}
