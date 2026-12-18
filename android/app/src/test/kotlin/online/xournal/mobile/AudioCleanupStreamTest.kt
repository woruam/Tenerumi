package online.xournal.mobile

import org.junit.Assert.*
import org.junit.Test
import kotlin.math.*
import java.util.Random

class AudioCleanupStreamTest {
    private val rate = 22050

    private fun signal(seconds: Double, seed: Long, withImpulses: Boolean): ShortArray {
        val random = Random(seed)
        val n = (seconds * rate).toInt()
        return ShortArray(n) {
            (random.nextGaussian() * 300 + 3000 * sin(2 * PI * 220 * it / rate))
                .toInt().coerceIn(-32768, 32767).toShort()
        }.also { data ->
            if (withImpulses) for (t in listOf(500, 3000, 8000, 8950)) {
                val at = t * rate / 1000
                if (at in data.indices) data[at] = 28000
            }
        }
    }

    private fun runStream(data: ShortArray, chunkSizes: List<Int>, noise: Boolean, taps: Boolean, tapTimes: IntArray): ShortArray {
        val stream = AudioCleanupStream(rate, tapTimes, noise, taps)
        val parts = ArrayList<ShortArray>()
        var total = 0
        var pos = 0; var c = 0
        while (pos < data.size) {
            val size = min(chunkSizes[c % chunkSizes.size], data.size - pos)
            val cleaned = stream.feed(data.copyOfRange(pos, pos + size))
            parts.add(cleaned); total += cleaned.size
            pos += size; c++
        }
        val tail = stream.finish()
        parts.add(tail); total += tail.size
        val result = ShortArray(total)
        var off = 0
        for (p in parts) { p.copyInto(result, off); off += p.size }
        return result
    }

    @Test fun matchesWholeArrayFilterForShortInputsAcrossChunkings() {
        val tapTimes = intArrayOf(500, 3000, 8000, 8950, -5, Int.MAX_VALUE)
        for (noise in listOf(true, false)) for (taps in listOf(true, false)) {
            val data = signal(9.0, 42, withImpulses = true)
            val expected = AudioCleanupFilter.process(data, rate, tapTimes, noise, taps)
            for (chunks in listOf(listOf(1), listOf(7, 1000), listOf(44100), listOf(5000, 333, 65536))) {
                val actual = runStream(data, chunks, noise, taps, tapTimes)
                assertEquals("size noise=$noise taps=$taps chunks=$chunks", expected.size, actual.size)
                assertArrayEquals("noise=$noise taps=$taps chunks=$chunks", expected, actual)
            }
        }
    }

    @Test fun tinyAndEmptyInputsMatchWholeArrayFilter() {
        for (n in listOf(0, 1, 2, 100, 441, 442)) {
            val data = ShortArray(n) { (it * 977 % 30000).toShort() }
            for (noise in listOf(true, false)) {
                val tapTimes = intArrayOf(0, 1, 5)
                val expected = AudioCleanupFilter.process(data, rate, tapTimes, noise, true)
                val actual = runStream(data, listOf(3, 1000), noise, true, tapTimes)
                assertArrayEquals("n=$n noise=$noise", expected, actual)
            }
        }
    }

    @Test fun longInputBeyondWarmupKeepsLengthAndStaysStable() {
        val data = signal(75.0, 7, withImpulses = true) // longer than the 60 s floor warmup
        val tapTimes = intArrayOf(500, 40000, 74000)
        val actual = runStream(data, listOf(65536, 1000), noise = true, taps = true, tapTimes = tapTimes)
        assertEquals(data.size, actual.size)
        assertTrue(actual.any { it != 0.toShort() })
    }

    @Test fun disabledFiltersCopyEverySample() {
        val data = signal(0.5, 3, withImpulses = false)
        val stream = AudioCleanupStream(rate, intArrayOf(100), false, false)
        assertArrayEquals(data, stream.feed(data))
        assertEquals(0, stream.finish().size)
        assertFalse(stream.modified)
    }

    @Test fun reportsModificationOnlyWhenSamplesChange() {
        val silence = ShortArray(rate)
        val untouched = AudioCleanupStream(rate, intArrayOf(), false, false)
        untouched.feed(silence); untouched.finish()
        assertFalse(untouched.modified)
        val voice = signal(0.2, 9, withImpulses = false)
        val filtered = AudioCleanupStream(rate, intArrayOf(), true, false)
        filtered.feed(voice); filtered.finish()
        assertTrue(filtered.modified)
    }

    @Test fun finishIsIdempotentGuardedAndEmptyChunksAreIgnored() {
        val data = signal(0.1, 5, withImpulses = false)
        val stream = AudioCleanupStream(rate, intArrayOf(50), true, true)
        assertEquals(0, stream.feed(ShortArray(0)).size)
        val out = stream.feed(data) + stream.finish()
        assertEquals(data.size, out.size)
        try { stream.feed(data); fail("expected IllegalStateException") } catch (_: IllegalStateException) {}
        try { stream.finish(); fail("expected IllegalStateException") } catch (_: IllegalStateException) {}
    }
}
