package com.mazphere.mazphere.stitching

import kotlin.math.*

/**
 * Pure-Kotlin 3D spherical rotation and equirectangular projection mathematics.
 * Kept independent of Android/JNI types so every solver step is JVM unit-testable.
 */
object SphericalMath {

    data class Mat3(val m: DoubleArray) {
        init {
            require(m.size == 9) { "Mat3 requires 9 elements" }
        }

        operator fun get(r: Int, c: Int): Double = m[r * 3 + c]

        fun transpose(): Mat3 = Mat3(
            doubleArrayOf(
                m[0], m[3], m[6],
                m[1], m[4], m[7],
                m[2], m[5], m[8]
            )
        )

        operator fun times(other: Mat3): Mat3 {
            val out = DoubleArray(9)
            for (r in 0 until 3) {
                for (c in 0 until 3) {
                    out[r * 3 + c] =
                        this[r, 0] * other[0, c] +
                        this[r, 1] * other[1, c] +
                        this[r, 2] * other[2, c]
                }
            }
            return Mat3(out)
        }

        fun mulVec(x: Double, y: Double, z: Double): DoubleArray = doubleArrayOf(
            m[0] * x + m[1] * y + m[2] * z,
            m[3] * x + m[4] * y + m[5] * z,
            m[6] * x + m[7] * y + m[8] * z
        )

        fun det(): Double =
            m[0] * (m[4] * m[8] - m[5] * m[7]) -
            m[1] * (m[3] * m[8] - m[5] * m[6]) +
            m[2] * (m[3] * m[7] - m[4] * m[6])

        fun frobeniusNorm(): Double {
            var s = 0.0
            for (v in m) s += v * v
            return sqrt(s)
        }

        companion object {
            fun identity(): Mat3 = Mat3(
                doubleArrayOf(
                    1.0, 0.0, 0.0,
                    0.0, 1.0, 0.0,
                    0.0, 0.0, 1.0
                )
            )
        }
    }

    data class Point2D(val x: Double, val y: Double)

    data class MatchEdge(
        val fromIndex: Int,
        val toIndex: Int,
        val homography: Mat3,
        val inlierCount: Int,
        val inlierRatio: Double,
        val srcInliers: List<Point2D>,
        val dstInliers: List<Point2D>
    )

    data class RotationEdge(
        val fromIndex: Int,
        val toIndex: Int,
        val relRotation: Mat3,
        val inlierCount: Int,
        val reprojectionErrorPx: Double
    )

    data class GlobalAlignmentResult(
        val focalLengthPx: Double,
        val rotations: Map<Int, Mat3>,
        val alignedIndices: List<Int>,
        val failedIndices: List<Int>,
        val meanReprojectionErrorPx: Double,
        val loopClosureApplied: Boolean,
        val connectedComponentCount: Int = 0,
        val edgeReprojectionErrors: Map<Pair<Int, Int>, Double> = emptyMap(),
        val edgeRotationAnglesDeg: Map<Pair<Int, Int>, Double> = emptyMap()
    )

    data class CoverageMetrics(
        val horizontalCoverageDeg: Double,
        val verticalCoverageDeg: Double,
        val missingAreaRatio: Double,
        val minCoveredCol: Int,
        val maxCoveredCol: Int,
        val minCoveredRow: Int,
        val maxCoveredRow: Int
    )

    /** Builds camera intrinsic matrix K(f, cx, cy). */
    fun intrinsics(f: Double, cx: Double, cy: Double): Mat3 = Mat3(
        doubleArrayOf(
            f, 0.0, cx,
            0.0, f, cy,
            0.0, 0.0, 1.0
        )
    )

    /** Builds inverse camera intrinsic matrix K^{-1}(f, cx, cy). */
    fun intrinsicsInv(f: Double, cx: Double, cy: Double): Mat3 = Mat3(
        doubleArrayOf(
            1.0 / f, 0.0, -cx / f,
            0.0, 1.0 / f, -cy / f,
            0.0, 0.0, 1.0
        )
    )

