package online.xournal.mobile

import kotlin.math.*

private fun roundShort(value: Double): Short =
    value.roundToInt().coerceIn(-32768, 32767).toShort()

/**
 * Stateful, chunked equivalent of [AudioCleanupFilter.process] for long recordings.
 * The same tap repair, 70 Hz high-pass and soft noise gate run across chunk
 * boundaries with carried state, so memory stays bounded by the chunk size
 * instead of the whole recording.
 *
 * The gate's noise floor is estimated from the first [warmupFrames] frames
 * (60 s at the default frame size). [AudioCleanupFilter.process] uses every
 * frame, so for inputs shorter than the warmup the two produce identical output.
 */
class AudioCleanupStream(
    sampleRate: Int,
    tapTimesMs: IntArray,
    private val reduceNoise: Boolean,
    private val reduceTaps: Boolean,
    warmupFrames: Int = 3000,
) {
    init { require(sampleRate in 8000..96000) }
    private val rate = sampleRate

    // Tap-stage constants, identical to AudioCleanupFilter.removeImpulses.
    private val halfRepair = max(2, rate * 3 / 1000)
    private val prePad = rate * 30 / 1000
    private val postPad = rate * 65 / 1000
    private val radius = rate * 70 / 1000
    // Samples needed past a tap center before the repair is fully decidable.
    private val lookahead = postPad + radius
    // Left context kept between chunks so later taps can still be repaired.
    private val carryLen = prePad + radius + 1
    private val tapCenters = tapTimesMs.filter { it >= 0 }.distinct().sorted()
        .map { (it.toLong() * rate / 1000).coerceAtMost(Int.MAX_VALUE.toLong()).toInt() }
    private var nextTap = 0
    private var repairedUntil = -1L
    var modified = false; private set

    // Carried buffers; carryBase is the absolute sample index of element 0.
    private var carryBase = 0L
    private var carryIn = DoubleArray(0)  // raw input
    private var carryOut = DoubleArray(0) // tap-repaired

    private val noise = if (reduceNoise) NoiseStage(rate, warmupFrames) else null
    private var finished = false

    fun feed(chunk: ShortArray): ShortArray {
        check(!finished) { "AudioCleanupStream already finished" }
        if (chunk.isEmpty()) return ShortArray(0)
        if (!reduceNoise && !reduceTaps) return chunk.copyOf()
        val base = carryBase
        val size = carryIn.size + chunk.size
        val input = DoubleArray(size)
        for (i in carryIn.indices) input[i] = carryIn[i]
        for (i in chunk.indices) input[i + carryIn.size] = chunk[i].toDouble()
        val output = input.copyOf()
        val end = base + size
        if (reduceTaps) {
            while (nextTap < tapCenters.size &&
                end >= tapCenters[nextTap].toLong() + lookahead + 1) {
                processTap(tapCenters[nextTap].toLong(), base, input, output, end)
                nextTap++
            }
        }
        // Samples below the next tap's reach are final; later taps only read
        // input at/above center-prePad-1 and write output at/above
        // center-prePad-halfRepair, both >= futureLimit.
        val futureLimit = if (reduceTaps && nextTap < tapCenters.size)
            tapCenters[nextTap].toLong() - prePad - radius else Long.MAX_VALUE
        val emitUntil = max(base, min(end, futureLimit))
        val emitCount = (emitUntil - base).toInt()
        val result = if (emitCount > 0) {
            if (noise != null) noise.feed(output, emitCount) else toShorts(output, emitCount)
        } else ShortArray(0)
        if (noise != null && noise.changed) modified = true
        val carryStart = (emitUntil - base).toInt()
        carryBase = emitUntil
        carryIn = input.copyOfRange(carryStart, size)
        carryOut = output.copyOfRange(carryStart, size)
        return result
    }

    fun finish(): ShortArray {
        check(!finished) { "AudioCleanupStream already finished" }
        finished = true
        if (!reduceNoise && !reduceTaps) return ShortArray(0)
        val base = carryBase
        val size = carryIn.size
        val total = base + size
        val input = carryIn
        val output = carryOut
        if (reduceTaps) {
            while (nextTap < tapCenters.size) {
                processTap(tapCenters[nextTap].toLong(), base, input, output, total)
                nextTap++
            }
        }
        val result = if (size > 0) {
            if (noise != null) noise.feed(output, size) + noise.finish(total)
            else toShorts(output, size)
        } else {
            if (noise != null) noise.finish(total) else ShortArray(0)
        }
        if (noise != null && noise.changed) modified = true
        return result
    }

    private fun toShorts(values: DoubleArray, count: Int): ShortArray =
        ShortArray(count) { roundShort(values[it]) }

    /** Mirrors AudioCleanupFilter.removeImpulses with absolute sample indices. */
    private fun processTap(center: Long, base: Long, input: DoubleArray, output: DoubleArray, total: Long) {
        val loAbs = max(1L, center - prePad)
        val hiAbs = min(total - 2, center + postPad)
        if (loAbs >= hiAbs) return
        val lo = (loAbs - base).toInt()
        val hi = (hiAbs - base).toInt()
        var peak = lo
        for (i in lo..hi)
            if (abs(input[i] - input[i - 1]) > abs(input[peak] - input[peak - 1])) peak = i
        val peakAbs = peak + base
        if (peakAbs <= repairedUntil) return
        var energy = 0.0; var count = 0
        val rLo = max(1L, peakAbs - radius)
        val rHi = min(total - 1, peakAbs + radius)
        for (i in rLo..rHi) {
            if (abs(i - peakAbs) < halfRepair * 3) continue
            val delta = input[(i - base).toInt()] - input[(i - 1 - base).toInt()]
            energy += delta * delta; count++
        }
        val baseline = sqrt(energy / max(1, count))
        val impulse = abs(input[peak] - input[peak - 1])
        if (impulse < max(1200.0, baseline * 8)) return
        val leftAbs = max(0L, peakAbs - halfRepair)
        val rightAbs = min(total - 1, peakAbs + halfRepair)
        val a = input[(leftAbs - base).toInt()]
        val b = input[(rightAbs - base).toInt()]
        for (i in leftAbs..rightAbs) {
            val t = (i - leftAbs).toDouble() / max(1L, rightAbs - leftAbs)
            val blend = .88 * sin(PI * t).pow(2)
            output[(i - base).toInt()] =
                input[(i - base).toInt()] * (1 - blend) + (a + (b - a) * t) * blend
        }
        repairedUntil = rightAbs
        modified = true
    }

    /**
     * 70 Hz Butterworth high-pass plus the soft noise gate, with all state
     * carried across chunks. Emits a sample only after its frame is complete,
     * and holds the first [warmupFrames] frames until the floor is known.
     */
    private class NoiseStage(private val rate: Int, private val warmupFrames: Int) {
        private val frame = max(1, rate / 50)
        private val rise = 1 - exp(-1.0 / (rate * .003))
        private val fall = 1 - exp(-1.0 / (rate * .04))
        private var gain = 1.0
        private var floor = 0.0
        private var floorKnown = false
        private val warmupLevels = ArrayList<Double>(warmupFrames + 1)

        // High-pass state.
        private val w = 2 * PI * 70 / rate
        private val c = cos(w)
        private val alpha = sin(w) / sqrt(2.0)
        private val a0 = 1 + alpha
        private val b0 = (1 + c) / (2 * a0)
        private val b1 = -(1 + c) / a0
        private val a1 = -2 * c / a0
        private val a2 = (1 - alpha) / a0
        private var x1 = 0.0; private var x2 = 0.0; private var y1 = 0.0; private var y2 = 0.0

        // Buffered high-passed samples; hpBase is the absolute index of hpBuf[0]
        // and stays frame-aligned while frames are drained. inBuf keeps the
        // pre-filter input parallel to hpBuf so changes stay detectable.
        var changed = false; private set
        private var hpBuf = DoubleArray(4096)
        private var inBuf = DoubleArray(4096)
        private var hpCount = 0
        private var hpBase = 0L
        // Stats of completed frames still buffered; stats[j] is frame hpBase/frame + j.
        private val frameLevels = ArrayList<Double>()
        private val frameCrossings = ArrayList<Double>()
        // Current incomplete frame accumulators.
        private var curFrame = 0L
        private var curSum = 0.0; private var curZeroes = 0; private var curCount = 0
        private var prevPositive = false

        private var outBuf = DoubleArray(4096)
        private var outCount = 0

        fun feed(samples: DoubleArray, count: Int): ShortArray {
            for (k in 0 until count) {
                val i = hpBase + hpCount
                val x = samples[k]
                val y = b0 * x + b1 * x1 + b0 * x2 - a1 * y1 - a2 * y2
                x2 = x1; x1 = x; y2 = y1; y1 = y
                appendHp(i, x, y)
            }
            return drainReady(-1)
        }

        fun finish(total: Long): ShortArray {
            if (curCount > 0) completeFrame(total)
            if (!floorKnown) computeFloor()
            return drainReady(total)
        }

        private fun appendHp(i: Long, x: Double, h: Double) {
            val f = i / frame
            if (f != curFrame) {
                completeFrame(i)
                curFrame = f
                curSum = 0.0; curZeroes = 0; curCount = 0
            }
            curSum += h * h
            val positive = h >= 0
            if (curCount > 0 && positive != prevPositive) curZeroes++
            prevPositive = positive
            curCount++
            if (hpCount == hpBuf.size) {
                hpBuf = hpBuf.copyOf(hpBuf.size * 2)
                inBuf = inBuf.copyOf(inBuf.size * 2)
            }
            hpBuf[hpCount] = h
            inBuf[hpCount] = x
            hpCount++
        }

        private fun completeFrame(hi: Long) {
            val level = sqrt(curSum / max(1, curCount))
            val crossings = curZeroes.toDouble() / max(1, curCount)
            frameLevels.add(level); frameCrossings.add(crossings)
            if (warmupLevels.size < warmupFrames) warmupLevels.add(level)
            if (!floorKnown && warmupLevels.size >= warmupFrames) computeFloor()
        }

        private fun computeFloor() {
            floor = if (warmupLevels.isEmpty()) 0.0
            else warmupLevels.toDoubleArray().apply { sort() }.let { it[it.size / 10] }
            floorKnown = true
        }

        /** Emits every buffered frame that is complete (or the final partial one). */
        private fun drainReady(total: Long): ShortArray {
            if (floorKnown) {
                while (frameLevels.isNotEmpty()) {
                    val f = hpBase / frame
                    val frameEnd = f * frame
                    val hi = min((f + 1) * frame, if (total >= 0) total else Long.MAX_VALUE)
                    if (hi > hpBase + hpCount) break // samples not buffered yet
                    val level = frameLevels[0]; val crossings = frameCrossings[0]
                    for (i in frameEnd until hi) {
                        val idx = (i - hpBase).toInt()
                        val h = hpBuf[idx]
                        val quietNoise = floor < 650 && level <= floor * 1.5 && crossings > .24
                        val target = if (quietNoise) .5 else 1.0
                        val smoothing = if (target > gain) rise else fall
                        gain += (target - gain) * smoothing
                        val v = h * gain
                        if (!changed && roundShort(v) != roundShort(inBuf[idx])) changed = true
                        if (outCount == outBuf.size) outBuf = outBuf.copyOf(outBuf.size * 2)
                        outBuf[outCount++] = v
                    }
                    val drained = (hi - frameEnd).toInt()
                    hpBuf.copyInto(hpBuf, 0, drained, hpCount)
                    inBuf.copyInto(inBuf, 0, drained, hpCount)
                    hpCount -= drained
                    hpBase = hi
                    frameLevels.removeAt(0); frameCrossings.removeAt(0)
                }
            }
            val result = ShortArray(outCount) {
                outBuf[it].roundToInt().coerceIn(-32768, 32767).toShort()
            }
            outCount = 0
            return result
        }
    }
}
