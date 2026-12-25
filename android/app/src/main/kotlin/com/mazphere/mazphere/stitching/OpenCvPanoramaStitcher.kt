package com.mazphere.mazphere.stitching

import org.opencv.android.OpenCVLoader
import org.opencv.calib3d.Calib3d
import org.opencv.core.*
import org.opencv.features2d.AKAZE
import org.opencv.features2d.BFMatcher
import org.opencv.features2d.ORB
import org.opencv.imgcodecs.Imgcodecs
import org.opencv.imgproc.Imgproc
import java.io.File
import kotlin.math.*

/**
 * Native Android OpenCV 4.12.0 spherical panorama stitching & 2:1 equirectangular engine.
 *
 * Milestone 1.1 Improvements:
 * - Fixes heterogeneous descriptor graph fracture from Milestone 1.0 by computing consistent
 *   dual-pool features (sensitive AKAZE threshold=0.0005f + ORB 2500) across ALL frames so
 *   adjacent indoor walls and textured surfaces always match cleanly without weakening RANSAC.
 * - Uses IMU angular proximity + sequential/wraparound candidate selection for dense profiles
 *   (Small Indoor 18–45 frames).
 * - Emits full per-pair overlap diagnostics distinguishing:
 *   aligned | insufficientTexture | insufficientAngularOverlap | excessiveParallax |
 *   incorrectOrientationEstimate | featureMatchingFailed.
 */
class OpenCvPanoramaStitcher {

    companion object {
        @Volatile
        private var openCvInitialized = false

        @Synchronized
        fun ensureOpenCvLoaded(): Boolean {
            if (openCvInitialized) return true
            openCvInitialized = OpenCVLoader.initLocal()
            return openCvInitialized
        }
    }

    data class StitchRequest(
        val imagePaths: List<String>,
        val equirectangularOutputPath: String,
        val croppedOutputPath: String?,
        val equirectangularWidth: Int = 2048,
        val maxWorkingLongEdge: Int = 1280,
        val priorHorizontalFovDeg: Double = 54.0,
        val jpegQuality: Int = 93,
        val frameYawsDeg: List<Double> = emptyList(),
        val framePitchesDeg: List<Double> = emptyList()
    )

    private data class PairAttempt(
        val detector: String,
        val featuresA: Int,
        val featuresB: Int,
        val descriptorMatches: Int,
        val ransacInliers: Int,
        val inlierRatio: Double,
        val edge: SphericalMath.MatchEdge?
    )

    private data class RawPairDiag(
        val origIndexA: Int,
        val origIndexB: Int,
        val localIndexA: Int,
        val localIndexB: Int,
        val detector: String,
        val featuresA: Int,
        val featuresB: Int,
        val descriptorMatches: Int,
        val ransacInliers: Int,
        val inlierRatio: Double,
        val imuAngularSepDeg: Double?,
        val homographyAccepted: Boolean
    )

