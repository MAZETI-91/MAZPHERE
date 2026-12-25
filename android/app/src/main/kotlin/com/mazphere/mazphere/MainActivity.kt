package com.mazphere.mazphere

import android.os.Handler
import android.os.Looper
import com.mazphere.mazphere.camera.CameraCalibrationHelper
import com.mazphere.mazphere.stitching.OpenCvPanoramaStitcher
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.*

class MainActivity : FlutterActivity() {
    companion object {
        private const val METHOD_CHANNEL = "com.mazphere.app/stitcher"
        private const val PROGRESS_CHANNEL = "com.mazphere.app/stitcher_progress"
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val stitchScope = CoroutineScope(SupervisorJob() + Dispatchers.Default)
    private val stitcher = OpenCvPanoramaStitcher()

    @Volatile
    private var progressSink: EventChannel.EventSink? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        EventChannel(flutterEngine.dartExecutor.binaryMessenger, PROGRESS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    progressSink = events
                }

                override fun onCancel(arguments: Any?) {
                    progressSink = null
                }
            })

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, METHOD_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "checkEngineReady" -> {
                        val loaded = OpenCvPanoramaStitcher.ensureOpenCvLoaded()
                        result.success(
                            mapOf(
                                "ready" to loaded,
                                "engine" to "android_opencv_4.12_spherical_v2",
                                "openCvLoaded" to loaded
                            )
                        )
                    }

                    "getCameraCharacteristics" -> {
                        val preferBack = call.argument<Boolean>("preferBackCamera") ?: true
                        val characteristics = CameraCalibrationHelper.readCameraCharacteristics(
                            context = applicationContext,
                            preferBackCamera = preferBack
                        )
                        result.success(characteristics)
                    }

                    "stitchPanorama" -> {
                        val paths = call.argument<List<String>>("imagePaths").orEmpty()
                        val eqPath = call.argument<String>("equirectangularOutputPath")
                        val cropPath = call.argument<String>("croppedOutputPath")
                        val eqWidth = call.argument<Int>("equirectangularWidth") ?: 2048
                        val maxLongEdge = call.argument<Int>("maxWorkingLongEdge") ?: 1280
                        val priorFov = call.argument<Double>("priorHorizontalFovDeg") ?: 54.0
                        val frameYaws = call.argument<List<Double>>("frameYawsDeg").orEmpty()
                        val framePitches = call.argument<List<Double>>("framePitchesDeg").orEmpty()

                        if (eqPath.isNullOrBlank()) {
                            result.error("INVALID_ARGS", "equirectangularOutputPath is required.", null)
                            return@setMethodCallHandler
                        }

                        val request = OpenCvPanoramaStitcher.StitchRequest(
                            imagePaths = paths,
                            equirectangularOutputPath = eqPath,
                            croppedOutputPath = cropPath,
                            equirectangularWidth = eqWidth,
                            maxWorkingLongEdge = maxLongEdge,
                            priorHorizontalFovDeg = priorFov,
                            frameYawsDeg = frameYaws,
                            framePitchesDeg = framePitches
                        )

                        stitchScope.launch {
                            val response = stitcher.stitch(request) { stage, progress, message ->
                                mainHandler.post {
                                    progressSink?.success(
                                        mapOf(
                                            "stage" to stage,
                                            "progress" to progress,
                                            "message" to message
                                        )
                                    )
                                }
                            }
                            mainHandler.post {
                                result.success(response)
                            }
                        }
                    }

                    else -> result.notImplemented()
                }
            }
    }

    override fun onDestroy() {
        stitchScope.cancel()
        super.onDestroy()
    }
}
