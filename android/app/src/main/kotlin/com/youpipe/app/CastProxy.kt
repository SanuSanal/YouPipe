package com.youpipe.app

import android.util.Log
import java.io.BufferedInputStream
import java.io.BufferedOutputStream
import java.io.File
import java.io.OutputStream
import java.io.RandomAccessFile
import java.net.Inet4Address
import java.net.NetworkInterface
import java.net.ServerSocket
import java.net.Socket
import java.util.UUID
import java.util.concurrent.Executors

/**
 * A tiny HTTP server on the local network that serves the current video to a Chromecast or DLNA
 * renderer (docs/cast.md).
 *
 * The receiver can't fetch googlevideo URLs itself: they're bound to this phone's IP and InnerTube
 * client. So it asks this proxy (`http://<phone>:<port>/a/<token>`), which fetches the video from
 * this phone in 1 MB ranges with the right User-Agent, or reads a downloaded file. Only tokens
 * handed out by [register] are served, and the server only runs while a Cast session is live.
 */
object CastProxy {
    private const val TAG = "YouPipeCastProxy"
    private const val KEEP_TOKENS = 4
    private const val MAX_REFUSALS = 5

    /** Byte seeking allowed, streaming transfer (DLNA.ORG_OP=01, FLAGS). Also used in the DIDL metadata. */
    const val DLNA_FEATURES = "DLNA.ORG_OP=01;DLNA.ORG_CI=0;DLNA.ORG_FLAGS=01700000000000000000000000000000"

    private sealed interface Source {
        data class Remote(
            val videoId: String,
            val maxHighFpsHeight: Int,
        ) : Source

        data class Local(
            val file: File,
        ) : Source
    }

    /** A streamed video resolved for one token: something that can write any byte range of one MP4. */
    private class Stream(
        val mime: String,
        val size: Long,
        val write: (start: Long, end: Long, out: OutputStream) -> Unit,
    )

    /** googlevideo refused the URL: it expired, or belongs to another address. */
    private class RefusedException : Exception("HTTP 403")

    private val pool = Executors.newCachedThreadPool()
    private val sources = LinkedHashMap<String, Source>()
    private val streams = HashMap<String, Stream>()
    private var server: ServerSocket? = null

    @Synchronized
    fun start() {
        if (server != null) return
        val socket = ServerSocket(0)
        server = socket
        pool.execute { accept(socket) }
    }

    @Synchronized
    fun stop() {
        runCatching { server?.close() }
        server = null
        sources.clear()
        streams.clear()
    }

    /** What a receiver should load: the proxy URL and the video's content type. */
    class Registered(
        val url: String,
        val contentType: String,
    )

    /**
     * Makes a song available to receivers on the LAN. For a streamed song this resolves the stream
     * (network work: call it off the main thread). Null when the phone has no LAN address.
     */
    fun register(
        videoId: String,
        localPath: String?,
        maxHighFpsHeight: Int,
    ): Registered? {
        val host = lanAddress() ?: return null
        val token = UUID.randomUUID().toString().replace("-", "")
        val port: Int
        synchronized(this) {
            start()
            port = server!!.localPort
            sources[token] = if (localPath != null) Source.Local(File(localPath)) else Source.Remote(videoId, maxHighFpsHeight)
            while (sources.size > KEEP_TOKENS) {
                val oldest = sources.keys.first()
                sources.remove(oldest)
                streams.remove(oldest)
            }
        }
        val mime = if (localPath != null) mimeOf(File(localPath)) else streamFor(token, videoId, maxHighFpsHeight).mime
        return Registered("http://$host:$port/a/$token", mime)
    }

    private fun accept(socket: ServerSocket) {
        while (!socket.isClosed) {
            val client = runCatching { socket.accept() }.getOrNull() ?: break
            pool.execute { runCatching { serve(client) }.onFailure { Log.d(TAG, "request ended: $it") } }
        }
    }