    fun stitch(
        request: StitchRequest,
        onProgress: (stage: String, progress: Double, message: String) -> Unit
    ): Map<String, Any?> {
        val startMs = System.currentTimeMillis()
        if (!ensureOpenCvLoaded()) {
            return buildFailure(
                code = "OPENCV_INIT_FAILED",
                stage = "initialization",
                message = "Failed to load native OpenCV library (libopencv_java4.so).",
                sourceCount = request.imagePaths.size,
                durationMs = System.currentTimeMillis() - startMs
            )
        }

        if (request.imagePaths.size < 2) {
            return buildFailure(
                code = "INSUFFICIENT_IMAGES",
                stage = "validation",
                message = "At least 2 overlapping photographs are required for stitching.",
                sourceCount = request.imagePaths.size,
                durationMs = System.currentTimeMillis() - startMs
            )
        }

        val loadedFrames = mutableListOf<ImageIoHelper.LoadedFrame>()
        val loadFailures = mutableListOf<Int>()
        val loadErrorMessages = mutableListOf<String>()

        try {
            // Stage 1 & 2: Load + Validate
            onProgress("loading", 0.08, "Loading and validating ${request.imagePaths.size} source images...")
            for ((idx, path) in request.imagePaths.withIndex()) {
                val outcome = ImageIoHelper.loadAndNormalizeFrame(
                    index = idx,
                    path = path,
                    maxLongEdge = request.maxWorkingLongEdge
                )
                if (outcome.frame != null) {
                    loadedFrames.add(outcome.frame)
                } else {
                    loadFailures.add(idx)
                    loadErrorMessages.add("Frame #$idx: ${outcome.error}")
                }
            }

            if (loadedFrames.size < 2) {
                return buildFailure(
                    code = "VALID_IMAGES_INSUFFICIENT",
                    stage = "validation",
                    message = "Fewer than 2 valid readable images remained after validation.",
                    sourceCount = request.imagePaths.size,
                    failedIndices = (request.imagePaths.indices).toList(),
                    durationMs = System.currentTimeMillis() - startMs,
                    diagnostics = mapOf("loadErrors" to loadErrorMessages)
                )
            }

            // Stage 3: Consistent Dual-Pool Feature Detection across ALL frames
            // Lower AKAZE threshold (0.0005f) captures subtle indoor bedroom wall detail while
            // ORB (2500) provides a homogeneous secondary pool for every pair without graph splits.
            onProgress("feature_detection", 0.22, "Detecting visual features (dual-pool AKAZE + ORB)...")
            val akaze = AKAZE.create(
                AKAZE.DESCRIPTOR_MLDB,
                0,
                3,
                0.0005f,
                4,
                4,
                0
            )
            val orb = ORB.create(2500)

            val akazeKps = ArrayList<MatOfKeyPoint>(loadedFrames.size)
            val akazeDescs = ArrayList<Mat>(loadedFrames.size)
            val orbKps = ArrayList<MatOfKeyPoint>(loadedFrames.size)
            val orbDescs = ArrayList<Mat>(loadedFrames.size)

            try {
                for (frame in loadedFrames) {
                    val gray = Mat()
                    Imgproc.cvtColor(frame.bgrMat, gray, Imgproc.COLOR_BGR2GRAY)

                    val aKp = MatOfKeyPoint()
                    val aDesc = Mat()
                    akaze.detectAndCompute(gray, Mat(), aKp, aDesc)
                    akazeKps.add(aKp)
                    akazeDescs.add(aDesc)

                    val oKp = MatOfKeyPoint()
                    val oDesc = Mat()
                    orb.detectAndCompute(gray, Mat(), oKp, oDesc)
                    orbKps.add(oKp)
                    orbDescs.add(oDesc)

                    gray.release()
                }

                // Stage 4 & 5a: Pairwise Feature Matching & RANSAC Homography
                onProgress("feature_matching", 0.42, "Matching overlapping regions & recording pair diagnostics...")
                val matcher = BFMatcher.create(Core.NORM_HAMMING, false)
                val matchEdges = mutableListOf<SphericalMath.MatchEdge>()
                val rawPairDiags = mutableListOf<RawPairDiag>()
                val candidatePairs = buildCandidatePairs(
                    loadedFrames = loadedFrames,
                    frameYawsDeg = request.frameYawsDeg,
                    framePitchesDeg = request.framePitchesDeg,
                    priorFovDeg = request.priorHorizontalFovDeg
                )

                for ((i, j) in candidatePairs) {
                    val origI = loadedFrames[i].index
                    val origJ = loadedFrames[j].index
                    val imuSep = computeImuSeparation(origI, origJ, request.frameYawsDeg, request.framePitchesDeg)

                    val akazeAttempt = matchPairWithPool(
                        detectorName = "AKAZE",
                        i = i,
                        j = j,
                        kpI = akazeKps[i],
                        descI = akazeDescs[i],
                        kpJ = akazeKps[j],
                        descJ = akazeDescs[j],
                        matcher = matcher,
                        width = loadedFrames[i].bgrMat.cols(),
                        height = loadedFrames[i].bgrMat.rows()
                    )

                    val chosenAttempt = if (akazeAttempt.edge != null) {
                        akazeAttempt
                    } else {
                        val orbAttempt = matchPairWithPool(
                            detectorName = "ORB",
                            i = i,
                            j = j,
                            kpI = orbKps[i],
                            descI = orbDescs[i],
                            kpJ = orbKps[j],
                            descJ = orbDescs[j],
                            matcher = matcher,
                            width = loadedFrames[i].bgrMat.cols(),
                            height = loadedFrames[i].bgrMat.rows()
                        )
                        if (orbAttempt.edge != null || orbAttempt.ransacInliers > akazeAttempt.ransacInliers) {
                            orbAttempt
                        } else {
                            akazeAttempt
                        }
                    }

                    if (chosenAttempt.edge != null) {
                        matchEdges.add(chosenAttempt.edge)
                    }

                    // Always record diagnostics for sequential/wraparound adjacent pairs and any matched pair.
                    val isAdjacent = abs(i - j) == 1 ||
                        (min(i, j) == 0 && max(i, j) == loadedFrames.size - 1) ||
                        (imuSep != null && imuSep <= request.priorHorizontalFovDeg * 0.85)
                    if (isAdjacent || chosenAttempt.edge != null) {
                        rawPairDiags.add(
                            RawPairDiag(
                                origIndexA = origI,
                                origIndexB = origJ,
                                localIndexA = i,
                                localIndexB = j,
                                detector = chosenAttempt.detector,
                                featuresA = chosenAttempt.featuresA,
                                featuresB = chosenAttempt.featuresB,
                                descriptorMatches = chosenAttempt.descriptorMatches,
                                ransacInliers = chosenAttempt.ransacInliers,
                                inlierRatio = chosenAttempt.inlierRatio,
                                imuAngularSepDeg = imuSep,
                                homographyAccepted = chosenAttempt.edge != null
                            )
                        )
                    }
                }

                // Stage 5b: Global Spherical SO(3) Alignment & Loop Closure
                onProgress("alignment", 0.58, "Estimating focal length and global 3D spherical rotations...")
                val refW = loadedFrames.first().bgrMat.cols()
                val refH = loadedFrames.first().bgrMat.rows()
                val maxAllowedErrPx = max(refW, refH) * 0.045
                val alignment = SphericalMath.solveGlobalRotations(
                    frameCount = loadedFrames.size,
                    frameWidth = refW,
                    frameHeight = refH,
                    priorHorizontalFovDeg = request.priorHorizontalFovDeg,
                    edges = matchEdges
                )

                val pairDiagnosticsPayload = rawPairDiags.map { diag ->
                    buildPairDiagnosticMap(
                        diag = diag,
                        alignment = alignment,
                        maxAllowedErrPx = maxAllowedErrPx,
                        priorFovDeg = request.priorHorizontalFovDeg
                    )
                }

                if (alignment.alignedIndices.size < 2) {
                    return buildFailure(
                        code = "ALIGNMENT_FAILED",
                        stage = "alignment",
                        message = "Could not find sufficient overlapping features to align at least 2 images.",
                        sourceCount = request.imagePaths.size,
                        failedIndices = request.imagePaths.indices.toList(),
                        durationMs = System.currentTimeMillis() - startMs,
                        diagnostics = mapOf(
                            "pairsTested" to candidatePairs.size,
                            "validHomographyEdges" to matchEdges.size,
                            "connectedComponentCount" to alignment.connectedComponentCount,
                            "pairDiagnostics" to pairDiagnosticsPayload,
                            "loadErrors" to loadErrorMessages
                        )
                    )
                }

                // Stage 6 & 7: Equirectangular Spherical Warping + Gain Compensation + Feather Blending
                onProgress("warping_and_blending", 0.72, "Projecting onto 2:1 equirectangular sphere & blending...")
                val eqW = request.equirectangularWidth.coerceIn(512, 4096)
                val eqH = eqW / 2
                val renderResult = renderEquirectangularPanorama(
                    frames = loadedFrames,
                    rotations = alignment.rotations,
                    focalLengthPx = alignment.focalLengthPx,
                    eqW = eqW,
                    eqH = eqH
                )

                try {
                    // Stage 8 & 9: Export Equirectangular + Optional Tight Cropped Preview
                    onProgress("exporting", 0.90, "Exporting equirectangular panorama & validating wraparound...")
                    val eqFile = File(request.equirectangularOutputPath)
                    eqFile.parentFile?.mkdirs()
                    val encodeParams = MatOfInt(Imgcodecs.IMWRITE_JPEG_QUALITY, request.jpegQuality)
                    val writeOk = Imgcodecs.imwrite(eqFile.absolutePath, renderResult.equirectangularMat, encodeParams)
                    if (!writeOk || !eqFile.exists() || eqFile.length() <= 0L) {
                        encodeParams.release()
                        return buildFailure(
                            code = "EXPORT_FAILED",
                            stage = "exporting",
                            message = "Failed to write equirectangular panorama JPEG to disk.",
                            sourceCount = request.imagePaths.size,
                            durationMs = System.currentTimeMillis() - startMs
                        )
                    }

                    var croppedPathOut: String? = null
                    val coverage = renderResult.coverage
                    if (!request.croppedOutputPath.isNullOrBlank() &&
                        coverage.missingAreaRatio > 0.10 &&
                        coverage.maxCoveredCol > coverage.minCoveredCol + 16 &&
                        coverage.maxCoveredRow > coverage.minCoveredRow + 16
                    ) {
                        val cropRect = Rect(
                            coverage.minCoveredCol,
                            coverage.minCoveredRow,
                            coverage.maxCoveredCol - coverage.minCoveredCol + 1,
                            coverage.maxCoveredRow - coverage.minCoveredRow + 1
                        )
                        val cropped = Mat(renderResult.equirectangularMat, cropRect)
                        val cropFile = File(request.croppedOutputPath)
                        cropFile.parentFile?.mkdirs()
                        if (Imgcodecs.imwrite(cropFile.absolutePath, cropped, encodeParams)) {
                            croppedPathOut = cropFile.absolutePath
                        }
                        cropped.release()
                    }
                    encodeParams.release()

                    val failedOriginalIndices = mutableSetOf<Int>()
                    failedOriginalIndices.addAll(loadFailures)
                    for (localFailIdx in alignment.failedIndices) {
                        failedOriginalIndices.add(loadedFrames[localFailIdx].index)
                    }

                    val status = if (failedOriginalIndices.isEmpty() &&
                        alignment.alignedIndices.size == request.imagePaths.size
                    ) {
                        "success"
                    } else {
                        "partial"
                    }

                    onProgress("completed", 1.0, "Stitching complete ($status).")

                    return mapOf(
                        "status" to status,
                        "engineUsed" to "android_opencv_4.12_spherical_v2",
                        "equirectangularPath" to eqFile.absolutePath,
                        "croppedPreviewPath" to croppedPathOut,
                        "sourceFrameCount" to request.imagePaths.size,
                        "alignedFrameCount" to alignment.alignedIndices.size,
                        "failedFrameIndices" to failedOriginalIndices.sorted(),
                        "width" to eqW,
                        "height" to eqH,
                        "fileSizeBytes" to eqFile.length(),
                        "processingDurationMs" to (System.currentTimeMillis() - startMs),
                        "estimatedFocalLengthPx" to alignment.focalLengthPx,
                        "horizontalCoverageDeg" to coverage.horizontalCoverageDeg,
                        "verticalCoverageDeg" to coverage.verticalCoverageDeg,
                        "missingAreaRatio" to coverage.missingAreaRatio,
                        "wraparoundChecked" to renderResult.wraparoundChecked,
                        "wraparoundMeanEdgeDiff" to renderResult.wraparoundMeanEdgeDiff,
                        "connectedComponentCount" to alignment.connectedComponentCount,
                        "pairDiagnostics" to pairDiagnosticsPayload,
                        "diagnostics" to mapOf(
                            "pairsTested" to candidatePairs.size,
                            "verifiedMatchEdges" to matchEdges.size,
                            "meanReprojectionErrorPx" to alignment.meanReprojectionErrorPx,
                            "loopClosureApplied" to alignment.loopClosureApplied,
                            "connectedComponentCount" to alignment.connectedComponentCount,
                            "detectorsUsed" to listOf("AKAZE(0.0005)", "ORB(2500)"),
                            "loadErrors" to loadErrorMessages
                        )
                    )
                } finally {
                    renderResult.equirectangularMat.release()
                }
            } finally {
                for (kp in akazeKps) kp.release()
                for (desc in akazeDescs) desc.release()
                for (kp in orbKps) kp.release()
                for (desc in orbDescs) desc.release()
            }
        } catch (t: Throwable) {
            return buildFailure(
                code = "STITCHER_EXCEPTION",
                stage = "processing",
                message = "Unexpected error during OpenCV stitching: ${t.message}",
                sourceCount = request.imagePaths.size,
                durationMs = System.currentTimeMillis() - startMs,
                diagnostics = mapOf("exceptionType" to t.javaClass.simpleName)
            )
        } finally {
            for (frame in loadedFrames) {
                frame.bgrMat.release()
            }
        }
    }