    /** Computes focal length in pixels from image width and horizontal FOV (degrees). */
    fun focalLengthFromFov(widthPx: Int, horizontalFovDeg: Double): Double {
        val clampedFov = horizontalFovDeg.coerceIn(30.0, 120.0)
        return (widthPx * 0.5) / tan(Math.toRadians(clampedFov * 0.5))
    }

    /**
     * Checks whether a 3x3 homography is geometrically plausible for rotational camera motion
     * (no reflection, no severe collapse, and all 4 image corners keep positive projective depth).
     */
    fun isHomographyWellConditioned(h: Mat3, width: Int, height: Int): Boolean {
        val det = h.det()
        if (!det.isFinite() || abs(det) < 1e-8) return false

        val corners = listOf(
            Point2D(0.0, 0.0),
            Point2D(width.toDouble(), 0.0),
            Point2D(width.toDouble(), height.toDouble()),
            Point2D(0.0, height.toDouble())
        )
        var minW = Double.POSITIVE_INFINITY
        var maxW = Double.NEGATIVE_INFINITY
        for (c in corners) {
            val w = h[2, 0] * c.x + h[2, 1] * c.y + h[2, 2]
            if (!w.isFinite()) return false
            minW = min(minW, w)
            maxW = max(maxW, w)
        }
        // Corners should stay on the same side of the line at infinity.
        if (minW * maxW <= 0.0) return false
        if (abs(minW) < 0.05 * abs(maxW)) return false
        return true
    }

    /**
     * Projects any 3x3 matrix M onto its closest proper rotation matrix R in SO(3)
     * using polar decomposition (iterative Higham / Newton-Schulz orthogonalization),
     * guaranteeing R^T R = I and det(R) = +1.
     */
    fun projectToSO3(mat: Mat3): Mat3 {
        val norm = mat.frobeniusNorm()
        if (!norm.isFinite() || norm < 1e-12) return Mat3.identity()

        val scale = sqrt(3.0) / norm
        var r = Mat3(DoubleArray(9) { mat.m[it] * scale })
        if (r.det() < 0.0) {
            r = Mat3(DoubleArray(9) { -r.m[it] })
        }

        // Polar decomposition via damped Newton iteration: R_{k+1} = 0.5 * (R_k + (R_k^{-1})^T)
        for (iter in 0 until 12) {
            val invT = inverseTranspose(r) ?: break
            var maxDiff = 0.0
            val next = DoubleArray(9)
            for (i in 0 until 9) {
                next[i] = 0.5 * (r.m[i] + invT.m[i])
                maxDiff = max(maxDiff, abs(next[i] - r.m[i]))
            }
            r = Mat3(next)
            if (maxDiff < 1e-10) break
        }

        // Gram-Schmidt polish to guarantee exact orthonormality and det = +1.
        return gramSchmidtSO3(r)
    }

    private fun inverseTranspose(m: Mat3): Mat3? {
        val a = m[0, 0]; val b = m[0, 1]; val c = m[0, 2]
        val d = m[1, 0]; val e = m[1, 1]; val f = m[1, 2]
        val g = m[2, 0]; val h = m[2, 1]; val i = m[2, 2]

        val c00 = e * i - f * h
        val c01 = -(d * i - f * g)
        val c02 = d * h - e * g
        val c10 = -(b * i - c * h)
        val c11 = a * i - c * g
        val c12 = -(a * h - b * g)
        val c20 = b * f - c * e
        val c21 = -(a * f - c * d)
        val c22 = a * e - b * d

        val det = a * c00 + b * c01 + c * c02
        if (!det.isFinite() || abs(det) < 1e-12) return null
        val invDet = 1.0 / det
        // Cofactor matrix divided by det is ALREADY (M^{-1})^T.
        return Mat3(
            doubleArrayOf(
                c00 * invDet, c01 * invDet, c02 * invDet,
                c10 * invDet, c11 * invDet, c12 * invDet,
                c20 * invDet, c21 * invDet, c22 * invDet
            )
        )
    }

