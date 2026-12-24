package com.miaortizma.reader

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.pdf.PdfRenderer
import android.os.Handler
import android.os.Looper
import android.os.ParcelFileDescriptor
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val pdfExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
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
        pdfExecutor.shutdown()
        super.onDestroy()
    }
}
