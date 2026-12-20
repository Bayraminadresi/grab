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
    /**
     * One output track, read from one file after another ("runs": the parts
     * of a stream between its discontinuities).
     */
    private class Track(val runs: List<String>, val prefix: String) {
        var run = 0
        var ex: MediaExtractor? = null
        var outTrack = -1
        /** 0 = not H.264/H.265, 1 = H.264, 2 = H.265. */
        var nal = 0
        /** Extractor time of the current sample, and what is added to it. */
        var raw = -1L
        var shift = 0L
        /** Latest output time written, and the usual gap between samples. */
        var last = -1L
        var step = 0L
        /** At the end of its run, waiting for the other tracks. */
        var waiting = false
        var done = false
        val time get() = raw + shift
        val end get() = if (last < 0) -1L else last + step

        /** Opens the current run; false when it has no such track. */
        fun open(): Boolean {
            close()
            val e = MediaExtractor()
            try {
                e.setDataSource(runs[run])
            } catch (x: Exception) {
                e.release()
                return false
            }
            val i = findTrack(e, prefix)
            if (i < 0) { e.release(); return false }
            e.selectTrack(i)
            ex = e
            raw = e.sampleTime
            return raw >= 0
        }

        fun close() {
            try { ex?.release() } catch (_: Exception) {}
            ex = null
        }
    }

    /**
     * [video] and [audio] are one path, or several separated by new lines
     * (the runs of the stream). Returns "ok:<microseconds written>" when it
     * worked, otherwise a short reason.
     */
    fun mux(video: String, audio: String?, out: String): String? {
        val videos = video.split('\n').filter { it.isNotEmpty() }
        val audios = audio?.split('\n')?.filter { it.isNotEmpty() }
        // Android's MP4 writer can abort the app from its own thread. If the
        // last try ended that way, do not try again (the app would crash on
        // every start): leave the pieces as they are.
        // A kill (swiped away, low memory) also leaves the mark, so give it
        // one more try; a real crash happens again, the third start skips it.
        val mark = File("${videos.first()}.muxing")
        val tries = try { mark.readText().trim().toInt() } catch (_: Exception) { 0 }
        if (tries >= 2) {
            mark.delete()
            File(out).delete()
            return "error:crashed"
        }
        try { mark.writeText("${tries + 1}") } catch (_: Exception) {}
        try {
            return muxOnce(videos, audios, out)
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

    /** A jump back of more than this, or forward of more than [JUMP_AHEAD], is a time stamp reset. */
    private const val JUMP_BACK = 1_000_000L
    private const val JUMP_AHEAD = 10_000_000L

    private fun muxOnce(videos: List<String>, audios: List<String>?, out: String): String? {
        val tracks = mutableListOf<Track>()
        val scans = mutableListOf<MediaExtractor>()
        var muxer: MediaMuxer? = null
        val outFile = File(out)
        try {
            Track(videos, "video/").let { if (it.open()) tracks += it else it.close() }
            if (audios != null) {
                Track(audios, "audio/").let { if (it.open()) tracks += it else it.close() }
            } else {
                // Sound inside the same files (an ordinary .ts).
                Track(videos, "audio/").let { if (it.open()) tracks += it else it.close() }
            }
            if (tracks.isEmpty()) return "notracks"

            outFile.delete()
            val m = MediaMuxer(out, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = m
            for (t in tracks) {
                val ex = t.ex!!
                val format = ex.getTrackFormat(findTrack(ex, t.prefix))
                val mime = format.getString(MediaFormat.KEY_MIME) ?: "?"
                Log.i("GrabMuxer", "track $format")
                // MPEG-TS often gives H.264/H.265 without its parameter sets.
                // The MP4 writer needs them up front: without them Android's
                // writer aborts the whole app at stop() instead of failing.
                val avc = mime == MediaFormat.MIMETYPE_VIDEO_AVC
                if (avc && !format.containsKey("csd-1") && format.containsKey("csd-0")) splitAvcCsd(format)
                if (mime.startsWith("video/") && (!format.containsKey("csd-0") || (avc && !format.containsKey("csd-1")))) {
                    // Look with an extractor of its own: seeking back in TS is not exact.
                    val scan = MediaExtractor().also { scans += it; it.setDataSource(t.runs[0]) }
                    scan.selectTrack(findTrack(scan, t.prefix))
                    if (!addParameterSets(scan, format, mime)) return "codec:$mime"
                }
                t.nal = when (mime) {
                    MediaFormat.MIMETYPE_VIDEO_AVC -> 1
                    MediaFormat.MIMETYPE_VIDEO_HEVC -> 2
                    else -> 0
                }
                t.outTrack = try {
                    m.addTrack(format)
                } catch (e: Exception) {
                    return "codec:$mime"
                }
            }
            m.start()

            // Streams start at any time stamp; shift all tracks together so
            // picture and sound stay in step and the file starts at zero.
            val first = tracks.minOf { it.raw }
            for (t in tracks) t.shift = -first

            var buffer = ByteBuffer.allocate(1 shl 20)
            val info = MediaCodec.BufferInfo()
            while (true) {
                // Write the track that is furthest behind, so they interleave.
                var next: Track? = null
                for (t in tracks) {
                    if (t.done || t.waiting) continue
                    if (next == null || t.time < next.time) next = t
                }
                if (next == null) {
                    if (tracks.all { it.done }) break
                    // Every track is at the end of its run: start the next runs
                    // together, right after the latest sample so far.
                    val base = tracks.maxOf { it.end }.coerceAtLeast(0)
                    val opened = mutableListOf<Track>()
                    for (t in tracks) {
                        if (t.done) continue
                        t.waiting = false
                        // Look for the next run that has this track.
                        while (true) {
                            t.run++
                            if (t.run >= t.runs.size) { t.done = true; t.close(); break }
                            if (t.open()) { opened += t; break }
                        }
                    }
                    if (opened.isNotEmpty()) {
                        val low = opened.minOf { it.raw }
                        for (t in opened) t.shift = base - low
                    }
                    continue
                }
                val ex = next.ex!!
                val need = ex.sampleSize
                if (need > buffer.capacity()) buffer = ByteBuffer.allocate(need.toInt() + 1024)
                buffer.clear()
                val size = ex.readSampleData(buffer, 0)
                if (size < 0) { finishRun(next); continue }
                // A time stamp reset inside a run (no tag in the playlist):
                // carry on right after the last sample.
                if (next.last >= 0 && (next.time < next.last - JUMP_BACK || next.time > next.last + JUMP_AHEAD)) {
                    next.shift += next.end - next.time
                }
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
                if (length > 0) {
                    val time = next.time.coerceAtLeast(0)
                    info.offset = 0
                    info.size = length
                    info.presentationTimeUs = time
                    info.flags = if (ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC != 0) {
                        MediaCodec.BUFFER_FLAG_KEY_FRAME
                    } else {
                        0
                    }
                    m.writeSampleData(next.outTrack, data, info)
                    if (next.last >= 0 && time > next.last && time - next.last < JUMP_BACK) next.step = time - next.last
                    if (time > next.last) next.last = time
                }
                if (!ex.advance()) {
                    finishRun(next)
                } else {
                    next.raw = ex.sampleTime
                    if (next.raw < 0) finishRun(next)
                }
            }
            m.stop()
            return "ok:" + tracks.maxOf { it.end }.coerceAtLeast(0)
        } catch (e: Exception) {
            outFile.delete()
            return "error:" + (e.message ?: e.javaClass.simpleName)
        } finally {
            try { muxer?.release() } catch (_: Exception) {}
            for (t in tracks) t.close()
            for (e in scans) try { e.release() } catch (_: Exception) {}
        }
    }

    private fun finishRun(t: Track) {
        t.close()
        if (t.run + 1 >= t.runs.size) t.done = true else t.waiting = true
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
