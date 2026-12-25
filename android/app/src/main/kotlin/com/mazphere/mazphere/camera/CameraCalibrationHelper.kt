package com.mazphere.mazphere.camera

import android.content.Context
import android.hardware.camera2.CameraCharacteristics
import android.hardware.camera2.CameraManager
import kotlin.math.atan
import kotlin.math.max
import kotlin.math.min

/**
 * Queries Android Camera2 hardware characteristics (`LENS_INFO_AVAILABLE_FOCAL_LENGTHS`
 * and `SENSOR_INFO_PHYSICAL_SIZE`) to estimate true optical horizontal and vertical FOV.
 *
 * Returns a clearly marked fallback payload if hardware optical dimensions are unavailable
 * or outside plausible smartphone lens bounds.
 */
object CameraCalibrationHelper {

    private const val FALLBACK_PORTRAIT_HFOV_DEG = 54.0
    private const val FALLBACK_PORTRAIT_VFOV_DEG = 68.0

    fun readCameraCharacteristics(
        context: Context,
        preferBackCamera: Boolean = true
    ): Map<String, Any?> {
        return try {
            val manager = context.getSystemService(Context.CAMERA_SERVICE) as? CameraManager
                ?: return fallback("camera_manager_unavailable")

            val desiredFacing = if (preferBackCamera) {
                CameraCharacteristics.LENS_FACING_BACK
            } else {
                CameraCharacteristics.LENS_FACING_FRONT
            }

            var chosenId: String? = null
            var chosenChars: CameraCharacteristics? = null
            for (id in manager.cameraIdList) {
                val chars = manager.getCameraCharacteristics(id)
                val facing = chars.get(CameraCharacteristics.LENS_FACING)
                if (facing == desiredFacing) {
                    chosenId = id
                    chosenChars = chars
                    break
                }
            }
            if (chosenChars == null && manager.cameraIdList.isNotEmpty()) {
                chosenId = manager.cameraIdList.first()
                chosenChars = manager.getCameraCharacteristics(chosenId)
            }
            if (chosenChars == null) {
                return fallback("no_camera_found")
            }

            val focalLengths = chosenChars.get(CameraCharacteristics.LENS_INFO_AVAILABLE_FOCAL_LENGTHS)
            val sensorSize = chosenChars.get(CameraCharacteristics.SENSOR_INFO_PHYSICAL_SIZE)
            val sensorOrientation = chosenChars.get(CameraCharacteristics.SENSOR_ORIENTATION) ?: 90

            if (focalLengths == null || focalLengths.isEmpty() || sensorSize == null) {
                return fallback("missing_optical_characteristics")
            }

            val focalMm = focalLengths[0].toDouble()
            val sw = sensorSize.width.toDouble()
            val sh = sensorSize.height.toDouble()
            if (focalMm <= 0.5 || sw <= 0.5 || sh <= 0.5) {
                return fallback("invalid_optical_dimensions")
            }

            val sensorLongMm = max(sw, sh)
            val sensorShortMm = min(sw, sh)
            val longFovDeg = 2.0 * Math.toDegrees(atan(sensorLongMm / (2.0 * focalMm)))
            val shortFovDeg = 2.0 * Math.toDegrees(atan(sensorShortMm / (2.0 * focalMm)))

            if (shortFovDeg !in 25.0..120.0 || longFovDeg !in 30.0..135.0) {
                return fallback("out_of_range_optical_fov")
            }

            // On upright portrait smartphones, the sensor's shorter side maps to horizontal FOV
            // and the longer side maps to vertical FOV.
            mapOf(
                "isHardwareCalibrated" to true,
                "source" to "android_camera2_characteristics",
                "cameraId" to chosenId,
                "focalLengthMm" to focalMm,
                "sensorWidthMm" to sw,
                "sensorHeightMm" to sh,
                "sensorOrientationDeg" to sensorOrientation,
                "portraitHorizontalFovDeg" to shortFovDeg,
                "portraitVerticalFovDeg" to longFovDeg
            )
        } catch (t: Throwable) {
            fallback("camera2_query_exception:${t.javaClass.simpleName}")
        }
    }

    private fun fallback(reason: String): Map<String, Any?> = mapOf(
        "isHardwareCalibrated" to false,
        "source" to "documented_fallback_54x68 ($reason)",
        "portraitHorizontalFovDeg" to FALLBACK_PORTRAIT_HFOV_DEG,
        "portraitVerticalFovDeg" to FALLBACK_PORTRAIT_VFOV_DEG
    )
}