    private fun gramSchmidtSO3(m: Mat3): Mat3 {
        var r0 = doubleArrayOf(m[0, 0], m[0, 1], m[0, 2])
        var r1 = doubleArrayOf(m[1, 0], m[1, 1], m[1, 2])
        val n0 = sqrt(r0[0] * r0[0] + r0[1] * r0[1] + r0[2] * r0[2])
        if (n0 < 1e-12) return Mat3.identity()
        r0 = doubleArrayOf(r0[0] / n0, r0[1] / n0, r0[2] / n0)

        val dot01 = r0[0] * r1[0] + r0[1] * r1[1] + r0[2] * r1[2]
        r1 = doubleArrayOf(r1[0] - dot01 * r0[0], r1[1] - dot01 * r0[1], r1[2] - dot01 * r0[2])
        val n1 = sqrt(r1[0] * r1[0] + r1[1] * r1[1] + r1[2] * r1[2])
        if (n1 < 1e-12) return Mat3.identity()
        r1 = doubleArrayOf(r1[0] / n1, r1[1] / n1, r1[2] / n1)

        // r2 = r0 x r1 enforces det = +1.
        val r2 = doubleArrayOf(
            r0[1] * r1[2] - r0[2] * r1[1],
            r0[2] * r1[0] - r0[0] * r1[2],
            r0[0] * r1[1] - r0[1] * r1[0]
        )
        return Mat3(
            doubleArrayOf(
                r0[0], r0[1], r0[2],
                r1[0], r1[1], r1[2],
                r2[0], r2[1], r2[2]
            )
        )
    }

    /** Rodrigues logarithm SO(3) -> axis-angle vector w in R^3. */
    fun logSO3(r: Mat3): DoubleArray {
        val trace = (r[0, 0] + r[1, 1] + r[2, 2]).coerceIn(-1.0, 3.0)
        val cosTheta = ((trace - 1.0) * 0.5).coerceIn(-1.0, 1.0)
        val theta = acos(cosTheta)
        if (theta < 1e-7) {
            return doubleArrayOf(
                0.5 * (r[2, 1] - r[1, 2]),
                0.5 * (r[0, 2] - r[2, 0]),
                0.5 * (r[1, 0] - r[0, 1])
            )
        }
        val sinTheta = sin(theta)
        if (abs(sinTheta) < 1e-7) {
            // Near 180° rotation fallback.
            val wx = sqrt(max(0.0, (r[0, 0] + 1.0) * 0.5)) * theta
            val wy = sqrt(max(0.0, (r[1, 1] + 1.0) * 0.5)) * theta
            val wz = sqrt(max(0.0, (r[2, 2] + 1.0) * 0.5)) * theta
            return doubleArrayOf(wx, wy, wz)
        }
        val factor = theta / (2.0 * sinTheta)
        return doubleArrayOf(
            factor * (r[2, 1] - r[1, 2]),
            factor * (r[0, 2] - r[2, 0]),
            factor * (r[1, 0] - r[0, 1])
        )
    }

    /** Rodrigues exponential map R^3 -> SO(3). */
    fun expSO3(w: DoubleArray): Mat3 {
        val theta = sqrt(w[0] * w[0] + w[1] * w[1] + w[2] * w[2])
        if (theta < 1e-8) {
            return gramSchmidtSO3(
                Mat3(
                    doubleArrayOf(
                        1.0, -w[2], w[1],
                        w[2], 1.0, -w[0],
                        -w[1], w[0], 1.0
                    )
                )
            )
        }
        val kx = w[0] / theta
        val ky = w[1] / theta
        val kz = w[2] / theta
        val c = cos(theta)
        val s = sin(theta)
        val v = 1.0 - c

        return Mat3(
            doubleArrayOf(
                c + kx * kx * v, kx * ky * v - kz * s, kx * kz * v + ky * s,
                ky * kx * v + kz * s, c + ky * ky * v, ky * kz * v - kx * s,
                kz * kx * v - ky * s, kz * ky * v + kx * s, c + kz * kz * v
            )
        )
    }

