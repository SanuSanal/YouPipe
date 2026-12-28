package com.youpipe.app

import java.io.ByteArrayOutputStream
import java.io.DataOutputStream
import java.io.OutputStream

/**
 * YouTube's separate video and audio files presented as one fragmented MP4, for receivers that can only play a
 * single file (docs/cast.md).
 *
 * Both files are fragmented MP4s with a segment index (`sidx`) that gives every segment's size and time. The joined
 * file has one chunk per video segment: that segment and the audio that plays with it, cut into half-second pieces of
 * each in turn. (Simply alternating YouTube's own segments, 5 to 10 seconds long, leaves a Samsung TV waiting forever:
 * its audio buffer fills up before any video arrives.) Nothing is re-encoded or stored.
 *
 * The exact size must be known before any chunk is made, so each chunk gets a fixed size that always suffices, and
 * the rest of it is filled with an empty `free` box. That way any byte range can be made on demand.
 */
internal class JoinedMp4 private constructor(
    private val header: ByteArray,
    private val chunks: List<Chunk>,
    /** The seek table (`mfra`), which some receivers look for at the end of the file. */
    private val footer: ByteArray,
    private val video: Track,
    private val audio: Track,
) {
    private val footerStart = chunks.last().let { it.start + it.size }

    val size = footerStart + footer.size

    /** One of the two files. [read] returns exactly the bytes `start..endInclusive`; the rest are its header's ranges. */
    class Source(
        val initEnd: Long,
        val indexStart: Long,
        val indexEnd: Long,
        val read: (start: Long, endInclusive: Long) -> ByteArray,
    )

    /** A segment of one of the two files; times are in its timescale. */
    private class Ref(
        val offset: Long,
        val size: Int,
        val time: Long,
        val duration: Long,
    )

    private class Track(
        val id: Int,
        val source: Source,
        val timescale: Long,
        val refs: List<Ref>,
        val defaultDuration: Long,
        val defaultSize: Int,
        val defaultFlags: Int,
    ) {
        fun seconds(time: Long) = time.toDouble() / timescale

        val duration get() = refs.sumOf { it.duration }
    }

    /** One picture or AAC frame: [size] bytes at [at] in [bytes]. */
    private class Sample(
        val bytes: ByteArray,
        val at: Int,
        val size: Int,
        val time: Long,
        val duration: Long,
        val flags: Int,
        val compositionOffset: Int,
    )

    /** One video segment with its audio, at [start] in the joined file. */
    private class Chunk(
        val index: Int,
        val start: Long,
        val size: Int,
        val video: Ref,
        /** Every audio segment that overlaps the video; only the samples from [from] until [until] are used. */
        val audio: List<Ref>,
        val from: Double,
        val until: Double,
    )

    /** Recently used bytes, by a key: receivers open the file several times while starting. */
    private class Cache<K>(
        private val limit: Long,
    ) {
        private val entries = LinkedHashMap<K, ByteArray>(16, 0.75f, true)
        private var total = 0L

        fun get(
            key: K,
            make: () -> ByteArray,
        ): ByteArray {
            synchronized(entries) { entries[key] }?.let { return it }
            val bytes = make()
            synchronized(entries) {
                if (entries.put(key, bytes) == null) total += bytes.size
                val oldest = entries.entries.iterator()
                while (total > limit && entries.size > 1) {
                    total -= oldest.next().value.size
                    oldest.remove()
                }
            }
            return bytes
        }
    }

    private val made = Cache<Int>(24L * 1024 * 1024)
    private val sounds = Cache<Long>(2L * 1024 * 1024)

    /** Writes the bytes `start..endInclusive` of the joined file. */
    fun write(
        start: Long,
        endInclusive: Long,
        out: OutputStream,
    ) {
        var at = start

        /** Writes the part of [bytes], which sit at [offset] in the file, that is still wanted. */
        fun part(
            bytes: ByteArray,
            offset: Long,
        ) {
            val from = (at - offset).toInt()
            val count = minOf((bytes.size - from).toLong(), endInclusive + 1 - at).toInt()
            out.write(bytes, from, count)
            at += count
        }
        if (at < header.size) part(header, 0)
        if (at <= endInclusive && at < footerStart) {
            var i = chunks.binarySearch { c -> if (c.start + c.size <= at) -1 else if (c.start > at) 1 else 0 }
            while (at <= endInclusive && i < chunks.size) {
                val chunk = chunks[i++]
                part(made.get(chunk.index) { make(chunk) }, chunk.start)
            }
        }
        if (at <= endInclusive) part(footer, footerStart)
    }

    private fun read(
        track: Track,
        ref: Ref,
    ): ByteArray =
        track.source.read(ref.offset, ref.offset + ref.size - 1).also {
            check(it.size == ref.size) { "Short segment: ${it.size} of ${ref.size}" }
        }

    private fun make(chunk: Chunk): ByteArray {
        val pictures = samples(read(video, chunk.video), video)
        val sound =
            chunk.audio
                .flatMap { ref -> samples(sounds.get(ref.offset) { read(audio, ref) }, audio) }
                .filter { audio.seconds(it.time) >= chunk.from && audio.seconds(it.time) < chunk.until }
        val out = ByteArrayOutputStream(chunk.size)
        val first = pictures.firstOrNull()?.let { video.seconds(it.time) } ?: 0.0
        var sequence = chunk.index * 1024 + 1
        var v = 0
        var a = 0
        var piece = 1
        while (v < pictures.size || a < sound.size) {
            val until = first + piece++ * PIECE_SECONDS

            fun take(
                all: List<Sample>,
                from: Int,
                track: Track,
            ): Int {
                var to = from
                while (to < all.size && track.seconds(all[to].time) < until) to++
                if (to > from) out.write(fragment(all.subList(from, to), track.id, sequence++))
                return to
            }
            // Video first: the seek table points at the start of the chunk.
            v = take(pictures, v, video)
            a = take(sound, a, audio)
        }
        val left = chunk.size - out.size()
        check(left >= 8) { "Chunk ${chunk.index} needs ${out.size()} of ${chunk.size} bytes" }
        out.write(ByteArray(left).also {
            it.putInt(0, left)
            "free".toByteArray().copyInto(it, 4)
        })
        return out.toByteArray()
    }

    companion object {
        private const val PIECE_SECONDS = 0.5

        /** Room for the boxes around the media: 16 bytes for each of up to 62 pictures and 50 AAC frames a second,
         * and about 100 for each of the 4 fragments a second. */
        private const val OVERHEAD_PER_SECOND = 112 * 16 + 4 * 100
        private const val OVERHEAD = 4096
        private const val VIDEO_ID = 1
        private const val AUDIO_ID = 2

        /** Reads both headers (network work) and lays the joined file out. */
        fun open(
            video: Source,
            audio: Source,
        ): JoinedMp4 {
            val videoHead = video.read(0, video.indexEnd)
            val audioHead = audio.read(0, audio.indexEnd)
            val pictures = track(VIDEO_ID, videoHead, video)
            val sound = track(AUDIO_ID, audioHead, audio)
            check(pictures.refs.isNotEmpty() && sound.refs.isNotEmpty()) { "Empty index" }

            val movie = header(videoHead, audioHead, video, audio, pictures)
            var at = movie.size + 8L + 32 + 12 * pictures.refs.size // the index's own size
            val last = pictures.refs.lastIndex
            val chunks =
                pictures.refs.mapIndexed { i, ref ->
                    val from = if (i == 0) Double.NEGATIVE_INFINITY else pictures.seconds(ref.time)
                    val until = if (i == last) Double.POSITIVE_INFINITY else pictures.seconds(pictures.refs[i + 1].time)
                    // A little wider than needed, as the two files round their times differently.
                    val heard =
                        sound.refs.filter {
                            sound.seconds(it.time) < until + 0.1 && sound.seconds(it.time + it.duration) > from - 0.1
                        }
                    val start = pictures.seconds(ref.time)
                    val end =
                        maxOf(
                            pictures.seconds(ref.time + ref.duration),
                            if (i == last) sound.seconds(sound.refs.last().let { it.time + it.duration }) else 0.0,
                        )
                    val overhead = OVERHEAD + ((end - start) * OVERHEAD_PER_SECOND).toInt()
                    val size = ref.size + heard.sumOf { it.size } + overhead
                    Chunk(i, at, size, ref, heard, from, until).also { at += size }
                }
            return JoinedMp4(movie + index(chunks, pictures), chunks, seekTable(chunks), pictures, sound)
        }

        private fun track(
            id: Int,
            head: ByteArray,
            source: Source,
        ): Track {
            val moov = children(head, boxes(head, 0, source.initEnd.toInt() + 1).named("moov"))
            val trex = children(head, moov.named("mvex")).named("trex").body
            val index = parseIndex(head, source)
            return Track(id, source, index.first, index.second, head.uint(trex + 12), head.int(trex + 16), head.int(trex + 20))
        }

        private class Box(
            val type: String,
            val start: Int,
            val end: Int,
        ) {
            val body get() = start + 8
        }

        private fun ByteArray.int(at: Int): Int =
            (this[at].toInt() and 0xff shl 24) or (this[at + 1].toInt() and 0xff shl 16) or
                (this[at + 2].toInt() and 0xff shl 8) or (this[at + 3].toInt() and 0xff)

        private fun ByteArray.uint(at: Int): Long = int(at).toLong() and 0xffffffffL

        private fun ByteArray.long(at: Int): Long = (uint(at) shl 32) or uint(at + 4)

        private fun ByteArray.putInt(
            at: Int,
            value: Int,
        ) {
            for (i in 0..3) this[at + i] = (value ushr (24 - 8 * i)).toByte()
        }

        private fun ByteArray.putLong(
            at: Int,
            value: Long,
        ) {
            putInt(at, (value ushr 32).toInt())
            putInt(at + 4, value.toInt())
        }

        private fun boxes(
            bytes: ByteArray,
            start: Int,
            end: Int,
        ): List<Box> {
            val found = ArrayList<Box>()
            var at = start
            while (at + 8 <= end) {
                val size = bytes.uint(at)
                check(size >= 8 && at + size <= end) { "Bad box at $at" }
                found.add(Box(String(bytes, at + 4, 4, Charsets.ISO_8859_1), at, (at + size).toInt()))
                at += size.toInt()
            }
            return found
        }

        private fun List<Box>.named(type: String) = firstOrNull { it.type == type } ?: error("No $type box")

        private fun children(
            bytes: ByteArray,
            box: Box,
        ) = boxes(bytes, box.body, box.end)

        private fun parseIndex(
            head: ByteArray,
            source: Source,
        ): Pair<Long, List<Ref>> {
            val sidx = boxes(head, source.indexStart.toInt(), source.indexEnd.toInt() + 1).named("sidx")
            val b = sidx.body
            val wide = head[b].toInt() == 1
            val timescale = head.uint(b + 8)
            var time = if (wide) head.long(b + 12) else head.uint(b + 12)
            val firstOffset = if (wide) head.long(b + 20) else head.uint(b + 16)
            var at = b + if (wide) 28 else 20
            val count = head.int(at) and 0xffff
            at += 4
            var offset = sidx.end + firstOffset
            val refs =
                List(count) {
                    val size = head.int(at)
                    check(size > 0) { "Nested index" }
                    val duration = head.uint(at + 4)
                    Ref(offset, size, time, duration).also {
                        offset += size
                        time += duration
                        at += 12
                    }
                }
            return timescale to refs
        }

        private fun box(
            type: String,
            vararg parts: ByteArray,
        ): ByteArray {
            val out = ByteArrayOutputStream()
            DataOutputStream(out).apply {
                writeInt(8 + parts.sumOf { it.size })
                write(type.toByteArray(Charsets.ISO_8859_1))
                parts.forEach { write(it) }
            }
            return out.toByteArray()
        }

        /** `ftyp` and a `moov` with the video's track as 1 and the audio's as 2. */
        private fun header(
            videoHead: ByteArray,
            audioHead: ByteArray,
            video: Source,
            audio: Source,
            index: Track,
        ): ByteArray {
            val videoMoov = children(videoHead, boxes(videoHead, 0, video.initEnd.toInt() + 1).named("moov"))
            val audioMoov = children(audioHead, boxes(audioHead, 0, audio.initEnd.toInt() + 1).named("moov"))

            fun ByteArray.cut(box: Box) = copyOfRange(box.start, box.end)
            val mvhd = videoHead.cut(videoMoov.named("mvhd"))
            val wide = mvhd[8].toInt() == 1
            val timescale = mvhd.uint(if (wide) 28 else 20)
            val duration = index.duration * timescale / index.timescale
            if (wide) mvhd.putLong(32, duration) else mvhd.putInt(24, duration.coerceAtMost(0xffffffffL).toInt())
            mvhd.putInt(mvhd.size - 4, AUDIO_ID + 1) // next_track_ID

            fun track(
                head: ByteArray,
                moov: List<Box>,
                id: Int,
            ): ByteArray {
                val trak = head.cut(moov.named("trak"))
                val tkhd = boxes(trak, 8, trak.size).named("tkhd")
                trak.putInt(tkhd.body + if (trak[tkhd.body].toInt() == 1) 20 else 12, id)
                return trak
            }

            fun defaults(
                head: ByteArray,
                moov: List<Box>,
                id: Int,
            ): ByteArray = head.cut(children(head, moov.named("mvex")).named("trex")).also { it.putInt(12, id) }

            val mehd = ByteArray(12).also {
                it[0] = 1
                it.putLong(4, duration)
            }
            return box("ftyp", "iso5".toByteArray(), ByteArray(4).also { it.putInt(0, 512) }, "iso5iso6mp41".toByteArray()) +
                box(
                    "moov",
                    mvhd,
                    track(videoHead, videoMoov, VIDEO_ID),
                    track(audioHead, audioMoov, AUDIO_ID),
                    box(
                        "mvex",
                        box("mehd", mehd),
                        defaults(videoHead, videoMoov, VIDEO_ID),
                        defaults(audioHead, audioMoov, AUDIO_ID),
                    ),
                )
        }

        /** A `sidx` with one entry per chunk, so receivers can seek without scanning the file. */
        private fun index(
            chunks: List<Chunk>,
            video: Track,
        ): ByteArray {
            val out = ByteArrayOutputStream()
            DataOutputStream(out).apply {
                writeInt(1 shl 24) // version 1
                writeInt(VIDEO_ID)
                writeInt(video.timescale.toInt())
                writeLong(video.refs.first().time)
                writeLong(0)
                writeInt(chunks.size) // reserved (16 bits), count (16 bits)
                for (c in chunks) {
                    writeInt(c.size)
                    writeInt(c.video.duration.toInt())
                    writeInt(0x90000000.toInt()) // starts with a key frame
                }
            }
            return box("sidx", out.toByteArray())
        }

        /** The `mfra` box: when each chunk plays and where it starts. */
        private fun seekTable(chunks: List<Chunk>): ByteArray {
            val out = ByteArrayOutputStream()
            DataOutputStream(out).apply {
                writeInt(1 shl 24) // version 1
                writeInt(VIDEO_ID)
                writeInt(0) // the three numbers after each offset take a byte each
                writeInt(chunks.size)
                for (c in chunks) {
                    writeLong(c.video.time)
                    writeLong(c.start)
                    repeat(3) { writeByte(1) } // first traf, trun and sample
                }
            }
            val table = box("tfra", out.toByteArray())
            val size = ByteArray(8).also { it.putInt(4, 8 + table.size + 16) }
            return box("mfra", table, box("mfro", size))
        }

        /** A `moof` and `mdat` with these samples, which follow each other in time. */
        private fun fragment(
            samples: List<Sample>,
            trackId: Int,
            sequence: Int,
        ): ByteArray {
            val mfhd = box("mfhd", ByteArray(8).also { it.putInt(4, sequence) })
            val tfhd =
                box(
                    "tfhd",
                    ByteArray(8).also {
                        it.putInt(0, 0x020000) // offsets count from the moof
                        it.putInt(4, trackId)
                    },
                )
            val tfdt =
                box(
                    "tfdt",
                    ByteArray(12).also {
                        it[0] = 1
                        it.putLong(4, samples.first().time)
                    },
                )
            val run = ByteArray(12 + 16 * samples.size)
            run.putInt(0, 0x01000f01) // version 1; data offset, then duration, size, flags and composition offset
            run.putInt(4, samples.size)
            val moofSize = 8 + mfhd.size + 8 + tfhd.size + tfdt.size + 8 + run.size
            run.putInt(8, moofSize + 8)
            samples.forEachIndexed { i, s ->
                run.putInt(12 + 16 * i, s.duration.toInt())
                run.putInt(16 + 16 * i, s.size)
                run.putInt(20 + 16 * i, s.flags)
                run.putInt(24 + 16 * i, s.compositionOffset)
            }
            val media = ByteArray(samples.sumOf { it.size })
            var at = 0
            for (s in samples) {
                s.bytes.copyInto(media, at, s.at, s.at + s.size)
                at += s.size
            }
            return box("moof", mfhd, box("traf", tfhd, tfdt, box("trun", run))) + box("mdat", media)
        }

        /** Every sample of a segment, from its fragments' `tfhd`, `tfdt` and `trun` boxes. */
        private fun samples(
            bytes: ByteArray,
            track: Track,
        ): List<Sample> {
            val found = ArrayList<Sample>()
            for (moof in boxes(bytes, 0, bytes.size).filter { it.type == "moof" }) {
                for (traf in children(bytes, moof).filter { it.type == "traf" }) {
                    val parts = children(bytes, traf)
                    val tfhd = parts.named("tfhd").body
                    val has = bytes.int(tfhd)
                    check(has and 1 == 0) { "Absolute data offsets" }
                    var at = tfhd + 8 + if (has and 2 != 0) 4 else 0
                    val duration = if (has and 8 != 0) bytes.uint(at).also { at += 4 } else track.defaultDuration
                    val size = if (has and 0x10 != 0) bytes.int(at).also { at += 4 } else track.defaultSize
                    val flags = if (has and 0x20 != 0) bytes.int(at) else track.defaultFlags
                    val tfdt = parts.named("tfdt").body
                    var time = if (bytes[tfdt].toInt() == 1) bytes.long(tfdt + 4) else bytes.uint(tfdt + 4)
                    var data = moof.start
                    for (trun in parts.filter { it.type == "trun" }.map { it.body }) {
                        val run = bytes.int(trun)
                        val count = bytes.int(trun + 4)
                        at = trun + 8
                        if (run and 1 != 0) data = moof.start + bytes.int(at).also { at += 4 }
                        val firstFlags = if (run and 4 != 0) bytes.int(at).also { at += 4 } else null
                        repeat(count) { i ->
                            val d = if (run and 0x100 != 0) bytes.uint(at).also { at += 4 } else duration
                            val n = if (run and 0x200 != 0) bytes.int(at).also { at += 4 } else size
                            val own = if (run and 0x400 != 0) bytes.int(at).also { at += 4 } else null
                            val offset = if (run and 0x800 != 0) bytes.int(at).also { at += 4 } else 0
                            val f = own ?: if (i == 0 && firstFlags != null) firstFlags else flags
                            found.add(Sample(bytes, data, n, time, d, f, offset))
                            time += d
                            data += n
                        }
                    }
                }
            }
            return found
        }
    }
}
