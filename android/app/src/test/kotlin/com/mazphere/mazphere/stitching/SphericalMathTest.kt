package com.mazphere.mazphere.stitching

import org.junit.Assert.*
import org.junit.Test
import kotlin.math.abs

class SphericalMathTest {

    @Test
    fun projectToSO3_returnsOrthogonalUnitDeterminantMatrix() {
        val raw = SphericalMath.yawRotation(32.5)
        // Add mild projective distortion noise.
        val noisy = SphericalMath.Mat3(
            DoubleArray(9) { i -> raw.m[i] * 1.15 + if (i == 1) 0.03 else -0.01 }
        )
        val rot = SphericalMath.projectToSO3(noisy)
        val eye = rot * rot.transpose()

        assertEquals(1.0, rot.det(), 1e-6)
        for (r in 0 until 3) {
            for (c in 0 until 3) {
                val expected = if (r == c) 1.0 else 0.0
                assertEquals(expected, eye[r, c], 1e-6)
            }
        }
    }

    @Test
    fun logAndExpSO3_areInverses() {
        val r = SphericalMath.pitchRotation(22.0) * SphericalMath.yawRotation(-37.0)
        val w = SphericalMath.logSO3(r)
        val reconstructed = SphericalMath.expSO3(w)
        for (i in 0 until 9) {
            assertEquals(r.m[i], reconstructed.m[i], 1e-6)
        }
    }

    @Test
    fun solveGlobalRotations_recovers360RingWithLoopClosure() {
        val w = 640
        val h = 480
        val trueFov = 60.0
        val trueF = SphericalMath.focalLengthFromFov(w, trueFov)
        val k = SphericalMath.intrinsics(trueF, w * 0.5, h * 0.5)
        val kInv = SphericalMath.intrinsicsInv(trueF, w * 0.5, h * 0.5)

        val n = 12
        val trueRots = (0 until n).map { i -> SphericalMath.yawRotation(i * 30.0) }
        val edges = mutableListOf<SphericalMath.MatchEdge>()

        for (i in 0 until n) {
            val j = (i + 1) % n
            val relR = trueRots[j] * trueRots[i].transpose()
            val hMat = k * relR * kInv

            val srcPts = mutableListOf<SphericalMath.Point2D>()
            val dstPts = mutableListOf<SphericalMath.Point2D>()
            for (gx in 1..4) {
                for (gy in 1..4) {
                    val sx = w * (0.2 + gx * 0.14)
                    val sy = h * (0.2 + gy * 0.14)
                    val mapped = hMat.mulVec(sx, sy, 1.0)
                    if (mapped[2] > 0.1) {
                        srcPts.add(SphericalMath.Point2D(sx, sy))
                        dstPts.add(SphericalMath.Point2D(mapped[0] / mapped[2], mapped[1] / mapped[2]))
                    }
                }
            }
            edges.add(
                SphericalMath.MatchEdge(
                    fromIndex = i,
                    toIndex = j,
                    homography = hMat,
                    inlierCount = srcPts.size,
                    inlierRatio = 1.0,
                    srcInliers = srcPts,
                    dstInliers = dstPts
                )
            )
        }

        val solved = SphericalMath.solveGlobalRotations(
            frameCount = n,
            frameWidth = w,
            frameHeight = h,
            priorHorizontalFovDeg = 55.0,
            edges = edges
        )

        assertEquals(n, solved.alignedIndices.size)
        assertTrue(solved.failedIndices.isEmpty())
        assertTrue(solved.loopClosureApplied)
        assertTrue(
            "Focal length should converge near trueF ($trueF), got ${solved.focalLengthPx}",
            abs(solved.focalLengthPx - trueF) < trueF * 0.08
        )
        assertTrue(solved.meanReprojectionErrorPx < 2.0)
    }

    @Test
    fun analyzeCoverageMask_distinguishesFullVsPartialCoverage() {
        val w = 200
        val h = 100
        val bandOnly = BooleanArray(w * h) { idx ->
            val y = idx / w
            y in 25 until 75
        }
        val bandMetrics = SphericalMath.analyzeCoverageMask(bandOnly, w, h)
        assertEquals(360.0, bandMetrics.horizontalCoverageDeg, 1.0)
        assertEquals(90.0, bandMetrics.verticalCoverageDeg, 2.0)
        assertEquals(0.5, bandMetrics.missingAreaRatio, 0.01)

        val fullSphere = BooleanArray(w * h) { true }
        val fullMetrics = SphericalMath.analyzeCoverageMask(fullSphere, w, h)
        assertEquals(360.0, fullMetrics.horizontalCoverageDeg, 0.1)
        assertEquals(180.0, fullMetrics.verticalCoverageDeg, 0.1)
        assertEquals(0.0, fullMetrics.missingAreaRatio, 0.001)
    }
}
