package online.xournal.mobile

import android.media.AudioFormat
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.SystemClock
import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.max
import kotlin.math.min

/** Bounded off-main-thread AAC cleanup. The durable original is never replaced. */
object AudioSegmentCleaner {
    data class Result(val bytes: ByteArray, val applied: Boolean)
    private const val MAX_PCM_BYTES = 4 * 1024 * 1024
    private const val TIMEOUT_US = 10000L
    private const val WHOLE_FILE_LIMIT_US = 90_000_000L
    private const val MAX_RECORDING_US = (120 * 60 * 1000 + 5000) * 1000L
    private data class Pcm(val samples: ShortArray, val rate: Int, val durationUs: Long)

    fun clean(source: File, cache: File, noise: Boolean, taps: Boolean, times: IntArray): Result {
        if (!noise && (!taps || times.isEmpty())) return Result(source.readBytes(), true)
        val probed = probeAudio(source)
        if (probed == null || probed.second !in 1..MAX_RECORDING_US)
            return Result(source.readBytes(), false)
        // The budget grows with duration (~10x realtime, clamped to 10..60 s) so
        // long recordings get proportionally more time than the old fixed 10 s.
        val deadline = SystemClock.elapsedRealtime() + max(10000L, min(60000L, probed.second / 10000))
        var temporary: File? = null
        return try {
            if (probed.second <= WHOLE_FILE_LIMIT_US) {
                // Short recordings: decode whole-file PCM, filter, re-encode.
                val pcm = decode(source, deadline)
                val filtered = AudioCleanupFilter.process(pcm.samples, pcm.rate, times, noise, taps)
                if (pcm.samples.contentEquals(filtered)) return Result(source.readBytes(), true)
                checkTime(deadline)
                temporary = File.createTempFile("osi-audio-clean-", ".m4a", cache)
                encode(filtered, pcm.rate, temporary, deadline)
                verify(temporary, pcm.durationUs)
                check(temporary.length() in 1..(48L * 1024 * 1024))
                Result(temporary.readBytes(), true)
            } else {
                // Long recordings: stream decode -> chunked filter -> single encode,
                // so memory stays bounded and one continuous recording is cleaned.
                temporary = File.createTempFile("osi-audio-clean-", ".m4a", cache)
                transcode(source, noise, taps, times, probed.first, probed.second, temporary, deadline)
                verify(temporary, probed.second)
                check(temporary.length() in 1..(48L * 1024 * 1024))
                Result(temporary.readBytes(), true)
            }
        } catch (_: Exception) {
            Result(source.readBytes(), false)
        } finally { temporary?.delete() }
    }