    private fun matchPairWithPool(
        detectorName: String,
        i: Int,
        j: Int,
        kpI: MatOfKeyPoint,
        descI: Mat,
        kpJ: MatOfKeyPoint,
        descJ: Mat,
        matcher: BFMatcher,
        width: Int,
        height: Int
    ): PairAttempt {
        val featA = kpI.rows()
        val featB = kpJ.rows()
        if (descI.empty() || descJ.empty() || descI.rows() < 12 || descJ.rows() < 12) {
            return PairAttempt(detectorName, featA, featB, 0, 0, 0.0, null)
        }

        val knnMatches = ArrayList<MatOfDMatch>()
        matcher.knnMatch(descI, descJ, knnMatches, 2)
        val goodMatches = ArrayList<DMatch>()
        for (pair in knnMatches) {
            val arr = pair.toArray()
            if (arr.size >= 2 && arr[0].distance < 0.75f * arr[1].distance) {
                goodMatches.add(arr[0])
            }
            pair.release()
        }
        if (goodMatches.size < 12) {
            return PairAttempt(detectorName, featA, featB, goodMatches.size, 0, 0.0, null)
        }

        val kpArrI = kpI.toArray()
        val kpArrJ = kpJ.toArray()
        val srcPtsArr = Array(goodMatches.size) { kpArrI[goodMatches[it].queryIdx].pt }
        val dstPtsArr = Array(goodMatches.size) { kpArrJ[goodMatches[it].trainIdx].pt }

        val srcMat = MatOfPoint2f(*srcPtsArr)
        val dstMat = MatOfPoint2f(*dstPtsArr)
        val inlierMask = Mat()
        val hMat = Calib3d.findHomography(srcMat, dstMat, Calib3d.RANSAC, 4.0, inlierMask)

        try {
            if (hMat.empty() || hMat.rows() != 3 || hMat.cols() != 3) {
                return PairAttempt(detectorName, featA, featB, goodMatches.size, 0, 0.0, null)
            }
            val hVals = DoubleArray(9)
            hMat.get(0, 0, hVals)
            val homography = SphericalMath.Mat3(hVals)

            val maskBytes = ByteArray(inlierMask.rows())
            if (inlierMask.rows() > 0) {
                inlierMask.get(0, 0, maskBytes)
            }
            val srcInliers = ArrayList<SphericalMath.Point2D>()
            val dstInliers = ArrayList<SphericalMath.Point2D>()
            for (mIdx in maskBytes.indices) {
                if (maskBytes[mIdx].toInt() != 0) {
                    srcInliers.add(SphericalMath.Point2D(srcPtsArr[mIdx].x, srcPtsArr[mIdx].y))
                    dstInliers.add(SphericalMath.Point2D(dstPtsArr[mIdx].x, dstPtsArr[mIdx].y))
                }
            }

            val inlierCount = srcInliers.size
            val inlierRatio = inlierCount.toDouble() / goodMatches.size
            val passesThreshold = (inlierCount >= 10 && inlierRatio >= 0.25) || inlierCount >= 18
            val wellConditioned = SphericalMath.isHomographyWellConditioned(homography, width, height)

            val edge = if (passesThreshold && wellConditioned) {
                SphericalMath.MatchEdge(
                    fromIndex = i,
                    toIndex = j,
                    homography = homography,
                    inlierCount = inlierCount,
                    inlierRatio = inlierRatio,
                    srcInliers = srcInliers,
                    dstInliers = dstInliers
                )
            } else {
                null
            }
            return PairAttempt(detectorName, featA, featB, goodMatches.size, inlierCount, inlierRatio, edge)
        } finally {
            srcMat.release()
            dstMat.release()
            inlierMask.release()
            hMat.release()
        }
    }

