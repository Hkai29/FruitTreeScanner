import Foundation
import simd

struct PointCloudDenoisingStats: Equatable {
    let originalCount: Int
    let retainedCount: Int
    let meanNeighborDistance: Float
    let neighborDistanceStd: Float
    let threshold: Float

    var removedCount: Int {
        max(originalCount - retainedCount, 0)
    }

    var removalRatio: Float {
        guard originalCount > 0 else { return 0 }
        return Float(removedCount) / Float(originalCount)
    }
}

struct PointCloudDenoisingResult<Sample> {
    let samples: [Sample]
    let stats: PointCloudDenoisingStats
}

enum PointCloudDenoiser {

    static func statisticalOutlierRemoval(
        samples: [RendererPointSample],
        k: Int = 12,
        stdMultiplier: Float = 1.5
    ) -> [RendererPointSample] {
        statisticalOutlierRemovalDetailed(
            samples: samples,
            k: k,
            stdMultiplier: stdMultiplier
        ).samples
    }

    static func statisticalOutlierRemovalDetailed(
        samples: [RendererPointSample],
        k: Int = 12,
        stdMultiplier: Float = 1.5
    ) -> PointCloudDenoisingResult<RendererPointSample> {
        statisticalOutlierRemovalDetailed(
            samples: samples,
            k: k,
            stdMultiplier: stdMultiplier,
            scanConfidence: { $0.confidence },
            position: { $0.position }
        )
    }

    static func statisticalOutlierRemovalDetailed<Sample>(
        samples: [Sample],
        k: Int = 12,
        stdMultiplier: Float = 1.5,
        scanConfidence: ((Sample) -> Float)? = nil,
        position: (Sample) -> SIMD3<Float>
    ) -> PointCloudDenoisingResult<Sample> {
        guard k > 0, k < samples.count - 1, stdMultiplier.isFinite, stdMultiplier >= 0 else {
            return unchangedResult(samples: samples)
        }

        let positions = samples.map(position)
        let tree = KDTree(points: positions)

        var meanDistances = [Float](repeating: 0, count: samples.count)
        var globalSum: Double = 0

        for i in 0..<samples.count {
            let neighbors = tree.kNearest(center: positions[i], k: k + 1)
            var distSum: Float = 0
            var count = 0
            for j in neighbors where j != i {
                distSum += simd_distance(positions[i], positions[j])
                count += 1
                if count >= k { break }
            }
            let mean = count > 0 ? distSum / Float(count) : 0
            meanDistances[i] = mean
            globalSum += Double(mean)
        }

        let globalMean = Float(globalSum / Double(samples.count))

        var varianceSum: Double = 0
        for d in meanDistances {
            let diff = Double(d - globalMean)
            varianceSum += diff * diff
        }
        let globalStd = Float(sqrt(varianceSum / Double(samples.count)))

        let threshold = globalMean + stdMultiplier * globalStd

        // Only the renderer has confidence-bearing, metre-scale scan samples.
        // The subsequent fruit clustering pass intentionally keeps strict SOR.
        let restored: [Bool]?
        if let scanConfidence, k >= 2 {
            restored = supportedBranchPoints(
                positions: positions, tree: tree, meanDistances: meanDistances,
                threshold: threshold, k: k,
                confidence: { scanConfidence(samples[$0]) }
            )
        } else {
            restored = nil
        }

        var result: [Sample] = []
        result.reserveCapacity(samples.count)
        for i in 0..<samples.count {
            if meanDistances[i] <= threshold || restored?[i] == true {
                result.append(samples[i])
            }
        }
        return PointCloudDenoisingResult(
            samples: result,
            stats: PointCloudDenoisingStats(
                originalCount: samples.count,
                retainedCount: result.count,
                meanNeighborDistance: globalMean,
                neighborDistanceStd: globalStd,
                threshold: threshold
            )
        )
    }

    static func unchangedResult<Sample>(
        samples: [Sample]
    ) -> PointCloudDenoisingResult<Sample> {
        PointCloudDenoisingResult(
            samples: samples,
            stats: PointCloudDenoisingStats(
                originalCount: samples.count,
                retainedCount: samples.count,
                meanNeighborDistance: 0,
                neighborDistanceStd: 0,
                threshold: 0
            )
        )
    }
}

private extension PointCloudDenoiser {
    enum BranchSupport {
        // Scan coordinates are metres. At 5 mm per voxel these links span
        // at most seven cells. A lone neighbour or a one-sided tip is not enough.
        static let maxGap: Float = 0.035
        // ARKit high only: medium-confidence geometry keeps ordinary SOR.
        static let minimumConfidence: Float = 2
        static let minimumOpposition: Float = 0.80
        static let maxLengthRatio: Float = 2
        static let neighborLimit = 12
    }

    /// A rejected return needs roughly opposite support AND a continuous path
    /// to an original inlier. A detached line cannot bootstrap its own support.
    /// Store only reverse links from a supporting return to a supported centre.
    static func supportedBranchPoints(
        positions: [SIMD3<Float>], tree: KDTree, meanDistances: [Float],
        threshold: Float, k: Int, confidence: (Int) -> Float
    ) -> [Bool] {
        let gapSquared = BranchSupport.maxGap * BranchSupport.maxGap
        let ratioSquared = BranchSupport.maxLengthRatio * BranchSupport.maxLengthRatio
        let oppositionSquared = BranchSupport.minimumOpposition * BranchSupport.minimumOpposition
        var restored = [Bool](repeating: false, count: positions.count)
        var queue: [Int] = []
        var dependents: [Int: [Int]] = [:]
        var local: [(index: Int, delta: SIMD3<Float>, lengthSquared: Float)] = []
        let limit = min(k, BranchSupport.neighborLimit)
        local.reserveCapacity(limit)

        for i in positions.indices where meanDistances[i] > threshold {
            guard confidence(i) >= BranchSupport.minimumConfidence else { continue }
            local.removeAll(keepingCapacity: true)
            for j in tree.kNearest(center: positions[i], k: limit + 1) where j != i {
                let delta = positions[j] - positions[i]
                let lengthSquared = simd_length_squared(delta)
                guard lengthSquared > 0, lengthSquared <= gapSquared,
                      confidence(j) >= BranchSupport.minimumConfidence else { continue }
                local.append((j, delta, lengthSquared))
            }
            guard local.count >= 2 else { continue }
            var links: UInt16 = 0
            for a in local.indices {
                let u = local[a]
                for b in (a + 1)..<local.count {
                    let v = local[b]
                    let dot = simd_dot(u.delta, v.delta)
                    guard dot < 0,
                          dot * dot >= oppositionSquared * u.lengthSquared * v.lengthSquared,
                          max(u.lengthSquared, v.lengthSquared)
                            <= ratioSquared * min(u.lengthSquared, v.lengthSquared) else { continue }
                    links |= (1 << a) | (1 << b)
                }
            }
            for a in local.indices where links & (1 << a) != 0 {
                let j = local[a].index
                if meanDistances[j] <= threshold {
                    restored[i] = true
                    queue.append(i)
                    break
                }
                dependents[j, default: []].append(i)
            }
        }

        // Iterative traversal avoids recursion and input-order-dependent rescues.
        var cursor = 0
        while cursor < queue.count {
            let supporter = queue[cursor]
            cursor += 1
            guard let next = dependents[supporter] else { continue }
            for index in next where !restored[index] {
                restored[index] = true
                queue.append(index)
            }
        }
        return restored
    }
}
