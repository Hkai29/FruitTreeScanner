import Foundation

/// Separate CPU ring for the standalone debug recorder. It never accesses a
/// production renderer or marks an in-flight GPU ticket as complete.
final class RawDepthReplay {
    /// Pixel-centre convention, independent of the production coverage path.
    /// Map the centre of a depth texel to a zero-centred image pixel index.
    static func imagePixel(_ index: Int, source: Int, target: Float) -> Float {
        guard source > 0, index >= 0, index < source,
              target.isFinite, target > 0 else { return .nan }
        return (Float(index) + 0.5) * (target / Float(source)) - 0.5
    }

    struct Report {
        let sweep: (narrow: Int, wide: Int)?
        let regions: [RegionCount]
        let rawCount: Int
        let winnerSlots: [Int]
        let strictSlots: Set<Int>
        let proposedSlots: Set<Int>
        let confirmedSlots: Set<Int>
        var retainedSlots: Set<Int> { strictSlots.union(confirmedSlots) }
    }

    private let lock = NSLock()
    private let ledger: ViewLedger
    private let capacity: Int
    private let budget: Int
    private let invalid = ParticleUniforms(position: .zero, color: .zero, confidence: 0)
    private var particles: [ParticleUniforms]
    private var lastTime: TimeInterval?
    private var open = true

    init(capacity: Int, budget: Int) {
        precondition((1...512_000).contains(capacity) && (1...120_000).contains(budget))
        self.capacity = capacity
        self.budget = budget
        ledger = ViewLedger(capacity: capacity, maxPending: 1, maxProposals: budget)
        particles = Array(repeating: invalid, count: capacity)
    }

    func reset() {
        lock.lock()
        defer { lock.unlock() }
        open = ledger.reset()
        lastTime = nil
        particles = Array(repeating: invalid, count: capacity)
    }

