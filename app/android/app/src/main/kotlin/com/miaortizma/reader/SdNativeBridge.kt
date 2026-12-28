package com.miaortizma.reader

import android.graphics.Bitmap
import java.io.File
import java.io.FileOutputStream

/**
 * JNI bridge to `stable-diffusion.cpp` (MIT) compiled for `arm64-v8a`.
 * Converts raw U8 RGB `[3, W, H]` pixels returned by `sd_generate_image`
 * into an Android PNG file on disk.
 */
object SdNativeBridge {
    private val libraryLoaded: Boolean = try {
        System.loadLibrary("reader_sd")
        true
    } catch (_: UnsatisfiedLinkError) {
        false
    }

    external fun nativeIsSupported(): Boolean
    external fun nativeRelease()
    external fun nativeGenerateRgb(
        modelPath: String,
        prompt: String,
        negativePrompt: String,
        width: Int,
        height: Int,
        steps: Int,
        cfgScale: Float,
        seed: Long,
        nThreads: Int,
    ): ByteArray?

    fun isSupported(): Boolean = libraryLoaded && nativeIsSupported()

    fun generatePng(
        modelPath: String,
        prompt: String,
        negativePrompt: String,
        outputPath: String,
        width: Int,
        height: Int,
        steps: Int,
        cfgScale: Float,
        seed: Long,
        nThreads: Int,
    ): String {
        if (!isSupported()) {
            throw IllegalStateException("stable-diffusion.cpp native library is unavailable on this ABI.")
        }
        val modelFile = File(modelPath)
        if (!modelFile.exists() || modelFile.length() == 0L) {
            throw IllegalArgumentException("Illustration model file not found: $modelPath")
        }

        val rgb = nativeGenerateRgb(
            modelPath = modelPath,
            prompt = prompt,
            negativePrompt = negativePrompt,
            width = width,
            height = height,
            steps = steps,
            cfgScale = cfgScale,
            seed = seed,
            nThreads = nThreads,
        ) ?: throw IllegalStateException("stable-diffusion.cpp failed to generate image.")

        val pixelCount = width * height
        if (rgb.size < pixelCount * 3) {
            throw IllegalStateException("Unexpected RGB buffer size: ${rgb.size} (expected ${pixelCount * 3}).")
        }

        val argb = IntArray(pixelCount)
        var j = 0
        for (i in 0 until pixelCount) {
            val r = rgb[j].toInt() and 0xFF
            val g = rgb[j + 1].toInt() and 0xFF
            val b = rgb[j + 2].toInt() and 0xFF
            j += 3
            argb[i] = (0xFF shl 24) or (r shl 16) or (g shl 8) or b
        }

        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        bitmap.setPixels(argb, 0, width, 0, 0, width, height)

        val outFile = File(outputPath)
        outFile.parentFile?.mkdirs()
        val tmpFile = File("$outputPath.part")
        FileOutputStream(tmpFile).use { fos ->
            bitmap.compress(Bitmap.CompressFormat.PNG, 95, fos)
            fos.flush()
        }
        bitmap.recycle()

        if (outFile.exists()) outFile.delete()
        if (!tmpFile.renameTo(outFile)) {
            tmpFile.copyTo(outFile, overwrite = true)
            tmpFile.delete()
        }
        return outFile.absolutePath
    }
}