    private fun serve(client: Socket) =
        client.use { socket ->
            socket.soTimeout = 30_000
            val request = MiniHttp.readRequest(BufferedInputStream(socket.getInputStream())) ?: return
            val out = BufferedOutputStream(socket.getOutputStream(), 64 * 1024)
            val method = request.method
            val token = request.path?.takeIf { it.startsWith("/a/") }?.removePrefix("/a/")?.substringBefore('?')
            val source = synchronized(this) { token?.let { sources[it] } }
            if (source == null || (method != "GET" && method != "HEAD")) {
                MiniHttp.writeHead(out, 404, "Not Found", emptyMap())
                out.flush()
                return
            }
            val head = method == "HEAD"
            when (source) {
                is Source.Local -> serveFile(source.file, request.headers["range"], head, out)
                is Source.Remote -> serveRemote(token!!, source, request.headers["range"], head, out)
            }
            out.flush()
        }

    private fun serveFile(
        file: File,
        rangeHeader: String?,
        head: Boolean,
        out: OutputStream,
    ) {
        val size = file.length()
        val (start, end) = MiniHttp.parseRange(rangeHeader, size)
        writeRangeHead(out, rangeHeader != null, start, end, size, mimeOf(file))
        if (head) return
        RandomAccessFile(file, "r").use { raf ->
            raf.seek(start)
            val buffer = ByteArray(64 * 1024)
            var left = end - start + 1
            while (left > 0) {
                val n = raf.read(buffer, 0, minOf(buffer.size.toLong(), left).toInt())
                if (n < 0) break
                out.write(buffer, 0, n)
                left -= n
            }
        }
    }

    private fun serveRemote(
        token: String,
        source: Source.Remote,
        rangeHeader: String?,
        head: Boolean,
        out: OutputStream,
    ) {
        val stream = streamFor(token, source.videoId, source.maxHighFpsHeight)
        val (start, end) = MiniHttp.parseRange(rangeHeader, stream.size)
        writeRangeHead(out, rangeHeader != null, start, end, stream.size, stream.mime)
        if (!head) stream.write(start, end, out)
    }

    private fun streamFor(
        token: String,
        videoId: String,
        maxHighFpsHeight: Int,
    ): Stream {
        synchronized(this) { streams[token] }?.let { return it }
        val stream = resolve(videoId, maxHighFpsHeight)
        return synchronized(this) { streams.getOrPut(token) { stream } }
    }

    /**
     * YouTube's separate H.264 and AAC files joined into one MP4 ([JoinedMp4]); or its muxed MP4 (360p), which it
     * rarely offers any more. Downloaded videos are served from their file instead.
     */
    private fun resolve(
        videoId: String,
        maxHighFpsHeight: Int,
    ): Stream {
        val found = StreamExtractorChannel.castStreams(videoId, maxHighFpsHeight)
        val video = found.video
        val audio = found.audio
        if (video != null && audio != null) {
            try {
                val again = { StreamExtractorChannel.castStreams(videoId, maxHighFpsHeight) }
                val joined =
                    JoinedMp4.open(
                        joinSource(video, Remote(video.url) { again().video?.takeIf { it.itag == video.itag }?.url }),
                        joinSource(audio, Remote(audio.url) { again().audio?.takeIf { it.itag == audio.itag }?.url }),
                    )
                Log.d(TAG, "$videoId: joined ${video.height}p${video.fps}, ${joined.size} bytes")
                return Stream("video/mp4", joined.size, joined::write)
            } catch (e: Exception) {
                if (found.muxed == null) throw e
                Log.w(TAG, "$videoId: can't join, using the muxed stream: $e")
            }
        }
        val muxed = found.muxed ?: throw IllegalStateException("No streams for $videoId")
        val remote = Remote(muxed.content) { StreamExtractorChannel.castStreams(videoId, maxHighFpsHeight).muxed?.content }
        val size =
            muxed.itagItem?.contentLength?.takeIf { it > 0 }
                ?: Googlevideo.range(muxed.content, 0, 0).use { Googlevideo.totalSize(it) }
                ?: throw IllegalStateException("Unknown size")
        Log.d(TAG, "$videoId: muxed ${muxed.height}p, $size bytes")
        return Stream(muxed.format?.mimeType ?: "video/mp4", size) { start, end, out ->
            var offset = start
            while (offset <= end) {
                val bytes = remote.read(offset, minOf(end, offset + Googlevideo.CHUNK - 1))
                out.write(bytes)
                offset += bytes.size
            }
        }
    }

