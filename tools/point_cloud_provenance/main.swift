import Foundation
#if canImport(simd)
import simd
#else
// Linux-only stand-ins for Apple's three-vector primitives.
func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x*b.x + a.y*b.y + a.z*b.z }
func simd_length_squared(_ a: SIMD3<Float>) -> Float { simd_dot(a, a) }
func simd_distance_squared(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length_squared(a-b) }
func simd_distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_distance_squared(a,b).squareRoot() }
#endif

// Exact shape of the renderer's confidence-bearing CPU return, not the Metal ABI.
struct RendererPointSample {
    let position: SIMD3<Float>
    let color: SIMD3<Float>
    let confidence: Float
}

typealias View = ViewLedger.View
typealias Hit = ViewLedger.Return
let origin = View(timestamp: 1, camera: .zero, trusted: true)
let side = View(timestamp: 2, camera: SIMD3(0.20, 0, 0), trusted: true)
let point = SIMD3<Float>(0.004, 0, -1)
let hit = Hit(position: point, confidence: 2)

func submit(_ ledger: ViewLedger, _ start: Int, _ size: Int, _ view: View) {
    let t = ledger.reserve(start: start, length: size, view: view)!
    precondition(ledger.complete(t, succeeded: true))
}

func pair(_ second: View, _ witness: Hit = hit, first: Hit = hit) -> Bool {
    let ledger = ViewLedger(capacity: 2)
    submit(ledger, 0, 1, origin)
    guard let ticket = ledger.reserve(start: 1, length: 1, view: second) else {
        precondition(ledger.readyIdentity() == nil)
        return false
    }
    precondition(ledger.complete(ticket, succeeded: true))
    let kept = ledger.corroborated(expected: ledger.readyIdentity()!, proposals: [0]) {
        $0 == 0 ? first : witness
    }
    return kept == [0]
}

func checkViews() {
    precondition(pair(side, Hit(position: SIMD3(0.006, 0, -1), confidence: 2))) // cell boundary
    precondition(!pair(origin))
    precondition(!pair(View(timestamp: 0.5, camera: side.camera, trusted: true)))
    precondition(!pair(View(timestamp: 2, camera: SIMD3(0.008, 0, -2), trusted: true)))
    precondition(!pair(View(timestamp: 1, camera: side.camera, trusted: true)))
    precondition(!pair(View(timestamp: 1.01, camera: side.camera, trusted: true)))
    precondition(!pair(View(timestamp: 2, camera: .zero, trusted: true)))
    precondition(!pair(View(timestamp: 2, camera: SIMD3(0.005, 0, 0), trusted: true)))
    precondition(!pair(View(timestamp: 2, camera: SIMD3(0, 0, 0.4), trusted: true)))
    precondition(!pair(View(timestamp: 2, camera: side.camera, trusted: false)))
    precondition(!pair(View(timestamp: .nan, camera: side.camera, trusted: true)))
    precondition(!pair(View(timestamp: 2, camera: SIMD3(.infinity, 0, 0), trusted: true)))
    precondition(!pair(side, Hit(position: point, confidence: 0))) // stale XYZ
    precondition(!pair(side, Hit(position: point, confidence: 1)))
    precondition(!pair(side, first: Hit(position: point, confidence: 1)))
    precondition(!pair(side, Hit(position: SIMD3(.nan, 0, -1), confidence: 2)))
    precondition(!pair(side, Hit(position: SIMD3(0.010, 0, -1), confidence: 2)))
    print("PASS distinct frames, camera baseline, parallax, confidence, trust and cell boundaries")
}

func checkTransactions() {
    let a = ViewLedger(capacity: 6, maxPending: 2, maxProposals: 2)
    let foreign = ViewLedger(capacity: 6)
    let first = a.reserve(start: 0, length: 4, view: origin)!
    let second = a.reserve(start: 4, length: 3, view: side)!
    precondition(a.reserve(start: 1, length: 1, view: origin) == nil)
    let other = foreign.reserve(start: 0, length: 4, view: origin)!
    precondition(!a.complete(other, succeeded: true))
    precondition(a.complete(second, succeeded: true))
    precondition(a.readyIdentity() == nil && !a.reset())
    precondition(!a.complete(second, succeeded: true))
    precondition(a.complete(first, succeeded: true))
    let id = a.readyIdentity()!
    precondition(id.next == 1 && id.count == 6)
    precondition(a.corroborated(expected: id, proposals: [1,2,3], read: { _ in hit }) == nil)
    precondition(a.corroborated(expected: id, proposals: [-1], read: { _ in hit }) == nil)
    precondition(a.corroborated(expected: id, proposals: [1,2], read: { _ in hit }) == nil)
    // 4 slots from A then 3 from B in a 6-slot ring: B overwrote slot 0.
    let onlyB: (Int) -> Hit? = { [0,4,5].contains($0) ? hit : nil }
    precondition(a.corroborated(expected: id, proposals: [0], read: onlyB) == [])
    let supported = a.corroborated(expected: id, proposals: [1]) { slot in
        precondition(!a.reset() && a.readyIdentity() == nil)
        precondition(a.reserve(start: 1, length: 1, view: side) == nil)
        return slot == 0 || slot == 1 ? hit : nil
    }
    precondition(supported == [1])
    precondition(a.reserve(start: 0, length: 1, view: side) == nil)
    precondition(a.reserve(start: 1, length: 7, view: side) == nil)
    let failed = a.reserve(start: 1, length: 2, view: side)!
    precondition(a.complete(failed, succeeded: false))
    precondition(a.readyIdentity() == nil && a.reserve(start: 3, length: 1, view: side) == nil)
    precondition(a.reset())
    let after = a.reserve(start: 0, length: 4, view: origin)!
    precondition(!a.complete(first, succeeded: true))
    precondition(a.complete(after, succeeded: true))
    submit(a, 4, 3, side)
    precondition(a.corroborated(expected: id, proposals: [0], read: { _ in hit }) == nil)
    let capped = ViewLedger(capacity: 9, maxRanges: 2)
    submit(capped, 0, 3, origin)
    submit(capped, 3, 1, side)
    submit(capped, 4, 2, side)
    let current = capped.readyIdentity()!
    precondition(capped.corroborated(expected: current, proposals: [0], read: { _ in hit }) == [])
    precondition(capped.corroborated(expected: current, proposals: [3], read: { _ in hit }) == [])
    let shared = ViewLedger(capacity: 3)
    submit(shared, 0, 2, origin)
    submit(shared, 2, 1, side)
    let match = shared.corroborated(expected: shared.readyIdentity()!, proposals: [0, 1]) {
        let x: [Float] = [-0.002, 0.002, 0.0005]
        return Hit(position: SIMD3(x[$0], 0, -1), confidence: 2)
    }
    precondition(match == [1])
    print("PASS pending and failed writes, foreign/stale callbacks, read exclusion, partial wrap, metadata eviction")
}

