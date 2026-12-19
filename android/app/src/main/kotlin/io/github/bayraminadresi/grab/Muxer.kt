package io.github.bayraminadresi.grab

import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.util.Log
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
        /** 0 = not H.264/H.265, 1 = H.264, 2 = H.265. */
        var nal = 0
        var done = false
    }

    /** Returns null when it worked, otherwise a short reason. */
    fun mux(video: String, audio: String?, out: String): String? {
        // Android's MP4 writer can abort the app from its own thread. If the
        // last try ended that way, do not try again (the app would crash on
        // every start): leave the pieces as they are.
        // A kill (swiped away, low memory) also leaves the mark, so give it
        // one more try; a real crash happens again, the third start skips it.
        val mark = File("$video.muxing")
        val tries = try { mark.readText().trim().toInt() } catch (_: Exception) { 0 }
        if (tries >= 2) {
            mark.delete()
            File(out).delete()
            return "error:crashed"
        }
        try { mark.writeText("${tries + 1}") } catch (_: Exception) {}
        try {
            return muxOnce(video, audio, out)
        } finally {
            mark.delete()
        }
    }

    /** TS gives H.264 SPS and PPS together in csd-0; MP4 wants them apart. */
    private fun splitAvcCsd(format: MediaFormat) {
        val csd = format.getByteBuffer("csd-0") ?: return
        val b = ByteArray(csd.remaining())
        csd.duplicate().get(b)
        var sps: ByteArray? = null
        var pps: ByteArray? = null
        for ((s, e) in nalUnits(b)) {
            if (e <= s) continue
            when (b[s].toInt() and 0x1f) {
                7 -> if (sps == null) sps = b.copyOfRange(s, e)
                8 -> if (pps == null) pps = b.copyOfRange(s, e)
            }
        }
        if (sps == null || pps == null) return
        val code = byteArrayOf(0, 0, 0, 1)
        format.setByteBuffer("csd-0", ByteBuffer.wrap(code + sps))
        format.setByteBuffer("csd-1", ByteBuffer.wrap(code + pps))
    }

    private fun muxOnce(video: String, audio: String?, out: String): String? {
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
                val mime = format.getString(MediaFormat.KEY_MIME) ?: "?"
                Log.i("GrabMuxer", "track $format")
                // MPEG-TS often gives H.264/H.265 without its parameter sets.
                // The MP4 writer needs them up front: without them Android's
                // writer aborts the whole app at stop() instead of failing.
                val avc = mime == MediaFormat.MIMETYPE_VIDEO_AVC
                if (avc && !format.containsKey("csd-1") && format.containsKey("csd-0")) splitAvcCsd(format)
                if (mime.startsWith("video/") && (!format.containsKey("csd-0") || (avc && !format.containsKey("csd-1")))) {
                    // Look with an extractor of its own: seeking back in TS is not exact.
                    val scan = MediaExtractor().also { extractors += it; it.setDataSource(video) }
                    scan.selectTrack(input.track)
                    if (!addParameterSets(scan, format, mime)) return "codec:$mime"
                }
                input.nal = when (mime) {
                    MediaFormat.MIMETYPE_VIDEO_AVC -> 1
                    MediaFormat.MIMETYPE_VIDEO_HEVC -> 2
                    else -> 0
                }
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
                var data = buffer
                var length = size
                if (next.nal != 0) {
                    // The MP4 writer counts every start code as 4 bytes; TS
                    // uses 3-byte ones too, which makes it write -1 bytes and
                    // abort. Rewrite the picture with 4-byte start codes.
                    val fixed = fourByteStartCodes(buffer, size, next.nal == 2)
                    if (fixed != null) {
                        data = ByteBuffer.wrap(fixed)
                        length = fixed.size
                    }
                }
                if (length <= 0) {
                    if (!ex.advance()) next.done = true else next.time = ex.sampleTime
                    continue
                }
                info.offset = 0
                info.size = length
                info.presentationTimeUs = (next.time - start).coerceAtLeast(0)
                info.flags = if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                    MediaCodec.BUFFER_FLAG_KEY_FRAME
                } else {
                    0
                }
                m.writeSampleData(next.outTrack, data, info)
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

    /**
     * Finds SPS/PPS (and VPS for H.265) in the first pictures' start-code
     * NAL units and puts them in the format as csd-0 / csd-1.
     */
    private fun addParameterSets(ex: MediaExtractor, format: MediaFormat, mime: String): Boolean {
        val hevc = mime == MediaFormat.MIMETYPE_VIDEO_HEVC
        if (!hevc && mime != MediaFormat.MIMETYPE_VIDEO_AVC) return true
        val found = HashMap<Int, ByteArray>()
        val wanted = if (hevc) listOf(32, 33, 34) else listOf(7, 8)
        var buffer = ByteBuffer.allocate(1 shl 20)
        var n = 0
        while (n++ < 600 && !wanted.all { found.containsKey(it) }) {
            val need = ex.sampleSize
            if (need < 0) break
            if (need > buffer.capacity()) buffer = ByteBuffer.allocate(need.toInt() + 1024)
            buffer.clear()
            val size = ex.readSampleData(buffer, 0)
            if (size <= 0) break
            val b = ByteArray(size)
            buffer.position(0)
            buffer.get(b, 0, size)
            for ((start, end) in nalUnits(b)) {
                if (end - start < 2) continue
                val type = if (hevc) (b[start].toInt() shr 1) and 0x3f else b[start].toInt() and 0x1f
                if (type in wanted && !found.containsKey(type)) found[type] = b.copyOfRange(start, end)
            }
            if (!ex.advance()) break
        }
        if (!wanted.all { found.containsKey(it) }) return false
        val code = byteArrayOf(0, 0, 0, 1)
        if (hevc) {
            format.setByteBuffer("csd-0", ByteBuffer.wrap(wanted.fold(ByteArray(0)) { acc, t -> acc + code + found[t]!! }))
        } else {
            format.setByteBuffer("csd-0", ByteBuffer.wrap(code + found[7]!!))
            format.setByteBuffer("csd-1", ByteBuffer.wrap(code + found[8]!!))
        }
        return true
    }

    /**
     * The same picture with 00 00 00 01 before each NAL unit, leaving out
     * empty units and access-unit delimiters. Null if it has no start codes
     * (then it is already length-prefixed and is written as it is).
     */
    private fun fourByteStartCodes(buffer: ByteBuffer, size: Int, hevc: Boolean): ByteArray? {
        if (size < 4) return null
        val b = ByteArray(size)
        buffer.position(0)
        buffer.get(b, 0, size)
        val annexB = b[0].toInt() == 0 && b[1].toInt() == 0 &&
            (b[2].toInt() == 1 || (b[2].toInt() == 0 && b[3].toInt() == 1))
        if (!annexB) return null
        val out = java.io.ByteArrayOutputStream(size + 64)
        for ((s, e) in nalUnits(b)) {
            if (e <= s) continue
            val type = if (hevc) (b[s].toInt() shr 1) and 0x3f else b[s].toInt() and 0x1f
            if (type == (if (hevc) 35 else 9)) continue
            out.write(0); out.write(0); out.write(0); out.write(1)
            out.write(b, s, e - s)
        }
        return out.toByteArray()
    }

    /** Start and end of each NAL unit after 00 00 01 start codes. */
    private fun nalUnits(b: ByteArray): List<Pair<Int, Int>> {
        val starts = mutableListOf<Int>()
        var i = 0
        while (i + 2 < b.size) {
            if (b[i].toInt() == 0 && b[i + 1].toInt() == 0 && b[i + 2].toInt() == 1) {
                starts += i + 3
                i += 3
            } else {
                i++
            }
        }
        return starts.mapIndexed { k, s ->
            var e = if (k + 1 < starts.size) starts[k + 1] - 3 else b.size
            while (e > s && b[e - 1].toInt() == 0) e-- // the extra 0 of 4-byte start codes
            s to e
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