    private fun joinSource(
        format: DashFormat,
        remote: Remote,
    ) = JoinedMp4.Source(format.init.last, format.index.first, format.index.last, remote::read)

    /** One googlevideo file. [refresh] extracts a new URL for the same file, for when this one is refused. */
    private class Remote(
        @Volatile private var url: String,
        private val refresh: () -> String?,
    ) {
        /** Exactly the bytes `start..end`, in requests of at most 1 MB. */
        fun read(
            start: Long,
            end: Long,
        ): ByteArray {
            val bytes = ByteArray((end - start + 1).toInt())
            var done = 0
            while (done < bytes.size) {
                val from = start + done
                val chunk = chunk(from, minOf(end, from + Googlevideo.CHUNK - 1))
                chunk.copyInto(bytes, done)
                done += chunk.size
            }
            return bytes
        }

        private fun chunk(
            start: Long,
            end: Long,
        ): ByteArray {
            var tries = 0
            while (true) {
                val used = url
                try {
                    return fetch(used, start, end)
                } catch (e: RefusedException) {
                    // Now and then googlevideo refuses a good URL for a moment (docs/streaming.md), so new URLs
                    // take turns with waiting.
                    if (++tries > MAX_REFUSALS) throw e
                    Log.d(TAG, "refused at $start, try $tries")
                    Thread.sleep(400L * tries)
                    // Another request may have replaced it already.
                    if (tries % 2 == 0) synchronized(this) { if (url == used) refresh()?.let { url = it } }
                }
            }
        }

        private fun fetch(
            url: String,
            start: Long,
            end: Long,
        ): ByteArray =
            Googlevideo.range(url, start, end).use { response ->
                if (response.code == 403) throw RefusedException()
                if (response.code != 206) throw IllegalStateException("HTTP ${response.code}")
                val bytes = response.body?.bytes() ?: ByteArray(0)
                check(bytes.isNotEmpty() && bytes.size <= end - start + 1) { "Got ${bytes.size} bytes at $start" }
                bytes
            }
    }

    private fun writeRangeHead(
        out: OutputStream,
        partial: Boolean,
        start: Long,
        end: Long,
        size: Long,
        mime: String,
    ) {
        val headers =
            buildMap {
                put("Content-Type", mime)
                put("Content-Length", (end - start + 1).toString())
                put("Accept-Ranges", "bytes")
                if (partial) put("Content-Range", "bytes $start-$end/$size")
                // DLNA renderers (e.g. Samsung TVs) want these to allow seeking and streaming.
                put("contentFeatures.dlna.org", DLNA_FEATURES)
                put("transferMode.dlna.org", "Streaming")
            }
        if (partial) {
            MiniHttp.writeHead(out, 206, "Partial Content", headers)
        } else {
            MiniHttp.writeHead(out, 200, "OK", headers)
        }
    }

    private fun mimeOf(file: File) = if (file.extension.equals("webm", ignoreCase = true)) "video/webm" else "video/mp4"

    /** This phone's IPv4 address on the local network (Wi-Fi first). */
    private fun lanAddress(): String? {
        val candidates =
            NetworkInterface
                .getNetworkInterfaces()
                ?.toList()
                .orEmpty()
                .filter { it.isUp && !it.isLoopback }
                .sortedByDescending { it.name.startsWith("wlan") }
        return candidates
            .flatMap { it.inetAddresses.toList() }
            .firstOrNull { it is Inet4Address && it.isSiteLocalAddress }
            ?.hostAddress
    }
}
