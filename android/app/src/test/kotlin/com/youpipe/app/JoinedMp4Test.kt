package com.youpipe.app

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

/** [JoinedMp4] over two small made-up files with the box layout YouTube's DASH files have. */
class JoinedMp4Test {
    private fun box(
        type: String,
        vararg parts: ByteArray,
    ): ByteArray {
        val size = 8 + parts.sumOf { it.size }
        return ByteBuffer.allocate(size).putInt(size).put(type.toByteArray()).also { b -> parts.forEach { b.put(it) } }.array()
    }

    private fun ints(vararg v: Int): ByteArray = ByteBuffer.allocate(v.size * 4).also { b -> v.forEach { b.putInt(it) } }.array()

    /** 10 samples a second (a time unit is 1/100 s), each holding its own number. */
    private fun source(
        seconds: List<Int>,
        sampleSize: Int,
    ): JoinedMp4.Source {
        val mvhd = box("mvhd", ints(0, 0, 0, 1000, 0), ByteArray(76), ints(2))
        val trak = box("trak", box("tkhd", ints(0, 0, 0, 1, 0, 0), ByteArray(60)))
        val moov = box("moov", mvhd, box("mvex", box("trex", ints(0, 1, 1, 10, 0, 0x10000))), trak)
        val init = box("ftyp", "dash".toByteArray(), ints(0)) + moov
        var sample = 0
        val fragments =
            seconds.map { length ->
                val count = length * 10
                val tfhd = box("tfhd", ints(0x020010, 1, sampleSize))
                val tfdt = box("tfdt", ints(0, sample * 10))

                // Data offset and the first sample's flags (a key frame); the rest are defaults.
                fun moof(offset: Int) =
                    box("moof", box("mfhd", ints(0, 1)), box("traf", tfhd, tfdt, box("trun", ints(5, count, offset, 0x2000000))))
                val media = ByteBuffer.allocate(count * sampleSize)
                repeat(count) { i -> media.putInt(i * sampleSize, sample++) }
                moof(moof(0).size + 8) + box("mdat", media.array())
            }
        val refs = seconds.indices.map { ints(fragments[it].size, seconds[it] * 100, 0x90000000.toInt()) }
        val sidx = box("sidx", ints(0, 1, 100, 0, 0, seconds.size), *refs.toTypedArray())
        val bytes = init + sidx + fragments.reduce { a, b -> a + b }
        return JoinedMp4.Source(init.size - 1L, init.size.toLong(), init.size + sidx.size - 1L) { from, to ->
            bytes.copyOfRange(from.toInt(), to.toInt() + 1)
        }
    }

    // The segments don't line up, as in YouTube's files; the audio runs a second longer.
    private val joined = JoinedMp4.open(source(listOf(5, 5, 5, 5, 2), 40), source(listOf(10, 10, 3), 8))
    private val all = read(0, joined.size - 1)
    private val buffer = ByteBuffer.wrap(all)

    private fun read(
        start: Long,
        end: Long,
    ) = ByteArrayOutputStream().also { joined.write(start, end, it) }.toByteArray()

    private class Box(
        val type: String,
        val start: Int,
        val end: Int,
    )

    private fun boxes(
        from: Int = 0,
        to: Int = all.size,
    ): List<Box> {
        val out = ArrayList<Box>()
        var at = from
        while (at < to) {
            val size = buffer.getInt(at)
            out.add(Box(String(all, at + 4, 4), at, at + size))
            at += size
        }
        assertEquals(to, at)
        return out
    }

    private class Fragment(
        val start: Int,
        val track: Int,
        val sequence: Int,
        val time: Long,
        /** The number each sample holds, and its flags. */
        val samples: List<Pair<Int, Int>>,
    )

    private fun fragments() =
        boxes().filter { it.type == "moof" }.map { moof ->
            val (mfhd, traf) = boxes(moof.start + 8, moof.end)
            val (tfhd, tfdt, trun) = boxes(traf.start + 8, traf.end)
            var data = moof.start + buffer.getInt(trun.start + 16)
            val samples =
                List(buffer.getInt(trun.start + 12)) { i ->
                    val entry = trun.start + 20 + 16 * i
                    assertEquals(10, buffer.getInt(entry))
                    (buffer.getInt(data) to buffer.getInt(entry + 8)).also { data += buffer.getInt(entry + 4) }
                }
            Fragment(moof.start, buffer.getInt(tfhd.start + 12), buffer.getInt(mfhd.start + 12), buffer.getLong(tfdt.start + 12), samples)
        }

    @Test
    fun `is one file with both tracks`() {
        assertEquals(joined.size, all.size.toLong())
        val top = boxes()
        assertEquals(listOf("ftyp", "moov", "sidx", "moof", "mdat"), top.take(5).map { it.type })
        val moov = top[1]
        assertEquals(listOf("mvhd", "trak", "trak", "mvex"), boxes(moov.start + 8, moov.end).map { it.type })
        // The length, in the movie's own timescale of 1000: 22 s.
        assertEquals(22_000, buffer.getInt(moov.start + 8 + 24))
    }

    @Test
    fun `has every sample once, in order, at its own time`() {
        for ((track, count) in listOf(1 to 220, 2 to 230)) {
            val own = fragments().filter { it.track == track }
            assertEquals((0 until count).toList(), own.flatMap { f -> f.samples.map { it.first } })
            own.forEach { assertEquals(it.samples.first().first * 10L, it.time) }
        }
        val keyFrames = fragments().filter { it.track == 1 }.flatMap { it.samples }.filter { it.second == 0x2000000 }
        assertEquals(listOf(0, 50, 100, 150, 200), keyFrames.map { it.first })
    }

    @Test
    fun `video and audio alternate in short pieces`() {
        val found = fragments()
        assertEquals(found.map { it.sequence }.sorted().distinct(), found.map { it.sequence })
        // Until the video ends, neither track gets more than a second ahead (half a piece each way).
        val time = longArrayOf(0, 0, 0)
        for (f in found.filter { it.time < 2150 }) {
            time[f.track] = f.time
            assertTrue("at ${f.time}", kotlin.math.abs(time[1] - time[2]) <= 100)
        }
        found.forEach { assertTrue(it.samples.size <= 6) }
    }

    @Test
    fun `the index and the seek table point at the key frames`() {
        val top = boxes()
        val sidx = top[2]
        assertEquals(5, buffer.getInt(sidx.start + 8 + 28))
        val videoAt = fragments().filter { it.track == 1 }.associate { it.time to it.start }
        val mfra = top.last()
        assertEquals("mfra", mfra.type)
        assertEquals(mfra.end - mfra.start, buffer.getInt(all.size - 4))
        var at = sidx.end
        for (i in 0 until 5) {
            assertEquals(videoAt[i * 500L], at)
            val entry = mfra.start + 16 + 16 + i * 19
            assertEquals(i * 500L, buffer.getLong(entry))
            assertEquals(at.toLong(), buffer.getLong(entry + 8))
            at += buffer.getInt(sidx.start + 8 + 32 + i * 12)
        }
        assertEquals(mfra.start, at)
    }

    @Test
    fun `any range is the same bytes as the whole file`() {
        for (start in all.indices step 997) {
            for (end in listOf(start, start + 1, start + 97, start + 20_000, all.size - 1)) {
                if (end >= all.size) continue
                assertArrayEquals(all.copyOfRange(start, end + 1), read(start.toLong(), end.toLong()))
            }
        }
    }
}
