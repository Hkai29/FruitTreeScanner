import Foundation

/// CPU-only experiment. Not connected to the live renderer, PLY, or yield.
final class ViewLedger {
    struct View {
        let timestamp: TimeInterval
        let camera: SIMD3<Float>
        /// Normal tracking, stable world origin and an independent raw depth capture.
        /// Smoothed-only, invalid tracking and unknown depth origins must pass false.
        let trusted: Bool
    }

    struct Return {
        let position: SIMD3<Float>
        let confidence: Float
    }

    struct Ticket: Hashable {
        fileprivate let epoch: UUID
        fileprivate let revision: UInt64
    }

    struct Identity: Equatable {
        fileprivate let epoch: UUID
        let revision: UInt64
        let count: Int
        let next: Int
    }

    private struct Span {
        var start: Int
        var count: Int
        let view: View
    }

    private let lock = NSLock()
    private let capacity: Int
    private let maxRanges: Int
    private let maxPending: Int
    private let maxProposals: Int
    private var epoch = UUID()
    private var revision: UInt64 = 0
    private var count = 0
    private var next = 0
    private var tracked = 0
    private var lastTimestamp: TimeInterval = 0
    private var spans: [Span] = []
    private var pending: Set<Ticket> = []
    private var failed = false
    private var reading = false

    init(capacity: Int, maxRanges: Int = 512, maxPending: Int = 3, maxProposals: Int = 120_000) {
        precondition((1...3_000_000).contains(capacity))
        precondition((1...4096).contains(maxRanges) && (1...32).contains(maxPending))
        precondition((1...240_000).contains(maxProposals))
        self.capacity = capacity
        self.maxRanges = maxRanges
        self.maxPending = maxPending
        self.maxProposals = maxProposals
    }

    /// A failed reservation means the owner MUST NOT encode the write.
    /// Serialize reservations in actual submission order on one Metal queue.
    func reserve(start: Int, length: Int, view: View) -> Ticket? {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, !reading, start == next, length > 0, length <= capacity,
              pending.count < maxPending, revision < UInt64.max else { return nil }

        guard view.timestamp.isFinite, view.timestamp >= lastTimestamp else {
            // A backwards clock may signal a restarted tracking session.
            // Never let a new world corroborate an older coordinate system.
            failed = true
            return nil
        }
        lastTimestamp = view.timestamp

        // Tracked spans are always a suffix of the ring's chronological contents.
        // Partial overwrite trims only the oldest prefix, even across slot zero.
        var overwritten = max(0, tracked + length - capacity)
        while overwritten > 0 {
            let drop = min(overwritten, spans[0].count)
            spans[0].start = (spans[0].start + drop) % capacity
            spans[0].count -= drop
            if spans[0].count == 0 { spans.removeFirst() }
            overwritten -= drop
            tracked -= drop
        }
        if spans.count == maxRanges {
            tracked -= spans.removeFirst().count   // unknown slots never corroborate
        }
        spans.append(Span(start: start, count: length, view: view))
        tracked += length
        count = min(capacity, count + length)
        next = (start + length) % capacity
        revision += 1
        let ticket = Ticket(epoch: epoch, revision: revision)
        pending.insert(ticket)
        return ticket
    }