    /// Input is one synchronous, already-unprojected raw depth frame. Bad
    /// returns consume their slots but never enter sampling or witness lookup.
    @discardableResult
    func append(view: ViewLedger.View, points: [ViewLedger.Return]) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard open, view.trusted, view.timestamp.isFinite, view.timestamp >= 0,
              lastTime.map({ view.timestamp > $0 }) ?? true,
              view.camera.x.isFinite, view.camera.y.isFinite, view.camera.z.isFinite,
              !points.isEmpty, points.count <= capacity,
              let id = ledger.readyIdentity(),
              let ticket = ledger.reserve(start: id.next, length: points.count, view: view) else {
            open = false
            return false
        }
        for (offset, point) in points.enumerated() {
            let slot = (id.next + offset) % capacity
            let p = point.position
            guard point.confidence == 1 || point.confidence == 2,
                  Int32(exactly: floor(p.x * 200)) != nil,
                  Int32(exactly: floor(p.y * 200)) != nil,
                  Int32(exactly: floor(p.z * 200)) != nil,
                  p.x*p.x + p.y*p.y + p.z*p.z > 0.000001 else {
                particles[slot] = invalid
                continue
            }
            particles[slot] = ParticleUniforms(position: p, color: .zero, confidence: point.confidence)
        }
        // The only writer is the synchronous CPU copy above, protected by lock.
        // No asynchronous callbacks can publish a partial frame.
        open = ledger.complete(ticket, succeeded: true)
        lastTime = view.timestamp
        return open
    }

    private func winners(_ id: ViewLedger.Identity) -> [RendererPointSample] {
        RendererPointCloudSnapshot.makeFilteredSamples(
            particlesBuffer: particles, currentPointCount: id.count,
            currentPointIndex: id.next, maxPoints: capacity, voxelSize: 0.005,
            confidenceThreshold: 1, inputSampleLimit: budget
        )
    }

    /// Internal test observation only. Slot IDs are never logged or serialized.
    func winnerSlots() -> [Int]? {
        lock.lock()
        defer { lock.unlock() }
        guard open, let id = ledger.readyIdentity() else { return nil }
        return winners(id).map(\.slot)
    }

    /// Freeze once. A missing/failed ledger does not authorize any recovery.
    /// Calling reset starts an entirely new generation.
    func finish(regions: RegionFrame? = nil, sensitivity: Bool = false) -> Report? {
        lock.lock()
        defer { lock.unlock() }
        guard open, let id = ledger.readyIdentity(), id.count > 0 else { return nil }
        open = false
        let samples = winners(id)
        guard !samples.isEmpty else { return nil }
        var extra = Set<Int>()
        let geometry = PointCloudDenoiser.statisticalOutlierRemovalDetailed(
            samples: samples, didRestore: { extra.insert($0.slot) },
            scanConfidence: { $0.confidence }, position: { $0.position }
        )
        let strict = Set(geometry.samples.map(\.slot)).subtracting(extra)
        var nearby = Set<Int>(), wide = Set<Int>()
        let observe: ((Int, Float) -> Void)? = sensitivity ? { slot, d2 in
            wide.insert(slot)
            if d2 <= Float(0.003) * Float(0.003) { nearby.insert(slot) }
        } : nil
        guard let confirmed = ledger.corroborated(expected: id, proposals: extra, observeNearest: observe, read: { slot in
            let value = self.particles[slot]
            guard value.confidence == 2 else { return nil }
            return ViewLedger.Return(position: value.position, confidence: value.confidence)
        }) else { return nil }
        var counts = [RegionCount]()
        if let frame = regions {
            guard frame.valid else { return nil }
            counts = Array(repeating: RegionCount(), count: 2)
            for sample in samples {
                guard let i = frame.index(sample.position) else { continue }
                counts[i].winners += 1
                if nearby.contains(sample.slot) { counts[i].supported3 += 1 }
                if wide.contains(sample.slot) { counts[i].supported8 += 1 }
                if strict.contains(sample.slot) { counts[i].strict += 1 }
                if extra.contains(sample.slot) { counts[i].proposed += 1 }
                if confirmed.contains(sample.slot) { counts[i].supported += 1 }
            }
        }
        return Report(sweep: sensitivity ? (nearby.count, wide.count) : nil, regions: counts, rawCount: id.count, winnerSlots: samples.map(\.slot),
                      strictSlots: strict, proposedSlots: extra, confirmedSlots: confirmed)
    }
}

struct RegionCount {
    // Only populated for an explicit sensitivity run.
    var supported3 = 0, supported8 = 0
    var winners = 0, strict = 0, proposed = 0, supported = 0
    var retained: Int { strict + supported }
}

// First accepted pose. Axes are columns of camera-to-world, NOT screen axes.
struct RegionFrame {
    typealias V = SIMD3<Float>
    let origin: V, right: V, up: V, back: V
    private func dot(_ a: V, _ b: V) -> Float {
        a.x*b.x + a.y*b.y + a.z*b.z
    }
    var valid: Bool {
        let cross = V(right.y*up.z-right.z*up.y, right.z*up.x-right.x*up.z,
                      right.x*up.y-right.y*up.x)
        return origin.x.isFinite && origin.y.isFinite && origin.z.isFinite &&
            [right, up, back].allSatisfy { abs(dot($0,$0)-1) < 0.0001 } &&
            abs(dot(right,up)) < 0.0001 && abs(dot(right,back)) < 0.0001 &&
            abs(dot(up,back)) < 0.0001 && dot(cross,back) > 0.9998
    }
    func local(_ p: V) -> V {
        let d = p - origin
        return V(dot(d,right), dot(d,up), dot(d,back))
    }
    func index(_ p: V) -> Int? {
        let q = local(p)
        // Closed faces with one micrometre floating-point tolerance.
        guard abs(q.y) <= 0.200001, abs(q.z+1) <= 0.080001,
              abs(abs(q.x)-0.15) <= 0.080001 else { return nil }
        return q.x < 0 ? 0 : 1
    }
}