    private fun computeImuSeparation(
        idxA: Int,
        idxB: Int,
        yaws: List<Double>,
        pitches: List<Double>
    ): Double? {
        if (idxA !in yaws.indices || idxB !in yaws.indices ||
            idxA !in pitches.indices || idxB !in pitches.indices
        ) {
            return null
        }
        return SphericalMath.sphericalAngularSeparationDeg(
            yaws[idxA], pitches[idxA], yaws[idxB], pitches[idxB]
        )
    }

    private fun buildPairDiagnosticMap(
        diag: RawPairDiag,
        alignment: SphericalMath.GlobalAlignmentResult,
        maxAllowedErrPx: Double,
        priorFovDeg: Double
    ): Map<String, Any?> {
        val key = min(diag.localIndexA, diag.localIndexB) to max(diag.localIndexA, diag.localIndexB)
        val reprojErr = alignment.edgeReprojectionErrors[key]
        val visualAngle = alignment.edgeRotationAnglesDeg[key]
        val rotationalAccepted = diag.homographyAccepted && reprojErr != null &&
            reprojErr.isFinite() && reprojErr <= maxAllowedErrPx

        val imuSep = diag.imuAngularSepDeg
        val orientationDisagreement = if (rotationalAccepted && imuSep != null && visualAngle != null) {
            abs(visualAngle - imuSep) > 22.0
        } else {
            false
        }

        val (category, note) = when {
            rotationalAccepted && orientationDisagreement ->
                "incorrectOrientationEstimate" to
                    "Visual alignment succeeded (visual ${"%.1f".format(visualAngle)}°), but IMU reported ${"%.1f".format(imuSep)}° (possible gyro drift)."
            rotationalAccepted ->
                "aligned" to
                    "Aligned via ${diag.detector} (${diag.ransacInliers} inliers, ${(diag.inlierRatio * 100).roundToInt()}% ratio, err ${"%.1f".format(reprojErr)} px)."
            diag.featuresA < 60 || diag.featuresB < 60 ->
                "insufficientTexture" to
                    "Too few visual keypoints (${diag.featuresA} / ${diag.featuresB}); smooth wall or low-contrast surface."
            diag.homographyAccepted && reprojErr != null && reprojErr > maxAllowedErrPx ->
                "excessiveParallax" to
                    "2D homography matched (${diag.ransacInliers} inliers) but violated pure 3D rotation (err ${"%.1f".format(reprojErr)} px > ${"%.1f".format(maxAllowedErrPx)} px), indicating close-range parallax or camera translation."
            diag.descriptorMatches >= 18 && diag.inlierRatio < 0.25 ->
                "excessiveParallax" to
                    "Found ${diag.descriptorMatches} raw matches but only ${(diag.inlierRatio * 100).roundToInt()}% RANSAC inliers — likely close-range depth parallax or moving object."
            imuSep != null && imuSep > priorFovDeg * 0.82 ->
                "insufficientAngularOverlap" to
                    "Angular separation (~${"%.1f".format(imuSep)}°) leaves <18% overlap for ${"%.0f".format(priorFovDeg)}° HFOV."
            else ->
                "featureMatchingFailed" to
                    "Only ${diag.descriptorMatches} descriptor matches / ${diag.ransacInliers} inliers survived Lowe + RANSAC verification."
        }

        // Visual confidence ONLY (never inflated by IMU alone).
        val confidence = if (!rotationalAccepted) {
            0.0
        } else {
            val inlierScore = (diag.ransacInliers / 45.0).coerceIn(0.0, 1.0)
            val ratioScore = diag.inlierRatio.coerceIn(0.0, 1.0)
            val errScore = (1.0 - ((reprojErr ?: maxAllowedErrPx) / maxAllowedErrPx)).coerceIn(0.0, 1.0)
            (0.45 * inlierScore + 0.30 * ratioScore + 0.25 * errScore).coerceIn(0.0, 1.0)
        }

        return mapOf(
            "frameIndexA" to diag.origIndexA,
            "frameIndexB" to diag.origIndexB,
            "detectorUsed" to diag.detector,
            "featuresA" to diag.featuresA,
            "featuresB" to diag.featuresB,
            "descriptorMatches" to diag.descriptorMatches,
            "ransacInliers" to diag.ransacInliers,
            "inlierRatio" to diag.inlierRatio,
            "imuAngularSeparationDeg" to imuSep,
            "visualAngularSeparationDeg" to visualAngle,
            "estimatedOverlapConfidence" to confidence,
            "reprojectionErrorPx" to reprojErr,
            "aligned" to rotationalAccepted,
            "category" to category,
            "note" to note
        )
    }

