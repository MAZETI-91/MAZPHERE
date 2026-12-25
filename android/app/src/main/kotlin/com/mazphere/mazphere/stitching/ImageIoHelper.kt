package com.mazphere.mazphere.stitching

import androidx.exifinterface.media.ExifInterface
import org.opencv.core.Core
import org.opencv.core.Mat
import org.opencv.core.Size
import org.opencv.imgcodecs.Imgcodecs
import org.opencv.imgproc.Imgproc
import java.io.File
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Loads, validates, EXIF-normalizes, and safely downscales captured photographs for
 * OpenCV stitching without ever modifying original source image files on disk.
 */
object ImageIoHelper {

    data class LoadedFrame(
        val index: Int,
        val path: String,
        val bgrMat: Mat,
        val originalWidth: Int,
        val originalHeight: Int,
        val exifOrientation: Int
    )

    data class LoadOutcome(
        val frame: LoadedFrame?,
        val error: String?
    )

    fun loadAndNormalizeFrame(
        index: Int,
        path: String,
        maxLongEdge: Int = 1280,
        minDim: Int = 128
    ): LoadOutcome {
        val file = File(path)
        if (!file.exists() || file.length() <= 0L) {
            return LoadOutcome(null, "File missing or empty: $path")
        }

        val rawMat = Imgcodecs.imread(path, Imgcodecs.IMREAD_COLOR)
        if (rawMat.empty()) {
            rawMat.release()
            return LoadOutcome(null, "OpenCV failed to decode image: $path")
        }

        val exifOrientation = readExifOrientation(path)
        val oriented = applyExifOrientation(rawMat, exifOrientation)
        if (oriented !== rawMat) {
            rawMat.release()
        }

        val origW = oriented.cols()
        val origH = oriented.rows()
        if (origW < minDim || origH < minDim) {
            oriented.release()
            return LoadOutcome(
                null,
                "Image too small (${origW}x${origH}); minimum is ${minDim}x${minDim}."
            )
        }

        val longEdge = max(origW, origH)
        val working = if (longEdge > maxLongEdge) {
            val scale = maxLongEdge.toDouble() / longEdge
            val targetW = max(minDim, (origW * scale).roundToInt())
            val targetH = max(minDim, (origH * scale).roundToInt())
            val resized = Mat()
            Imgproc.resize(
                oriented,
                resized,
                Size(targetW.toDouble(), targetH.toDouble()),
                0.0,
                0.0,
                Imgproc.INTER_AREA
            )
            oriented.release()
            resized
        } else {
            oriented
        }

        return LoadOutcome(
            frame = LoadedFrame(
                index = index,
                path = path,
                bgrMat = working,
                originalWidth = origW,
                originalHeight = origH,
                exifOrientation = exifOrientation
            ),
            error = null
        )
    }

    private fun readExifOrientation(path: String): Int {
        return try {
            val exif = ExifInterface(path)
            exif.getAttributeInt(
                ExifInterface.TAG_ORIENTATION,
                ExifInterface.ORIENTATION_NORMAL
            )
        } catch (_: Throwable) {
            ExifInterface.ORIENTATION_NORMAL
        }
    }

    private fun applyExifOrientation(src: Mat, orientation: Int): Mat {
        val dst = Mat()
        return when (orientation) {
            ExifInterface.ORIENTATION_ROTATE_90 -> {
                Core.rotate(src, dst, Core.ROTATE_90_CLOCKWISE)
                dst
            }
            ExifInterface.ORIENTATION_ROTATE_180 -> {
                Core.rotate(src, dst, Core.ROTATE_180)
                dst
            }
            ExifInterface.ORIENTATION_ROTATE_270 -> {
                Core.rotate(src, dst, Core.ROTATE_90_COUNTERCLOCKWISE)
                dst
            }
            ExifInterface.ORIENTATION_FLIP_HORIZONTAL -> {
                Core.flip(src, dst, 1)
                dst
            }
            ExifInterface.ORIENTATION_FLIP_VERTICAL -> {
                Core.flip(src, dst, 0)
                dst
            }
            else -> {
                dst.release()
                src
            }
        }
    }
}