    /// Resolve once, before signalling a renderer drain permit. An encoding
    /// failure, cancelled submission or failed GPU command poisons this epoch.
    @discardableResult
    func complete(_ ticket: Ticket, succeeded: Bool) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pending.remove(ticket) != nil else { return false }
        if !succeeded { failed = true }
        return true
    }

    @discardableResult
    func reset() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard pending.isEmpty, !reading else { return false }
        epoch = UUID()
        revision = 0
        count = 0
        next = 0
        tracked = 0
        lastTimestamp = 0
        failed = false
        spans.removeAll(keepingCapacity: true)
        return true
    }

    private var identity: Identity {
        Identity(epoch: epoch, revision: revision, count: count, next: next)
    }

    /// Only after the owning renderer has stopped submission and drained the GPU.
    func readyIdentity() -> Identity? {
        lock.lock()
        defer { lock.unlock() }
        guard !failed, !reading, pending.isEmpty else { return nil }
        return identity
    }

    /// Returns only high-confidence corroborated winner slots. nil means no
    /// restoration is permissible. Existing strict SOR survivors are not proposals.
    /// The caller must use a stopped, immutable buffer matching expected.
    func corroborated(
        expected: Identity, proposals: Set<Int>,
        observeNearest: ((Int, Float) -> Void)? = nil, read: (Int) -> Return?
    ) -> Set<Int>? {
        lock.lock()
        guard !failed, !reading, pending.isEmpty, expected == identity,
              proposals.count <= maxProposals,
              proposals.allSatisfy({ $0 >= 0 && $0 < capacity }) else {
            lock.unlock()
            return nil
        }
        reading = true
        let frozen = spans
        lock.unlock()
        defer {
            lock.lock()
            reading = false
            lock.unlock()
        }
        guard !proposals.isEmpty else { return [] }

        // One proposed renderer winner per 5 mm cell. No full raw cloud copy.
        typealias Anchor = (slot: Int, point: SIMD3<Float>, view: View)
        var anchors: [SIMD3<Int32>: Anchor] = [:]
        anchors.reserveCapacity(proposals.count)
        for span in frozen where Self.reliable(span.view) {
            for offset in 0..<span.count {
                let slot = (span.start + offset) % capacity
                guard proposals.contains(slot), let p = read(slot),
                      let cell = Self.cell(p) else { continue }
                guard anchors[cell] == nil else { return nil }
                anchors[cell] = (slot, p.position, span.view)
            }
        }
        guard !anchors.isEmpty else { return [] }

        let sweep = observeNearest != nil
        let search = sweep ? Self.wideOffsets : Self.offsets
        let limit: Float = sweep ? 0.008 : Self.radius
        var confirmed = Set<Int>()
        // Search adjacent cells too: the two readings can straddle a boundary.
        // Use raw returns BEFORE sampling or voxel deduplication discards repeats.
        for span in frozen where Self.reliable(span.view) {
            for offset in 0..<span.count {
                let slot = (span.start + offset) % capacity
                guard let other = read(slot), let cell = Self.cell(other) else { continue }
                // A witness may support only its closest eligible proposal.
                // Keep already matched anchors in the search so repeated
                // observations cannot spill over to their neighbours.
                var best: Int?
                var bestDistance = Float.infinity
                for delta in search {
                    guard let a = anchors[cell &+ delta], a.slot != slot else { continue }
                    let d = Self.squared(other.position - a.point)
                    guard d <= limit * limit, d < bestDistance,
                          Self.separated(a.view, span.view, at: a.point) else { continue }
                    best = a.slot   // Equal distances use fixed cell traversal order.
                    bestDistance = d
                }
                if let best {
                    observeNearest?(best, bestDistance)
                    guard bestDistance <= Self.radius * Self.radius else { continue }
                    confirmed.insert(best)
                    if !sweep && confirmed.count == anchors.count { return confirmed }
                }
            }
        }
        return confirmed
    }

    private static let radius: Float = 0.005
    private static let offsets: [SIMD3<Int32>] = {
        var result: [SIMD3<Int32>] = []
        for x: Int32 in -1...1 {
            for y: Int32 in -1...1 {
                for z: Int32 in -1...1 { result.append(SIMD3(x, y, z)) }
            }
        }
        return result
    }()

    // 8 mm spans up to two 5 mm cells. Keep inner tie ordering unchanged.
    private static let wideOffsets: [SIMD3<Int32>] = {
        var result = offsets
        for x: Int32 in -2...2 {
            for y: Int32 in -2...2 {
                for z: Int32 in -2...2 where max(abs(x),abs(y),abs(z)) == 2 {
                    result.append(SIMD3(x,y,z))
                }
            }
        }
        return result
    }()

    private static func cell(_ hit: Return) -> SIMD3<Int32>? {
        let p = hit.position
        guard hit.confidence == 2, squared(p) > 0.000001,
              let x = Int32(exactly: floor(p.x * 200)),
              let y = Int32(exactly: floor(p.y * 200)),
              let z = Int32(exactly: floor(p.z * 200)) else { return nil }
        return SIMD3(x, y, z)
    }

    private static func reliable(_ view: View) -> Bool {
        view.trusted && view.timestamp.isFinite && view.timestamp >= 0
            && squared(view.camera).isFinite
    }

    private static func squared(_ p: SIMD3<Float>) -> Float {
        p.x * p.x + p.y * p.y + p.z * p.z
    }

    private static func separated(_ a: View, _ b: View, at point: SIMD3<Float>) -> Bool {
        // Provisional physical gates. A rotation or axial translation alone
        // does not provide an independent viewing ray.
        guard abs(a.timestamp - b.timestamp) >= 0.10,
              squared(a.camera - b.camera) >= 0.08 * 0.08 else { return false }
        let u = a.camera - point
        let v = b.camera - point
        let lengths = squared(u).squareRoot() * squared(v).squareRoot()
        guard lengths.isFinite, lengths > 0 else { return false }
        let cosine = (u.x * v.x + u.y * v.y + u.z * v.z) / lengths
        return cosine.isFinite && abs(cosine) <= 0.9961947   // ray lines at least 5° apart
    }
}
