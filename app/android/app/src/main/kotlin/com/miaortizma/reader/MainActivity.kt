package com.miaortizma.reader

import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.media.audiofx.NoiseSuppressor
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

class MainActivity : FlutterActivity() {
    private val pdfExecutor = Executors.newSingleThreadExecutor()
    private val recordExecutor = Executors.newSingleThreadExecutor()
    private val sdExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    private val isRecording = AtomicBoolean(false)
    private var recordingOutputPath: String? = null
    private var recordingSampleRate: Int = 24000
    private var recordingBytesWritten: Int = 0
    private var pendingPermResult: MethodChannel.Result? = null
    private var pendingPermPath: String? = null
    private var pendingPermSampleRate: Int = 24000

    companion object {
        private const val REQ_RECORD_AUDIO = 4091
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        setupPdfRendererChannel(flutterEngine)
        setupVoiceRecorderChannel(flutterEngine)
        setupSdNativeChannel(flutterEngine)
    }

    private fun setupSdNativeChannel(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.miaortizma.reader/sd_native",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isAvailable" -> {
                    result.success(SdNativeBridge.isSupported())
                }

                "renderBookplate" -> {
                    val modelPath = call.argument<String>("modelPath") ?: ""
                    val prompt = call.argument<String>("prompt") ?: ""
                    val negativePrompt = call.argument<String>("negativePrompt") ?: ""
                    val outputPath = call.argument<String>("outputPath") ?: ""
                    val resolution = call.argument<Int>("resolution") ?: 512
                    val steps = call.argument<Int>("steps") ?: 10
                    val cfgScale = (call.argument<Number>("cfgScale") ?: 6.5).toFloat()
                    val seed = (call.argument<Number>("seed") ?: 42L).toLong()
                    val nThreads = (call.argument<Int>("nThreads") ?: 6).coerceIn(2, 8)

                    if (modelPath.isEmpty() || prompt.isEmpty() || outputPath.isEmpty()) {
                        result.error("INVALID_ARGS", "Missing modelPath, prompt, or outputPath", null)
                        return@setMethodCallHandler
                    }

                    sdExecutor.execute {
                        try {
                            val savedPath = SdNativeBridge.generatePng(
                                modelPath = modelPath,
                                prompt = prompt,
                                negativePrompt = negativePrompt,
                                outputPath = outputPath,
                                width = resolution,
                                height = resolution,
                                steps = steps,
                                cfgScale = cfgScale,
                                seed = seed,
                                nThreads = nThreads,
                            )
                            mainHandler.post { result.success(savedPath) }
                        } catch (e: Throwable) {
                            mainHandler.post {
                                result.error("SD_RENDER_ERROR", e.message ?: e.toString(), null)
                            }
                        }
                    }
                }

                "release" -> {
                    sdExecutor.execute {
                        SdNativeBridge.nativeRelease()
                        mainHandler.post { result.success(null) }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    private fun setupVoiceRecorderChannel(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.miaortizma.reader/voice_recorder",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "startRecording" -> {
                    val path = call.argument<String>("path")
                    val sampleRate = call.argument<Int>("sampleRate") ?: 24000
                    if (path.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "Missing output WAV path", null)
                        return@setMethodCallHandler
                    }
                    if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO)
                        != PackageManager.PERMISSION_GRANTED
                    ) {
                        pendingPermResult = result
                        pendingPermPath = path
                        pendingPermSampleRate = sampleRate
                        ActivityCompat.requestPermissions(
                            this,
                            arrayOf(Manifest.permission.RECORD_AUDIO),
                            REQ_RECORD_AUDIO,
                        )
                        return@setMethodCallHandler
                    }
                    startWavRecording(path, sampleRate, result)
                }

                "stopRecording" -> {
                    if (!isRecording.getAndSet(false)) {
                        result.success(null)
                        return@setMethodCallHandler
                    }
                    recordExecutor.execute {
                        val outPath = recordingOutputPath
                        val durationSec = if (recordingSampleRate > 0) {
                            recordingBytesWritten.toDouble() / (recordingSampleRate * 2.0)
                        } else {
                            0.0
                        }
                        mainHandler.post {
                            result.success(
                                mapOf(
                                    "path" to outPath,
                                    "durationSec" to durationSec,
                                    "sampleRate" to recordingSampleRate,
                                ),
                            )
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RECORD_AUDIO) {
            val res = pendingPermResult
            val path = pendingPermPath
            val rate = pendingPermSampleRate
            pendingPermResult = null
            pendingPermPath = null
            if (res == null || path == null) return
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                startWavRecording(path, rate, res)
            } else {
                res.error("PERMISSION_DENIED", "Se requiere permiso de micrófono para grabar tu voz.", null)
            }
        }
    }