    private fun buildCandidatePairs(
        loadedFrames: List<ImageIoHelper.LoadedFrame>,
        frameYawsDeg: List<Double>,
        framePitchesDeg: List<Double>,
        priorFovDeg: Double
    ): List<Pair<Int, Int>> {
        val n = loadedFrames.size
        val pairs = mutableListOf<Pair<Int, Int>>()
        if (n <= 18) {
            for (i in 0 until n) {
                for (j in i + 1 until n) {
                    pairs.add(i to j)
                }
            }
            return pairs
        }

        val added = HashSet<Long>()
        fun addPair(a: Int, b: Int) {
            val lo = min(a, b)
            val hi = max(a, b)
            if (lo == hi) return
            val key = (lo.toLong() shl 32) or hi.toLong()
            if (added.add(key)) pairs.add(lo to hi)
        }

        // Always include sequential neighbors, 2-hop, and wraparound closure.
        for (i in 0 until n) {
            addPair(i, (i + 1) % n)
            addPair(i, (i + 2) % n)
        }

        // Add any pair within plausible spherical FOV proximity using recorded IMU pose.
        val proximityDeg = max(65.0, priorFovDeg * 1.25)
        for (i in 0 until n) {
            for (j in i + 1 until n) {
                val sep = computeImuSeparation(
                    loadedFrames[i].index,
                    loadedFrames[j].index,
                    frameYawsDeg,
                    framePitchesDeg
                )
                if (sep != null && sep <= proximityDeg) {
                    addPair(i, j)
                }
            }
        }
        return pairs
    }