func checkRingOracle() {
    // Oracle keeps one origin per slot; production proposal stores only spans.
    let n = 17
    let ledger = ViewLedger(capacity: n)
    var slots = [View?](repeating: nil, count: n)
    var start = 0
    var checks = 0
    for frame in 1...120 {
        let length = 1 + (frame * 7) % n
        let view = View(timestamp: Double(frame),
                        camera: frame.isMultiple(of: 3) ? side.camera : origin.camera,
                        trusted: !frame.isMultiple(of: 5))
        submit(ledger, start, length, view)
        for i in 0..<length { slots[(start+i) % n] = view }
        start = (start + length) % n
        let id = ledger.readyIdentity()!
        precondition(id.next == start)
        for first in slots.indices {
            let second = (first + 3 * frame) % n
            let a = slots[first], b = slots[second]
            let expected = a?.trusted == true && b?.trusted == true && a?.camera != b?.camera
            let got = ledger.corroborated(expected: id, proposals: [first]) {
                $0 == first || $0 == second ? hit : nil
            }
            precondition(got == (expected ? [first] : []))
            checks += 1
        }
    }
    print("PASS \(checks) slot comparisons against independent ring oracle")
}

func checkSyntheticScan() {
    // Left and right have identical geometry and confidence. Only the right
    // twig has raw observations in the second frame. The strict denoiser and
    // v2 geometry proposal are the real implementations from the checkout.
    var points: [SIMD3<Float>] = []
    for x in -20...20 {
        for y in -20...20 { points.append(SIMD3(Float(x)*0.01, Float(y)*0.01, -1)) }
    }
    let canopyCount = points.count
    let twig = (1...24).map { SIMD3<Float>(0.2 + Float($0)*0.02, 0, -1) }
    let phantom = twig.map { SIMD3<Float>(-$0.x, 0, -1) }
    points += twig + phantom
    let winners = points.map { RendererPointSample(position: $0, color: .zero, confidence: 2) }
    let strict = PointCloudDenoiser.statisticalOutlierRemovalDetailed(
        samples: winners, position: { $0.position }
    ).samples
    let geometry = PointCloudDenoiser.statisticalOutlierRemoval(samples: winners)
    let ids = Dictionary(uniqueKeysWithValues: points.enumerated().map { ($0.element, $0.offset) })
    let baseline = Set(strict.map { ids[$0.position]! })
    let proposed = Set(geometry.map { ids[$0.position]! }).subtracting(baseline)
    let right = Set(canopyCount..<(canopyCount + twig.count))
    let left = Set((canopyCount + twig.count)..<points.count)

    func evaluate(_ second: View, repeatPhantom: Bool) -> Set<Int> {
        let repeats = (twig + (repeatPhantom ? phantom : [])).map { $0 + SIMD3<Float>(0.001, 0, 0) }
        let raw = points + repeats
        let ledger = ViewLedger(capacity: raw.count)
        submit(ledger, 0, points.count, origin)
        submit(ledger, points.count, repeats.count, second)
        let verified = ledger.corroborated(expected: ledger.readyIdentity()!, proposals: proposed) {
            Hit(position: raw[$0], confidence: 2)
        }!
        return baseline.union(verified)
    }

    let confirmed = evaluate(side, repeatPhantom: false)
    let twin = evaluate(side, repeatPhantom: true)
    precondition(evaluate(origin, repeatPhantom: false) == baseline)
    precondition(confirmed.intersection(left) == baseline.intersection(left))
    precondition(confirmed.intersection(right).count >= 20)
    precondition(proposed.intersection(left).count >= 15)
    precondition(twin.intersection(left).count >= 20) // Known limit, not a pass on precision.
    for (name, slots) in [("strict", baseline), ("geometry", baseline.union(proposed)),
                          ("two views", confirmed), ("repeated artefact", twin)] {
        print("\(name): true twig \(slots.intersection(right).count)/24; phantom \(slots.intersection(left).count)/24")
    }
}

checkViews()
checkTransactions()
checkRingOracle()
checkSyntheticScan()