    /** Evaluates mean reprojection error (px) of pure-rotation homography K * R * K^{-1}. */
    fun rotationalReprojectionError(
        relR: Mat3,
        f: Double,
        cx: Double,
        cy: Double,
        srcPts: List<Point2D>,
        dstPts: List<Point2D>
    ): Double {
        if (srcPts.isEmpty() || srcPts.size != dstPts.size) return Double.POSITIVE_INFINITY
        val k = intrinsics(f, cx, cy)
        val kInv = intrinsicsInv(f, cx, cy)
        val hRot = k * relR * kInv
        var sumErr = 0.0
        var count = 0
        for (idx in srcPts.indices) {
            val s = srcPts[idx]
            val d = dstPts[idx]
            val p = hRot.mulVec(s.x, s.y, 1.0)
            if (abs(p[2]) < 1e-6) return Double.POSITIVE_INFINITY
            val px = p[0] / p[2]
            val py = p[1] / p[2]
            sumErr += hypot(px - d.x, py - d.y)
            count++
        }
        return if (count == 0) Double.POSITIVE_INFINITY else sumErr / count
    }

    /**
     * Estimates optimal camera focal length + globally consistent 3D rotations R_i in SO(3)
     * across the largest connected component of verified pairwise matches, applying
     * iterative SO(3) Lie-algebra rotation averaging when cycles / 360° loop closure exist.
     */
    fun solveGlobalRotations(
        frameCount: Int,
        frameWidth: Int,
        frameHeight: Int,
        priorHorizontalFovDeg: Double,
        edges: List<MatchEdge>,
        maxAllowedReprojRatio: Double = 0.045
    ): GlobalAlignmentResult {
        val cx = frameWidth * 0.5
        val cy = frameHeight * 0.5
        val fPrior = focalLengthFromFov(frameWidth, priorHorizontalFovDeg)
        if (edges.isEmpty() || frameCount < 2) {
            return GlobalAlignmentResult(
                focalLengthPx = fPrior,
                rotations = emptyMap(),
                alignedIndices = emptyList(),
                failedIndices = (0 until frameCount).toList(),
                meanReprojectionErrorPx = Double.POSITIVE_INFINITY,
                loopClosureApplied = false
            )
        }

        // 1. Optimize focal length over realistic smartphone lens bounds around fPrior.
        val minF = focalLengthFromFov(frameWidth, 105.0)
        val maxF = focalLengthFromFov(frameWidth, 35.0)
        val searchLow = max(minF, fPrior * 0.65)
        val searchHigh = min(maxF, fPrior * 1.45)

        var bestF = fPrior.coerceIn(minF, maxF)
        var bestScore = Double.POSITIVE_INFINITY
        val steps = 48
        for (s in 0..steps) {
            val candF = searchLow + (searchHigh - searchLow) * (s.toDouble() / steps)
            val k = intrinsics(candF, cx, cy)
            val kInv = intrinsicsInv(candF, cx, cy)
            var weightedErr = 0.0
            var totalWeight = 0.0
            for (edge in edges) {
                val relR = projectToSO3(kInv * edge.homography * k)
                val err = rotationalReprojectionError(
                    relR, candF, cx, cy, edge.srcInliers, edge.dstInliers
                )
                if (err.isFinite()) {
                    // Trimmed Huber-like contribution avoids one noisy edge dominating focal search.
                    val clampedErr = min(err, frameWidth * 0.1)
                    weightedErr += clampedErr * edge.inlierCount
                    totalWeight += edge.inlierCount
                }
            }
            if (totalWeight > 0.0) {
                // Gentle prior regularization prevents drift on noisy pairs while letting clean visual geometry dominate.
                val priorPenalty = abs(candF - fPrior) / fPrior * 0.25
                val score = (weightedErr / totalWeight) + priorPenalty
                if (score < bestScore) {
                    bestScore = score
                    bestF = candF
                }
            }
        }

        // 2. Decompose each edge into R_{i->j} and filter high-error edges.
        val kBest = intrinsics(bestF, cx, cy)
        val kBestInv = intrinsicsInv(bestF, cx, cy)
        val maxAllowedErrPx = max(frameWidth, frameHeight) * maxAllowedReprojRatio
        val validEdges = mutableListOf<RotationEdge>()
        val edgeReprojMap = HashMap<Pair<Int, Int>, Double>()
        val edgeAngleMap = HashMap<Pair<Int, Int>, Double>()

        for (edge in edges) {
            val relR = projectToSO3(kBestInv * edge.homography * kBest)
            val err = rotationalReprojectionError(
                relR, bestF, cx, cy, edge.srcInliers, edge.dstInliers
            )
            val key = min(edge.fromIndex, edge.toIndex) to max(edge.fromIndex, edge.toIndex)
            edgeReprojMap[key] = err
            edgeAngleMap[key] = rotationAngleDeg(relR)
            if (err.isFinite() && err <= maxAllowedErrPx) {
                validEdges.add(
                    RotationEdge(
                        fromIndex = edge.fromIndex,
                        toIndex = edge.toIndex,
                        relRotation = relR,
                        inlierCount = edge.inlierCount,
                        reprojectionErrorPx = err
                    )
                )
            }
        }

        if (validEdges.isEmpty()) {
            return GlobalAlignmentResult(
                focalLengthPx = bestF,
                rotations = emptyMap(),
                alignedIndices = emptyList(),
                failedIndices = (0 until frameCount).toList(),
                meanReprojectionErrorPx = Double.POSITIVE_INFINITY,
                loopClosureApplied = false,
                connectedComponentCount = frameCount,
                edgeReprojectionErrors = edgeReprojMap,
                edgeRotationAnglesDeg = edgeAngleMap
            )
        }

        // 3. Build undirected adjacency list (storing directed relative rotations both ways).
        val adj = HashMap<Int, MutableList<Pair<Int, RotationEdge>>>()
        for (e in validEdges) {
            adj.getOrPut(e.fromIndex) { mutableListOf() }.add(e.toIndex to e)
            val rev = RotationEdge(
                fromIndex = e.toIndex,
                toIndex = e.fromIndex,
                relRotation = e.relRotation.transpose(),
                inlierCount = e.inlierCount,
                reprojectionErrorPx = e.reprojectionErrorPx
            )
            adj.getOrPut(e.toIndex) { mutableListOf() }.add(e.fromIndex to rev)
        }

        // 4. Find largest connected component and total component count (including isolated nodes).
        val visitedGlobal = HashSet<Int>()
        var largestComponent = emptyList<Int>()
        var componentCount = 0
        for (node in 0 until frameCount) {
            if (node in visitedGlobal) continue
            componentCount++
            val comp = mutableListOf<Int>()
            val queue = ArrayDeque<Int>()
            queue.add(node)
            visitedGlobal.add(node)
            while (queue.isNotEmpty()) {
                val curr = queue.removeFirst()
                comp.add(curr)
                for ((nbr, _) in adj[curr].orEmpty()) {
                    if (visitedGlobal.add(nbr)) queue.add(nbr)
                }
            }
            if (comp.size > largestComponent.size) {
                largestComponent = comp
            }
        }

        if (largestComponent.size < 2) {
            return GlobalAlignmentResult(
                focalLengthPx = bestF,
                rotations = emptyMap(),
                alignedIndices = emptyList(),
                failedIndices = (0 until frameCount).toList(),
                meanReprojectionErrorPx = Double.POSITIVE_INFINITY,
                loopClosureApplied = false,
                connectedComponentCount = componentCount,
                edgeReprojectionErrors = edgeReprojMap,
                edgeRotationAnglesDeg = edgeAngleMap
            )
        }

        val compSet = largestComponent.toSet()
        // Pick anchor frame: highest connectivity, breaking ties toward middle frame.
        val anchor = largestComponent.maxWith(
            compareBy<Int> { adj[it]?.size ?: 0 }
                .thenBy { -abs(it - frameCount / 2) }
        )

        // 5. Propagate rotations along maximum-inlier spanning tree (Prim's algorithm).
        val rotations = HashMap<Int, Mat3>()
        rotations[anchor] = Mat3.identity()
        val inTree = hashSetOf(anchor)
        var treeEdgeCount = 0

        while (inTree.size < compSet.size) {
            var bestEdge: RotationEdge? = null
            var bestWeight = -1.0
            for (u in inTree) {
                for ((v, edge) in adj[u].orEmpty()) {
                    if (v in compSet && v !in inTree) {
                        val w = edge.inlierCount / (1.0 + edge.reprojectionErrorPx)
                        if (w > bestWeight) {
                            bestWeight = w
                            bestEdge = edge
                        }
                    }
                }
            }
            val chosen = bestEdge ?: break
            val rFrom = rotations[chosen.fromIndex]!!
            // R_to = R_{from->to} * R_from
            rotations[chosen.toIndex] = projectToSO3(chosen.relRotation * rFrom)
            inTree.add(chosen.toIndex)
            treeEdgeCount++
        }

        // 6. Iterative SO(3) Lie-algebra rotation averaging if cycle / loop edges exist.
        val compEdges = validEdges.filter { it.fromIndex in compSet && it.toIndex in compSet }
        val hasCycles = compEdges.size > treeEdgeCount
        if (hasCycles) {
            for (iter in 0 until 15) {
                val updates = HashMap<Int, Mat3>()
                for (i in compSet) {
                    if (i == anchor) continue
                    val rI = rotations[i] ?: continue
                    val rIT = rI.transpose()
                    var wx = 0.0
                    var wy = 0.0
                    var wz = 0.0
                    var totalW = 0.0
                    for ((nbr, edge) in adj[i].orEmpty()) {
                        if (nbr !in compSet) continue
                        val rNbr = rotations[nbr] ?: continue
                        // edge is i -> nbr, so predicted R_i = R_{nbr->i} * R_nbr = edge.relRotation^T * R_nbr
                        val predictedRi = edge.relRotation.transpose() * rNbr
                        val errMat = predictedRi * rIT
                        val omega = logSO3(errMat)
                        val w = edge.inlierCount.toDouble() / (1.0 + edge.reprojectionErrorPx)
                        wx += omega[0] * w
                        wy += omega[1] * w
                        wz += omega[2] * w
                        totalW += w
                    }
                    if (totalW > 0.0) {
                        val step = doubleArrayOf(
                            0.5 * wx / totalW,
                            0.5 * wy / totalW,
                            0.5 * wz / totalW
                        )
                        updates[i] = projectToSO3(expSO3(step) * rI)
                    }
                }
                rotations.putAll(updates)
            }
        }

        val alignedSorted = rotations.keys.sorted()
        val failedSorted = (0 until frameCount).filter { it !in rotations }
        val meanErr = compEdges.map { it.reprojectionErrorPx }.average()

        return GlobalAlignmentResult(
            focalLengthPx = bestF,
            rotations = rotations,
            alignedIndices = alignedSorted,
            failedIndices = failedSorted,
            meanReprojectionErrorPx = if (meanErr.isFinite()) meanErr else 0.0,
            loopClosureApplied = hasCycles,
            connectedComponentCount = componentCount,
            edgeReprojectionErrors = edgeReprojMap,
            edgeRotationAnglesDeg = edgeAngleMap
        )
    }