    private data class RenderResult(
        val equirectangularMat: Mat,
        val coverage: SphericalMath.CoverageMetrics,
        val wraparoundChecked: Boolean,
        val wraparoundMeanEdgeDiff: Double
    )

    private fun renderEquirectangularPanorama(
        frames: List<ImageIoHelper.LoadedFrame>,
        rotations: Map<Int, SphericalMath.Mat3>,
        focalLengthPx: Double,
        eqW: Int,
        eqH: Int
    ): RenderResult {
        val alignedIndices = rotations.keys.sorted()
        val pixelCount = eqW * eqH

        val cosTheta = DoubleArray(eqW)
        val sinTheta = DoubleArray(eqW)
        for (x in 0 until eqW) {
            val theta = ((x + 0.5) / eqW) * (2.0 * Math.PI) - Math.PI
            cosTheta[x] = cos(theta)
            sinTheta[x] = sin(theta)
        }
        val cosPhi = DoubleArray(eqH)
        val sinPhi = DoubleArray(eqH)
        for (y in 0 until eqH) {
            val phi = ((y + 0.5) / eqH) * Math.PI - (Math.PI * 0.5)
            cosPhi[y] = cos(phi)
            sinPhi[y] = sin(phi)
        }

        val meanLuma = DoubleArray(frames.size) { 128.0 }
        var globalLumaSum = 0.0
        for (idx in alignedIndices) {
            val meanScalar = Core.mean(frames[idx].bgrMat)
            val luma = 0.114 * meanScalar.`val`[0] +
                0.587 * meanScalar.`val`[1] +
                0.299 * meanScalar.`val`[2]
            meanLuma[idx] = max(16.0, luma)
            globalLumaSum += meanLuma[idx]
        }
        val targetLuma = globalLumaSum / alignedIndices.size
        val gains = DoubleArray(frames.size) { 1.0 }
        for (idx in alignedIndices) {
            gains[idx] = (targetLuma / meanLuma[idx]).coerceIn(0.80, 1.25)
        }

        val accB = FloatArray(pixelCount)
        val accG = FloatArray(pixelCount)
        val accR = FloatArray(pixelCount)
        val accW = FloatArray(pixelCount)
        val coverageMask = BooleanArray(pixelCount)

        val mapXData = FloatArray(pixelCount)
        val mapYData = FloatArray(pixelCount)
        val featherWeights = FloatArray(pixelCount)
        val warpedBytes = ByteArray(pixelCount * 3)
        val mapX = Mat(eqH, eqW, CvType.CV_32FC1)
        val mapY = Mat(eqH, eqW, CvType.CV_32FC1)
        val warped = Mat()

        try {
            for (idx in alignedIndices) {
                val frame = frames[idx]
                val src = frame.bgrMat
                val w = src.cols()
                val h = src.rows()
                val cx = w * 0.5
                val cy = h * 0.5
                val rMat = rotations[idx]!!
                val gain = gains[idx].toFloat()

                mapXData.fill(-1f)
                mapYData.fill(-1f)
                featherWeights.fill(0f)

                val m00 = rMat[0, 0]; val m01 = rMat[0, 1]; val m02 = rMat[0, 2]
                val m10 = rMat[1, 0]; val m11 = rMat[1, 1]; val m12 = rMat[1, 2]
                val m20 = rMat[2, 0]; val m21 = rMat[2, 1]; val m22 = rMat[2, 2]
                val invHalfW = 2.0 / w
                val invHalfH = 2.0 / h

                for (y in 0 until eqH) {
                    val cp = cosPhi[y]
                    val sp = sinPhi[y]
                    val rowOff = y * eqW
                    for (x in 0 until eqW) {
                        val dx = sinTheta[x] * cp
                        val dy = sp
                        val dz = cosTheta[x] * cp

                        val cz = m20 * dx + m21 * dy + m22 * dz
                        if (cz <= 0.08) continue

                        val cxRay = m00 * dx + m01 * dy + m02 * dz
                        val cyRay = m10 * dx + m11 * dy + m12 * dz
                        val u = focalLengthPx * (cxRay / cz) + cx
                        val v = focalLengthPx * (cyRay / cz) + cy

                        if (u >= 1.0 && u < w - 1.0 && v >= 1.0 && v < h - 1.0) {
                            val pIdx = rowOff + x
                            mapXData[pIdx] = u.toFloat()
                            mapYData[pIdx] = v.toFloat()
                            val wx = min(u, w - 1.0 - u) * invHalfW
                            val wy = min(v, h - 1.0 - v) * invHalfH
                            val edgeFactor = min(wx, wy).coerceIn(0.002, 1.0)
                            featherWeights[pIdx] = (edgeFactor * edgeFactor).toFloat()
                        }
                    }
                }

                mapX.put(0, 0, mapXData)
                mapY.put(0, 0, mapYData)
                Imgproc.remap(
                    src,
                    warped,
                    mapX,
                    mapY,
                    Imgproc.INTER_LINEAR,
                    Core.BORDER_CONSTANT,
                    Scalar(0.0, 0.0, 0.0)
                )
                warped.get(0, 0, warpedBytes)

                for (pIdx in 0 until pixelCount) {
                    val fw = featherWeights[pIdx]
                    if (fw <= 0f) continue
                    val bOff = pIdx * 3
                    val b = (warpedBytes[bOff].toInt() and 0xFF) * gain
                    val g = (warpedBytes[bOff + 1].toInt() and 0xFF) * gain
                    val r = (warpedBytes[bOff + 2].toInt() and 0xFF) * gain
                    accB[pIdx] += b * fw
                    accG[pIdx] += g * fw
                    accR[pIdx] += r * fw
                    accW[pIdx] += fw
                    coverageMask[pIdx] = true
                }
            }
        } finally {
            mapX.release()
            mapY.release()
            warped.release()
        }

        val outBytes = ByteArray(pixelCount * 3)
        for (pIdx in 0 until pixelCount) {
            val w = accW[pIdx]
            if (w > 0f) {
                val bOff = pIdx * 3
                outBytes[bOff] = (accB[pIdx] / w).roundToInt().coerceIn(0, 255).toByte()
                outBytes[bOff + 1] = (accG[pIdx] / w).roundToInt().coerceIn(0, 255).toByte()
                outBytes[bOff + 2] = (accR[pIdx] / w).roundToInt().coerceIn(0, 255).toByte()
            }
        }

        val outMat = Mat(eqH, eqW, CvType.CV_8UC3)
        outMat.put(0, 0, outBytes)

        val coverage = SphericalMath.analyzeCoverageMask(coverageMask, eqW, eqH)

        var seamRowsCovered = 0
        var seamDiffSum = 0.0
        for (y in 0 until eqH) {
            val leftIdx = y * eqW
            val rightIdx = leftIdx + (eqW - 1)
            if (coverageMask[leftIdx] && coverageMask[rightIdx]) {
                seamRowsCovered++
                val lOff = leftIdx * 3
                val rOff = rightIdx * 3
                val dB = abs((outBytes[lOff].toInt() and 0xFF) - (outBytes[rOff].toInt() and 0xFF))
                val dG = abs((outBytes[lOff + 1].toInt() and 0xFF) - (outBytes[rOff + 1].toInt() and 0xFF))
                val dR = abs((outBytes[lOff + 2].toInt() and 0xFF) - (outBytes[rOff + 2].toInt() and 0xFF))
                seamDiffSum += (dB + dG + dR) / 3.0
            }
        }
        val wraparoundChecked = seamRowsCovered >= max(8, (eqH * 0.10).roundToInt())
        val wraparoundMeanDiff = if (wraparoundChecked) seamDiffSum / seamRowsCovered else 255.0

        return RenderResult(
            equirectangularMat = outMat,
            coverage = coverage,
            wraparoundChecked = wraparoundChecked,
            wraparoundMeanEdgeDiff = wraparoundMeanDiff
        )
    }

    private fun buildFailure(
        code: String,
        stage: String,
        message: String,
        sourceCount: Int,
        failedIndices: List<Int> = emptyList(),
        durationMs: Long,
        diagnostics: Map<String, Any?> = emptyMap()
    ): Map<String, Any?> {
        return mapOf(
            "status" to "failed",
            "engineUsed" to "android_opencv_4.12_spherical_v2",
            "errorCode" to code,
            "errorStage" to stage,
            "errorMessage" to message,
            "sourceFrameCount" to sourceCount,
            "alignedFrameCount" to 0,
            "failedFrameIndices" to failedIndices,
            "processingDurationMs" to durationMs,
            "diagnostics" to diagnostics
        )
    }
}
