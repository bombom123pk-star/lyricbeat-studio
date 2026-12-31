package com.lyricbeat.lyricbeat_studio

import android.content.ContentValues
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Rect
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.view.Surface
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileInputStream
import java.nio.ByteBuffer
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val channelName = "com.lyricbeat/video_export"
    private val executor = Executors.newSingleThreadExecutor()

    private var encoder: MediaCodec? = null
    private var inputSurface: Surface? = null
    private var muxer: MediaMuxer? = null
    private var videoTrackIndex = -1
    private var muxerStarted = false
    private var width = 720
    private var height = 1280
    private var fps = 24
    private var outputPath = ""
    private var audioPath = ""
    private var durationSec = 10.0

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startExport" -> {
                        val out = call.argument<String>("outputPath") ?: ""
                        val audio = call.argument<String>("audioPath") ?: ""
                        val w = call.argument<Int>("width") ?: 720
                        val h = call.argument<Int>("height") ?: 1280
                        val f = call.argument<Int>("fps") ?: 24
                        val dur = call.argument<Double>("durationSec") ?: 10.0
                        executor.execute {
                            try {
                                startEncoder(out, audio, w, h, f, dur)
                                runOnUiThread { result.success(true) }
                            } catch (e: Exception) {
                                cleanup()
                                runOnUiThread { result.error("START_ERR", e.message, null) }
                            }
                        }
                    }

                    "pushFrame" -> {
                        val bytes = call.argument<ByteArray>("rgba")
                        val idx = call.argument<Int>("frameIndex") ?: 0
                        if (bytes == null) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        executor.execute {
                            try {
                                pushRgbaFrame(bytes, idx)
                                runOnUiThread { result.success(true) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("FRAME_ERR", e.message, null) }
                            }
                        }
                    }

                    "finishExport" -> {
                        executor.execute {
                            try {
                                val saved = finishAndMux()
                                runOnUiThread { result.success(saved) }
                            } catch (e: Exception) {
                                cleanup()
                                runOnUiThread { result.error("FINISH_ERR", e.message, null) }
                            }
                        }
                    }

                    "cancelExport" -> {
                        executor.execute {
                            cleanup()
                            if (outputPath.isNotEmpty()) {
                                File(outputPath).delete()
                            }
                            runOnUiThread { result.success(true) }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    private fun startEncoder(out: String, audio: String, w: Int, h: Int, f: Int, dur: Double) {
        cleanup()
        outputPath = out
        audioPath = audio
        width = w and 1.inv()
        height = h and 1.inv()
        fps = f.coerceIn(15, 30)
        durationSec = dur

        val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height)
        format.setInteger(MediaFormat.KEY_COLOR_FORMAT, MediaCodecInfo.CodecCapabilities.COLOR_FormatSurface)
        format.setInteger(MediaFormat.KEY_BIT_RATE, if (width >= 1080 || height >= 1080) 6_000_000 else 3_200_000)
        format.setInteger(MediaFormat.KEY_FRAME_RATE, fps)
        format.setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 1)

        val codec = MediaCodec.createEncoderByType(MediaFormat.MIMETYPE_VIDEO_AVC)
        codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
        inputSurface = codec.createInputSurface()
        codec.start()
        encoder = codec

        muxer = MediaMuxer(outputPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
        videoTrackIndex = -1
        muxerStarted = false
    }

    private fun pushRgbaFrame(rgba: ByteArray, frameIndex: Int) {
        val codec = encoder ?: return
        val surface = inputSurface ?: return
        val expected = width * height * 4
        if (rgba.size < expected) return

        val bmp = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bmp.copyPixelsFromBuffer(ByteBuffer.wrap(rgba, 0, expected))

        val canvas: Canvas = surface.lockCanvas(null)
        canvas.drawBitmap(bmp, null, Rect(0, 0, width, height), null)
        surface.unlockCanvasAndPost(canvas)
        bmp.recycle()

        drainEncoder(codec, false)
    }

    private fun finishAndMux(): String {
        val codec = encoder ?: throw IllegalStateException("Encoder not running")
        codec.signalEndOfInputStream()
        drainEncoder(codec, true)

        val tempVideoPath = outputPath
        try {
            codec.stop()
            codec.release()
        } catch (_: Exception) {}
        encoder = null
        try { inputSurface?.release() } catch (_: Exception) {}
        inputSurface = null
        try {
            if (muxerStarted) muxer?.stop()
            muxer?.release()
        } catch (_: Exception) {}
        muxer = null
        muxerStarted = false

        var finalVideoPath = tempVideoPath
        // If user loaded an audio file, mux it with the encoded H.264 track when compatible
        if (audioPath.isNotEmpty() && File(audioPath).exists()) {
            val muxedPath = tempVideoPath.replace(".mp4", "_muxed.mp4")
            try {
                if (muxVideoAndAudio(tempVideoPath, audioPath, muxedPath, (durationSec * 1_000_000L).toLong())) {
                    File(tempVideoPath).delete()
                    finalVideoPath = muxedPath
                }
            } catch (_: Exception) {
                File(muxedPath).delete()
            }
        }

        // Copy to public Movies/LyricBeatStudio via MediaStore on Android 10+
        return saveToGalleryIfPossible(finalVideoPath)
    }

    private fun drainEncoder(codec: MediaCodec, endOfStream: Boolean) {
        val bufferInfo = MediaCodec.BufferInfo()
        val timeoutUs = if (endOfStream) 10_000L else 0L
        var loops = 0
        while (loops < 200) {
            loops++
            val idx = codec.dequeueOutputBuffer(bufferInfo, timeoutUs)
            when {
                idx == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                    if (!endOfStream) break
                }
                idx == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                    val m = muxer ?: break
                    if (!muxerStarted) {
                        videoTrackIndex = m.addTrack(codec.outputFormat)
                        m.start()
                        muxerStarted = true
                    }
                }
                idx >= 0 -> {
                    val encodedData = codec.getOutputBuffer(idx)
                    if (encodedData != null && bufferInfo.size > 0 && muxerStarted) {
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0) {
                            bufferInfo.size = 0
                        }
                        if (bufferInfo.size > 0) {
                            encodedData.position(bufferInfo.offset)
                            encodedData.limit(bufferInfo.offset + bufferInfo.size)
                            muxer?.writeSampleData(videoTrackIndex, encodedData, bufferInfo)
                        }
                    }
                    codec.releaseOutputBuffer(idx, false)
                    if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) {
                        break
                    }
                }
            }
        }
    }

    private fun muxVideoAndAudio(videoPath: String, audioFilePath: String, outPath: String, maxDurationUs: Long): Boolean {
        val vExt = MediaExtractor()
        val aExt = MediaExtractor()
        var m: MediaMuxer? = null
        return try {
            vExt.setDataSource(videoPath)
            var vSrcIdx = -1
            for (i in 0 until vExt.trackCount) {
                val fmt = vExt.getTrackFormat(i)
                if (fmt.getString(MediaFormat.KEY_MIME)?.startsWith("video/") == true) {
                    vSrcIdx = i
                    break
                }
            }
            if (vSrcIdx < 0) return false
            vExt.selectTrack(vSrcIdx)

            aExt.setDataSource(audioFilePath)
            var aSrcIdx = -1
            for (i in 0 until aExt.trackCount) {
                val fmt = aExt.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME) ?: ""
                if (mime.startsWith("audio/mp4a") || mime.startsWith("audio/aac") || mime == "audio/mpeg") {
                    aSrcIdx = i
                    break
                }
            }
            if (aSrcIdx < 0) return false
            val audioFmt = aExt.getTrackFormat(aSrcIdx)
            val audioMime = audioFmt.getString(MediaFormat.KEY_MIME) ?: ""
            // MediaMuxer MP4 supports AAC directly; MP3 may fail on older devices, handled by try/catch
            if (audioMime != "audio/mp4a-latm" && audioMime != "audio/aac") {
                return false
            }
            aExt.selectTrack(aSrcIdx)

            m = MediaMuxer(outPath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            val vOut = m.addTrack(vExt.getTrackFormat(vSrcIdx))
            val aOut = m.addTrack(audioFmt)
            m.start()

            val buf = ByteBuffer.allocate(1024 * 512)
            val info = MediaCodec.BufferInfo()

            while (true) {
                info.size = vExt.readSampleData(buf, 0)
                if (info.size < 0) break
                info.presentationTimeUs = vExt.sampleTime
                info.flags = vExt.sampleFlags
                info.offset = 0
                m.writeSampleData(vOut, buf, info)
                vExt.advance()
            }

            while (true) {
                info.size = aExt.readSampleData(buf, 0)
                if (info.size < 0) break
                val pts = aExt.sampleTime
                if (pts > maxDurationUs) break
                info.presentationTimeUs = pts
                info.flags = aExt.sampleFlags
                info.offset = 0
                m.writeSampleData(aOut, buf, info)
                aExt.advance()
            }

            true
        } finally {
            try { m?.stop(); m?.release() } catch (_: Exception) {}
            try { vExt.release() } catch (_: Exception) {}
            try { aExt.release() } catch (_: Exception) {}
        }
    }

    private fun saveToGalleryIfPossible(sourcePath: String): String {
        val src = File(sourcePath)
        if (!src.exists()) return sourcePath
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val values = ContentValues().apply {
                    put(MediaStore.Video.Media.DISPLAY_NAME, "LyricBeat_${System.currentTimeMillis()}.mp4")
                    put(MediaStore.Video.Media.MIME_TYPE, "video/mp4")
                    put(MediaStore.Video.Media.RELATIVE_PATH, "${Environment.DIRECTORY_MOVIES}/LyricBeatStudio")
                    put(MediaStore.Video.Media.IS_PENDING, 1)
                }
                val resolver = contentResolver
                val uri = resolver.insert(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, values)
                if (uri != null) {
                    resolver.openOutputStream(uri)?.use { out ->
                        FileInputStream(src).use { input -> input.copyTo(out) }
                    }
                    values.clear()
                    values.put(MediaStore.Video.Media.IS_PENDING, 0)
                    resolver.update(uri, values, null, null)
                    src.delete()
                    return "Movies/LyricBeatStudio (${uri.lastPathSegment})"
                }
            } catch (_: Exception) {}
        }
        return sourcePath
    }

    private fun cleanup() {
        try { encoder?.stop(); encoder?.release() } catch (_: Exception) {}
        encoder = null
        try { inputSurface?.release() } catch (_: Exception) {}
        inputSurface = null
        try {
            if (muxerStarted) muxer?.stop()
            muxer?.release()
        } catch (_: Exception) {}
        muxer = null
        muxerStarted = false
        videoTrackIndex = -1
    }
}
