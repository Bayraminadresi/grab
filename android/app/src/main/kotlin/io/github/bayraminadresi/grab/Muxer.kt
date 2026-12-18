package io.github.bayraminadresi.grab

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import java.io.File
import java.nio.ByteBuffer

/**
 * Copies the picture (and sound) of downloaded streams into one MP4 file
 * without converting them: MPEG-TS pieces → MP4, and a separate sound
 * track joined with the picture. Uses Android's own MediaExtractor and
 * MediaMuxer, so nothing is re-encoded and no extra library is needed.
 */
object Muxer {
    private class Input(val extractor: MediaExtractor, val track: Int, var outTrack: Int = -1) {
        var time = -1L
        var done = false
    }

    /** Returns null when it worked, otherwise a short reason. */
    fun mux(video: String, audio: String?, out: String): String? {
        val extractors = mutableListOf<MediaExtractor>()
        var muxer: MediaMuxer? = null
        val outFile = File(out)
        try {
            val inputs = mutableListOf<Input>()
            val v = MediaExtractor().also { extractors += it; it.setDataSource(video) }
            val vTrack = findTrack(v, "video/")
            if (vTrack >= 0) inputs += Input(v, vTrack)
            if (audio != null) {
                val a = MediaExtractor().also { extractors += it; it.setDataSource(audio) }
                val aTrack = findTrack(a, "audio/")
                if (aTrack >= 0) inputs += Input(a, aTrack)
            } else {
                // Sound inside the same file (an ordinary .ts).
                val inner = findTrack(v, "audio/")
                if (inner >= 0) {
                    val v2 = MediaExtractor().also { extractors += it; it.setDataSource(video) }
                    inputs += Input(v2, inner)
                }
            }
            if (inputs.isEmpty()) return "notracks"

            outFile.delete()
            val m = MediaMuxer(out, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = m
            for (input in inputs) {
                input.extractor.selectTrack(input.track)
                val format = input.extractor.getTrackFormat(input.track)
                input.outTrack = try {
                    m.addTrack(format)
                } catch (e: Exception) {
                    return "codec:" + (format.getString(MediaFormat.KEY_MIME) ?: "?")
                }
            }
            m.start()

            // Streams start at any time stamp; shift all tracks together so
            // picture and sound stay in step and the file starts at zero.
            var start = Long.MAX_VALUE
            for (input in inputs) {
                val t = input.extractor.sampleTime
                if (t >= 0 && t < start) start = t
            }
            if (start == Long.MAX_VALUE) start = 0

            var buffer = ByteBuffer.allocate(1 shl 20)
            val info = MediaCodec.BufferInfo()
            for (input in inputs) input.time = input.extractor.sampleTime
            while (true) {
                // Write the track that is furthest behind, so they interleave.
                var next: Input? = null
                for (input in inputs) {
                    if (input.done) continue
                    if (input.time < 0) { input.done = true; continue }
                    if (next == null || input.time < next.time) next = input
                }
                next ?: break
                val ex = next.extractor
                val need = ex.sampleSize
                if (need > buffer.capacity()) buffer = ByteBuffer.allocate(need.toInt() + 1024)
                buffer.clear()
                val size = ex.readSampleData(buffer, 0)
                if (size < 0) { next.done = true; continue }
                info.offset = 0
                info.size = size
                info.presentationTimeUs = (next.time - start).coerceAtLeast(0)
                info.flags = if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                    MediaCodec.BUFFER_FLAG_KEY_FRAME
                } else {
                    0
                }
                m.writeSampleData(next.outTrack, buffer, info)
                if (!ex.advance()) next.done = true else next.time = ex.sampleTime
            }
            m.stop()
            return null
        } catch (e: Exception) {
            outFile.delete()
            return "error:" + (e.message ?: e.javaClass.simpleName)
        } finally {
            try { muxer?.release() } catch (_: Exception) {}
            for (e in extractors) try { e.release() } catch (_: Exception) {}
        }
    }

    private fun findTrack(e: MediaExtractor, prefix: String): Int {
        for (i in 0 until e.trackCount) {
            val mime = e.getTrackFormat(i).getString(MediaFormat.KEY_MIME) ?: continue
            if (mime.startsWith(prefix)) return i
        }
        return -1
    }
}