    private fun probeAudio(source: File): Pair<Int, Long>? {
        return try {
            val extractor = MediaExtractor()
            try {
                extractor.setDataSource(source.path)
                val track = (0 until extractor.trackCount).firstOrNull {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
                } ?: return null
                val format = extractor.getTrackFormat(track)
                if (format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) != 1) return null
                Pair(format.getInteger(MediaFormat.KEY_SAMPLE_RATE), format.getLong(MediaFormat.KEY_DURATION))
            } finally { extractor.release() }
        } catch (_: Exception) { null }
    }

    private fun checkTime(deadline: Long) {
        check(SystemClock.elapsedRealtime() <= deadline) { "Audio processing deadline" }
    }

    private fun verify(file: File, durationUs: Long) {
        val verifier = MediaExtractor()
        try {
            verifier.setDataSource(file.path)
            check(verifier.trackCount == 1)
            val format = verifier.getTrackFormat(0)
            check(format.getString(MediaFormat.KEY_MIME) == "audio/mp4a-latm")
            // No trim/time stretching: only normal AAC packet padding may differ.
            check(abs(format.getLong(MediaFormat.KEY_DURATION) - durationUs) <= 150000)
        } finally { verifier.release() }
    }

    /**
     * Streaming transcode for recordings longer than the whole-file PCM budget:
     * decode chunk by chunk, run [AudioCleanupStream] across chunk boundaries and
     * re-encode through a single AAC encoder/muxer with absolute sample PTS.
     */
    private fun transcode(source: File, noise: Boolean, taps: Boolean, times: IntArray,
                          expectedRate: Int, durationUs: Long, target: File, deadline: Long) {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        var encoder: MediaCodec? = null
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        var track = -1
        try {
            extractor.setDataSource(source.path)
            val trackIndex = (0 until extractor.trackCount).first {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            }
            extractor.selectTrack(trackIndex)
            val format = extractor.getTrackFormat(trackIndex)
            check(format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == 1)
            val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            check(rate == expectedRate)
            check(durationUs in 1..MAX_RECORDING_US)
            val dec = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
            decoder = dec
            format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            dec.configure(format, null, null, 0); dec.start()

            val enc = MediaCodec.createEncoderByType("audio/mp4a-latm")
            encoder = enc
            val encFormat = MediaFormat.createAudioFormat("audio/mp4a-latm", rate, 1)
            encFormat.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            encFormat.setInteger(MediaFormat.KEY_BIT_RATE, 48000)
            enc.configure(encFormat, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE); enc.start()
            val mux = MediaMuxer(target.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = mux

            val stream = AudioCleanupStream(rate, times, noise, taps)
            val info = MediaCodec.BufferInfo()
            var decInEnded = false; var decOutEnded = false
            var encEosQueued = false; var encOutEnded = false
            var position = 0L
            val pending = ArrayDeque<ShortArray>()
            while (!encOutEnded) {
                checkTime(deadline)
                if (!decInEnded) {
                    val i = dec.dequeueInputBuffer(TIMEOUT_US)
                    if (i >= 0) {
                        val buffer = requireNotNull(dec.getInputBuffer(i)); buffer.clear()
                        val count = extractor.readSampleData(buffer, 0)
                        if (count < 0) {
                            decInEnded = true
                            dec.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        } else {
                            dec.queueInputBuffer(i, 0, count, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                if (!decOutEnded) {
                    val o = dec.dequeueOutputBuffer(info, TIMEOUT_US)
                    if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        val decodedFormat = dec.outputFormat
                        check(decodedFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == 1)
                        check(decodedFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE) == rate)
                    } else if (o >= 0) {
                        try {
                            if (info.size > 0) {
                                val buffer = requireNotNull(dec.getOutputBuffer(o))
                                buffer.position(info.offset); buffer.limit(info.offset + info.size)
                                val raw = ByteArray(info.size); buffer.get(raw)
                                val shorts = ShortArray(raw.size / 2)
                                ByteBuffer.wrap(raw).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(shorts)
                                val cleaned = stream.feed(shorts)
                                if (cleaned.isNotEmpty()) pending.addLast(cleaned)
                            }
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) {
                                decOutEnded = true
                                val tail = stream.finish()
                                if (tail.isNotEmpty()) pending.addLast(tail)
                            }
                        } finally { dec.releaseOutputBuffer(o, false) }
                    }
                }
                if (!encEosQueued) {
                    while (pending.isNotEmpty()) {
                        val i = enc.dequeueInputBuffer(0)
                        if (i < 0) break
                        val buffer = requireNotNull(enc.getInputBuffer(i)); buffer.clear()
                        val chunk = pending.first()
                        val count = min(chunk.size, buffer.remaining() / 2)
                        val timestamp = position * 1000000 / rate
                        buffer.order(ByteOrder.LITTLE_ENDIAN)
                        for (k in 0 until count) buffer.putShort(chunk[k])
                        position += count
                        enc.queueInputBuffer(i, 0, count * 2, timestamp, 0)
                        if (count == chunk.size) pending.removeFirst()
                        else pending[0] = chunk.copyOfRange(count, chunk.size)
                    }
                    if (decOutEnded && pending.isEmpty()) {
                        val i = enc.dequeueInputBuffer(TIMEOUT_US)
                        if (i >= 0) {
                            enc.queueInputBuffer(i, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                            encEosQueued = true
                        }
                    }
                }
                while (true) {
                    checkTime(deadline)
                    val o = enc.dequeueOutputBuffer(info, TIMEOUT_US)
                    if (o == MediaCodec.INFO_TRY_AGAIN_LATER) break
                    if (o == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                        check(!muxerStarted)
                        track = mux.addTrack(enc.outputFormat); mux.start(); muxerStarted = true
                    } else if (o >= 0) {
                        try {
                            if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                                check(muxerStarted)
                                val buffer = requireNotNull(enc.getOutputBuffer(o))
                                buffer.position(info.offset); buffer.limit(info.offset + info.size)
                                mux.writeSampleData(track, buffer, info)
                            }
                            if (info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0) encOutEnded = true
                        } finally { enc.releaseOutputBuffer(o, false) }
                    }
                    if (encOutEnded) break
                }
            }
            check(muxerStarted)
        } finally {
            if (muxerStarted) try { muxer?.stop() } catch (_: Exception) {}
            muxer?.release()
            try { encoder?.stop() } catch (_: Exception) {}
            encoder?.release()
            try { decoder?.stop() } catch (_: Exception) {}
            decoder?.release()
            extractor.release()
        }
    }

    private fun decode(source: File, deadline: Long): Pcm {
        val extractor = MediaExtractor()
        var decoder: MediaCodec? = null
        try {
            extractor.setDataSource(source.path)
            val track = (0 until extractor.trackCount).first {
                extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith("audio/") == true
            }
            extractor.selectTrack(track)
            val format = extractor.getTrackFormat(track)
            check(format.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == 1)
            val duration = format.getLong(MediaFormat.KEY_DURATION)
            check(duration in 1..90000000)
            var rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            val codec = MediaCodec.createDecoderByType(requireNotNull(format.getString(MediaFormat.KEY_MIME)))
            decoder = codec
            format.setInteger(MediaFormat.KEY_PCM_ENCODING, AudioFormat.ENCODING_PCM_16BIT)
            codec.configure(format, null, null, 0); codec.start()
            val output = ByteArrayOutputStream()
            val info = MediaCodec.BufferInfo()
            var inputEnded = false; var outputEnded = false
            while (!outputEnded) {
                checkTime(deadline)
                if (!inputEnded) {
                    val index = codec.dequeueInputBuffer(TIMEOUT_US)
                    if (index >= 0) {
                        val buffer = requireNotNull(codec.getInputBuffer(index)); buffer.clear()
                        val count = extractor.readSampleData(buffer, 0)
                        if (count < 0) {
                            inputEnded = true
                            codec.queueInputBuffer(index, 0, 0, 0, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
                        } else {
                            codec.queueInputBuffer(index, 0, count, extractor.sampleTime, 0)
                            extractor.advance()
                        }
                    }
                }
                val index = codec.dequeueOutputBuffer(info, TIMEOUT_US)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    val decodedFormat = codec.outputFormat
                    check(decodedFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT) == 1)
                    rate = decodedFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                    if (decodedFormat.containsKey(MediaFormat.KEY_PCM_ENCODING))
                        check(decodedFormat.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_16BIT)
                } else if (index >= 0) {
                    try {
                        if (info.size > 0) {
                            check(output.size() + info.size <= MAX_PCM_BYTES)
                            val buffer = requireNotNull(codec.getOutputBuffer(index))
                            buffer.position(info.offset); buffer.limit(info.offset + info.size)
                            val chunk = ByteArray(info.size); buffer.get(chunk); output.write(chunk)
                        }
                        outputEnded = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    } finally { codec.releaseOutputBuffer(index, false) }
                }
            }
            val bytes = output.toByteArray(); check(bytes.isNotEmpty() && bytes.size % 2 == 0)
            val samples = ShortArray(bytes.size / 2)
            ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asShortBuffer().get(samples)
            return Pcm(samples, rate, duration)
        } finally {
            try { decoder?.stop() } catch (_: Exception) {}
            decoder?.release(); extractor.release()
        }
    }

    private fun encode(samples: ShortArray, rate: Int, target: File, deadline: Long) {
        val codec = MediaCodec.createEncoderByType("audio/mp4a-latm")
        var muxer: MediaMuxer? = null
        var muxerStarted = false
        try {
            val format = MediaFormat.createAudioFormat("audio/mp4a-latm", rate, 1)
            format.setInteger(MediaFormat.KEY_AAC_PROFILE, MediaCodecInfo.CodecProfileLevel.AACObjectLC)
            format.setInteger(MediaFormat.KEY_BIT_RATE, 48000)
            codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE); codec.start()
            val writer = MediaMuxer(target.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = writer
            var track = -1; var position = 0; var inputEnded = false; var outputEnded = false
            val info = MediaCodec.BufferInfo()
            while (!outputEnded) {
                checkTime(deadline)
                if (!inputEnded) {
                    val index = codec.dequeueInputBuffer(TIMEOUT_US)
                    if (index >= 0) {
                        val buffer = requireNotNull(codec.getInputBuffer(index)); buffer.clear()
                        val count = min(samples.size - position, buffer.remaining() / 2)
                        val timestamp = position.toLong() * 1000000 / rate
                        buffer.order(ByteOrder.LITTLE_ENDIAN)
                        for (i in position until position + count) buffer.putShort(samples[i])
                        position += count
                        inputEnded = position == samples.size
                        codec.queueInputBuffer(index, 0, count * 2, timestamp,
                            if (inputEnded) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0)
                    }
                }
                val index = codec.dequeueOutputBuffer(info, TIMEOUT_US)
                if (index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED) {
                    check(!muxerStarted)
                    track = writer.addTrack(codec.outputFormat); writer.start(); muxerStarted = true
                } else if (index >= 0) {
                    try {
                        if (info.size > 0 && info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG == 0) {
                            check(muxerStarted)
                            val buffer = requireNotNull(codec.getOutputBuffer(index))
                            buffer.position(info.offset); buffer.limit(info.offset + info.size)
                            // Preserve the encoder's PTS (including priming),
                            // rather than rebasing/clamping each AAC packet.
                            writer.writeSampleData(track, buffer, info)
                        }
                        outputEnded = info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM != 0
                    } finally { codec.releaseOutputBuffer(index, false) }
                }
            }
            check(muxerStarted); writer.stop(); muxerStarted = false
        } finally {
            if (muxerStarted) try { muxer?.stop() } catch (_: Exception) {}
            muxer?.release()
            try { codec.stop() } catch (_: Exception) {}
            codec.release()
        }
    }
}
