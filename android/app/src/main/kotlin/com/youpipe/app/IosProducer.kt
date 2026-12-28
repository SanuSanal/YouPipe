package com.youpipe.app

import android.util.Log
import okhttp3.MediaType.Companion.toMediaType
import okhttp3.Request
import okhttp3.RequestBody.Companion.toRequestBody
import org.json.JSONArray
import org.json.JSONObject
import org.schabi.newpipe.extractor.exceptions.ContentNotAvailableException

/** One DASH Representation: a stream URL with the byte ranges of its header and its index. */
data class DashFormat(
    val itag: Int,
    val url: String,
    val mimeType: String,
    val codec: String,
    val bitrate: Int,
    val init: LongRange,
    val index: LongRange,
    val width: Int = 0,
    val height: Int = 0,
    val fps: Int = 0,
    val sampleRate: Int = 0,
    /** The whole file in bytes; 0 when unknown. */
    val size: Long = 0,
)

/**
 * The videos NewPipeExtractor v0.27.2 can't get: made-for-kids ones. Its only client, VISIONOS, refuses them, so
 * they come from the IOS_PRODUCER client, as in yt-dlp and YouPipe TV (docs/streaming.md). Drop this once
 * NewPipeExtractor does it itself.
 */
object IosProducer {
    /** What the client's one response has. No captions, storyboards or chapters. */
    class Video(
        /** H.264, lowest first. */
        val video: List<DashFormat>,
        /** The best AAC of the original track. */
        val audio: DashFormat?,
        /** For a live stream. */
        val hlsUrl: String?,
        val title: String?,
        val channelId: String?,
        val channelName: String?,
        val description: String,
        val viewCount: Long?,
        val durationSeconds: Long,
        val live: Boolean,
    )

    /**
     * Runs [newPipe]; for a video its client calls unavailable, answers with [fallback] instead. The original error
     * is thrown when this client has no streams either, and for age, region and other specific refusals.
     */
    fun <T> insteadOf(
        videoId: String,
        hl: String,
        gl: String,
        newPipe: () -> T,
        fallback: (Video) -> T,
    ): T =
        try {
            newPipe()
        } catch (e: ContentNotAvailableException) {
            if (e.javaClass != ContentNotAvailableException::class.java || Googlevideo.isBotCheck(e)) throw e
            val video =
                runCatching { parse(player(videoId, hl, gl)) }
                    .onFailure { Log.w("YouPipe", "IOS_PRODUCER $videoId: $it") }
                    .getOrNull() ?: throw e
            fallback(video)
        }

    private fun player(
        videoId: String,
        hl: String,
        gl: String,
    ): JSONObject {
        val client =
            JSONObject()
                .put("clientName", "IOS_PRODUCER")
                .put("clientVersion", "0.147.945")
                .put("deviceMake", "Apple")
                .put("deviceModel", "iPhone16,2")
                .put("osName", "iPhone")
                .put("osVersion", "18.3.2.22D82")
                .put("hl", hl)
                .put("gl", gl)
        val body =
            JSONObject()
                .put("context", JSONObject().put("client", client))
                .put("videoId", videoId)
                .put("contentCheckOk", true)
                .put("racyCheckOk", true)
        val request =
            Request
                .Builder()
                .url("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
                .post(body.toString().toRequestBody("application/json".toMediaType()))
                .build()
        // Googlevideo's client, so the URLs are bound to the address family playback uses.
        Googlevideo.client.newCall(request).execute().use { response ->
            if (!response.isSuccessful) error("HTTP ${response.code}")
            return JSONObject(response.body?.string().orEmpty())
        }
    }

    /** Null when there's nothing to play. */
    internal fun parse(player: JSONObject): Video? {
        val data = player.optJSONObject("streamingData") ?: return null
        val details = player.optJSONObject("videoDetails") ?: JSONObject()
        val hls = data.optString("hlsManifestUrl").takeIf { it.isNotEmpty() }
        val all = data.optJSONArray("adaptiveFormats") ?: JSONArray()
        val formats = (0 until all.length()).map { all.getJSONObject(it) }
        val video =
            formats
                .mapNotNull(::format)
                .filter { it.codec.startsWith("avc1") && it.height >= 144 }
                .groupBy { it.height }
                .map { (_, same) -> same.maxBy { it.bitrate } }
                .sortedBy { it.height }
        val audio =
            formats
                .filter { !it.optBoolean("isDrc") && it.optJSONObject("audioTrack")?.optBoolean("audioIsDefault") != false }
                .mapNotNull(::format)
                .filter { it.codec.startsWith("mp4a") }
                .maxByOrNull { it.bitrate }
        if (hls == null && (video.isEmpty() || audio == null)) return null

        fun text(name: String) = details.optString(name).takeIf { it.isNotEmpty() }
        return Video(
            video = video,
            audio = audio,
            hlsUrl = hls,
            title = text("title"),
            channelId = text("channelId"),
            channelName = text("author"),
            description = text("shortDescription").orEmpty(),
            viewCount = text("viewCount")?.toLongOrNull(),
            durationSeconds = text("lengthSeconds")?.toLongOrNull() ?: 0,
            live = details.optBoolean("isLive"),
        )
    }

    private fun format(f: JSONObject): DashFormat? {
        fun range(name: String) = f.optJSONObject(name)?.let { it.getLong("start")..it.getLong("end") }
        val mime = f.optString("mimeType")
        return DashFormat(
            itag = f.optInt("itag"),
            url = f.optString("url").takeIf { it.isNotEmpty() } ?: return null,
            mimeType = mime.substringBefore(';'),
            codec = Regex("codecs=\"([^\"]+)\"").find(mime)?.groupValues?.get(1) ?: return null,
            bitrate = f.optInt("bitrate"),
            init = range("initRange") ?: return null,
            index = range("indexRange") ?: return null,
            width = f.optInt("width"),
            height = f.optInt("height"),
            fps = f.optInt("fps"),
            sampleRate = f.optInt("audioSampleRate"),
            size = f.optString("contentLength").toLongOrNull() ?: 0,
        )
    }
}