    private fun startWavRecording(path: String, sampleRate: Int, result: MethodChannel.Result) {
        if (isRecording.get()) {
            result.error("ALREADY_RECORDING", "Recording already in progress", null)
            return
        }
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) {
            result.error("AUDIO_UNAVAILABLE", "AudioRecord unsupported at ${sampleRate}Hz", null)
            return
        }
        val recorder = try {
            AudioRecord(
                MediaRecorder.AudioSource.VOICE_RECOGNITION,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 2,
            )
        } catch (e: SecurityException) {
            result.error("PERMISSION_DENIED", e.message, null)
            return
        }
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            result.error("INIT_FAILED", "Failed to initialize AudioRecord", null)
            return
        }

        val outFile = File(path)
        outFile.parentFile?.mkdirs()
        recordingOutputPath = path
        recordingSampleRate = sampleRate
        recordingBytesWritten = 0
        isRecording.set(true)

        recordExecutor.execute {
            val buffer = ByteArray(minBuf)
            var totalBytes = 0
            val noiseSuppressor = try {
                if (NoiseSuppressor.isAvailable()) {
                    NoiseSuppressor.create(recorder.audioSessionId)?.apply {
                        enabled = true
                    }
                } else {
                    null
                }
            } catch (_: Exception) {
                null
            }
            try {
                FileOutputStream(outFile).use { fos ->
                    // Reserve 44-byte WAV header; patched on stop.
                    fos.write(ByteArray(44))
                    recorder.startRecording()
                    while (isRecording.get()) {
                        val read = recorder.read(buffer, 0, buffer.size)
                        if (read > 0) {
                            fos.write(buffer, 0, read)
                            totalBytes += read
                        }
                    }
                    recorder.stop()
                }
                patchWavHeader(outFile, sampleRate, totalBytes)
                recordingBytesWritten = totalBytes
            } catch (_: Exception) {
                isRecording.set(false)
            } finally {
                try {
                    noiseSuppressor?.release()
                } catch (_: Exception) {}
                recorder.release()
            }
        }
        result.success(true)
    }

    private fun patchWavHeader(file: File, sampleRate: Int, pcmDataLen: Int) {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN)
        val byteRate = sampleRate * 2
        header.put("RIFF".toByteArray())
        header.putInt(36 + pcmDataLen)
        header.put("WAVE".toByteArray())
        header.put("fmt ".toByteArray())
        header.putInt(16) // PCM chunk size
        header.putShort(1) // PCM format
        header.putShort(1) // mono
        header.putInt(sampleRate)
        header.putInt(byteRate)
        header.putShort(2) // block align
        header.putShort(16) // bits per sample
        header.put("data".toByteArray())
        header.putInt(pcmDataLen)
        RandomAccessFile(file, "rw").use { raf ->
            raf.seek(0)
            raf.write(header.array())
        }
    }

    private fun setupPdfRendererChannel(flutterEngine: FlutterEngine) {
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.miaortizma.reader/pdf_renderer",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getPageCount" -> {
                    val path = call.argument<String>("path")
                    if (path.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "Missing PDF path", null)
                        return@setMethodCallHandler
                    }
                    pdfExecutor.execute {
                        try {
                            val file = File(path)
                            if (!file.exists()) {
                                mainHandler.post {
                                    result.error("NOT_FOUND", "PDF file not found: $path", null)
                                }
                                return@execute
                            }
                            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                                PdfRenderer(pfd).use { renderer ->
                                    val count = renderer.pageCount
                                    mainHandler.post { result.success(count) }
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("PDF_ERROR", e.message ?: e.toString(), null)
                            }
                        }
                    }
                }

                "renderPage" -> {
                    val path = call.argument<String>("path")
                    val pageIndex = call.argument<Int>("pageIndex") ?: 0
                    val targetWidth = (call.argument<Int>("width") ?: 900).coerceIn(240, 2048)
                    if (path.isNullOrEmpty()) {
                        result.error("INVALID_ARGS", "Missing PDF path", null)
                        return@setMethodCallHandler
                    }
                    pdfExecutor.execute {
                        try {
                            val file = File(path)
                            if (!file.exists()) {
                                mainHandler.post {
                                    result.error("NOT_FOUND", "PDF file not found: $path", null)
                                }
                                return@execute
                            }
                            ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { pfd ->
                                PdfRenderer(pfd).use { renderer ->
                                    if (renderer.pageCount <= 0) {
                                        mainHandler.post {
                                            result.error("EMPTY_PDF", "PDF has 0 pages", null)
                                        }
                                        return@execute
                                    }
                                    val safeIndex = pageIndex.coerceIn(0, renderer.pageCount - 1)
                                    renderer.openPage(safeIndex).use { page ->
                                        val aspect = page.height.toFloat() / page.width.coerceAtLeast(1).toFloat()
                                        val bitmapHeight = (targetWidth * aspect).toInt().coerceIn(240, 3200)
                                        val bitmap = Bitmap.createBitmap(
                                            targetWidth,
                                            bitmapHeight,
                                            Bitmap.Config.ARGB_8888,
                                        )
                                        try {
                                            val canvas = Canvas(bitmap)
                                            canvas.drawColor(Color.WHITE)
                                            page.render(
                                                bitmap,
                                                null,
                                                null,
                                                PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                                            )
                                            val out = ByteArrayOutputStream()
                                            bitmap.compress(Bitmap.CompressFormat.PNG, 92, out)
                                            val bytes = out.toByteArray()
                                            mainHandler.post { result.success(bytes) }
                                        } finally {
                                            bitmap.recycle()
                                        }
                                    }
                                }
                            }
                        } catch (e: Exception) {
                            mainHandler.post {
                                result.error("PDF_RENDER_ERROR", e.message ?: e.toString(), null)
                            }
                        }
                    }
                }

                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        isRecording.set(false)
        pdfExecutor.shutdown()
        recordExecutor.shutdown()
        super.onDestroy()
    }
}