    /** Returns the scalar 3D rotation angle (degrees) represented by rotation matrix [r]. */
    fun rotationAngleDeg(r: Mat3): Double {
        val w = logSO3(r)
        val rad = sqrt(w[0] * w[0] + w[1] * w[1] + w[2] * w[2])
        return Math.toDegrees(rad)
    }

    /** Great-circle angular separation (degrees) between two (yaw, pitch) poses. */
    fun sphericalAngularSeparationDeg(
        yaw1Deg: Double,
        pitch1Deg: Double,
        yaw2Deg: Double,
        pitch2Deg: Double
    ): Double {
        val y1 = Math.toRadians(yaw1Deg)
        val p1 = Math.toRadians(pitch1Deg)
        val y2 = Math.toRadians(yaw2Deg)
        val p2 = Math.toRadians(pitch2Deg)
        val dot = (
            cos(p1) * sin(y1) * cos(p2) * sin(y2) +
            sin(p1) * sin(p2) +
            cos(p1) * cos(y1) * cos(p2) * cos(y2)
        ).coerceIn(-1.0, 1.0)
        return Math.toDegrees(acos(dot))
    }

    /**
     * Computes equirectangular angular coverage and blank area ratio from a boolean coverage mask
     * of size [width] x [height] (row-major).
     */
    fun analyzeCoverageMask(mask: BooleanArray, width: Int, height: Int): CoverageMetrics {
        require(mask.size == width * height) { "Mask length must equal width * height" }
        val colHasPixel = BooleanArray(width)
        val rowHasPixel = BooleanArray(height)
        var coveredPixels = 0
        var minCol = width
        var maxCol = -1
        var minRow = height
        var maxRow = -1

        for (y in 0 until height) {
            val rowOff = y * width
            for (x in 0 until width) {
                if (mask[rowOff + x]) {
                    coveredPixels++
                    colHasPixel[x] = true
                    rowHasPixel[y] = true
                    if (x < minCol) minCol = x
                    if (x > maxCol) maxCol = x
                    if (y < minRow) minRow = y
                    if (y > maxRow) maxRow = y
                }
            }
        }

        val coveredCols = colHasPixel.count { it }
        val coveredRows = rowHasPixel.count { it }
        val horizDeg = (coveredCols.toDouble() / width) * 360.0
        val vertDeg = (coveredRows.toDouble() / height) * 180.0
        val missingRatio = 1.0 - (coveredPixels.toDouble() / (width * height))

        return CoverageMetrics(
            horizontalCoverageDeg = horizDeg,
            verticalCoverageDeg = vertDeg,
            missingAreaRatio = missingRatio.coerceIn(0.0, 1.0),
            minCoveredCol = if (maxCol >= 0) minCol else 0,
            maxCoveredCol = if (maxCol >= 0) maxCol else 0,
            minCoveredRow = if (maxRow >= 0) minRow else 0,
            maxCoveredRow = if (maxRow >= 0) maxRow else 0
        )
    }

    /** Builds a world-to-camera yaw rotation matrix (positive yaw = camera turned right). */
    fun yawRotation(yawDeg: Double): Mat3 {
        val rad = Math.toRadians(yawDeg)
        val c = cos(rad)
        val s = sin(rad)
        return Mat3(
            doubleArrayOf(
                c, 0.0, -s,
                0.0, 1.0, 0.0,
                s, 0.0, c
            )
        )
    }

    /** Builds a world-to-camera pitch rotation matrix (positive pitch = camera tilted up). */
    fun pitchRotation(pitchDeg: Double): Mat3 {
        val rad = Math.toRadians(pitchDeg)
        val c = cos(rad)
        val s = sin(rad)
        return Mat3(
            doubleArrayOf(
                1.0, 0.0, 0.0,
                0.0, c, s,
                0.0, -s, c
            )
        )
    }
}
