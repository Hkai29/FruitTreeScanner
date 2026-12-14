import Foundation

typealias Hit = ViewLedger.Return
let start = ViewLedger.View(timestamp: 1, camera: .zero, trusted: true)
let side = ViewLedger.View(timestamp: 2, camera: SIMD3(0.2, 0, 0), trusted: true)

func hit(_ x: Float, _ confidence: Float = 2) -> Hit {
    Hit(position: SIMD3(x, 0, -1), confidence: confidence)
}

let ring = RawDepthReplay(capacity: 6, budget: 6)
precondition(ring.append(view: start, points: [hit(1), hit(2), hit(3), hit(4)]))
precondition(ring.append(view: side, points: [hit(5), hit(6), hit(7), hit(8)]))
precondition(ring.finish()?.winnerSlots == [2, 3, 4, 5, 0, 1])
precondition(ring.finish() == nil && !ring.append(view: side, points: [hit(9)]))
ring.reset()
precondition(ring.append(view: start, points: [hit(0.001, 1), hit(1), hit(0.002), hit(0.003), hit(.nan), hit(2, 0)]))
precondition(ring.finish()?.winnerSlots == [2, 1])
ring.reset()
precondition(ring.append(view: start, points: [hit(1)]))
precondition(!ring.append(view: start, points: [hit(1)]) && ring.finish() == nil)
ring.reset()
let unknown = ViewLedger.View(timestamp: 2, camera: .zero, trusted: false)
precondition(!ring.append(view: unknown, points: [hit(0)]) && ring.finish() == nil)
precondition(RawDepthReplay.imagePixel(0, source: 256, target: 1920) == 3.25)
precondition(RawDepthReplay.imagePixel(255, source: 256, target: 1920) == 1915.75)
precondition(RawDepthReplay.imagePixel(-1, source: 256, target: 1920).isNaN)
print("PASS winner replacement, wrap, invalid evidence, duplicate frame, reset, pixel centres")

func verify(_ input: [Hit], budget: Int) {
    let replay = RawDepthReplay(capacity: input.count, budget: budget)
    precondition(replay.append(view: start, points: input))
    let report = replay.finish()!
    let samples = report.winnerSlots.map {
        RendererPointSample(position: input[$0].position, color: .zero, confidence: input[$0].confidence, slot: $0)
    }
    let strict = PointCloudDenoiser.statisticalOutlierRemovalDetailed(samples: samples, position: { $0.position })
    let geometry = PointCloudDenoiser.statisticalOutlierRemoval(samples: samples)
    precondition(report.strictSlots == Set(strict.samples.map(\.slot)))
    precondition(report.proposedSlots == Set(geometry.map(\.slot)).subtracting(report.strictSlots))
    precondition(report.confirmedSlots.isEmpty && report.retainedSlots == report.strictSlots)
    precondition(report.winnerSlots.count == min(input.count, budget))
}

let dense = (0..<2048).map { i in
    Hit(position: SIMD3(Float(i % 64)*0.01 + 0.002, Float(i / 64)*0.01 + 0.002, -1), confidence: 2)
}
let twig = (1...24).map { i in
    Hit(position: SIMD3(0.632 + 0.02 * Float(i), 0.152, -1), confidence: 2)
}
let ghost = twig.map { Hit(position: $0.position + SIMD3(0, 0.08, 0), confidence: 2) }
for n in [1, 13, 14, 64, 511, 2048] { verify(Array(dense.prefix(n)), budget: 512) }
verify(dense + twig + ghost, budget: 3000)
print("PASS exact strict and geometry masks against independent two-pass evaluation")

let firstView = dense + twig + ghost
let secondView = twig.map { Hit(position: $0.position + SIMD3(0.001, 0, 0), confidence: 2) }
let count = firstView.count + secondView.count
let dual = RawDepthReplay(capacity: count, budget: count)
precondition(dual.append(view: start, points: firstView))
precondition(dual.append(view: side, points: secondView))
let report = dual.finish()!
let real = Set(dense.count..<(dense.count + twig.count))
let fake = Set((dense.count + twig.count)..<firstView.count)
precondition(report.confirmedSlots.intersection(real).count >= 18)
precondition(report.confirmedSlots.isDisjoint(with: fake))
precondition(report.proposedSlots.intersection(fake).count >= 18)
print("PASS actual winner identities: shifted twig confirmed, one-view artefact gains zero points")

let rig = RegionFrame(origin: .zero, right: SIMD3(1,0,0), up: SIMD3(0,1,0), back: SIMD3(0,0,1))
precondition(rig.valid && rig.index(SIMD3(-0.23,0.2,-1.08)) == 0)
precondition(rig.index(SIMD3(0.07,-0.2,-0.92)) == 1)
precondition(rig.index(SIMD3(0.0699,0,-1)) == nil && rig.index(SIMD3(0.15,0,-1.3)) == nil)
let tilted = RegionFrame(origin: SIMD3(1,2,3), right: SIMD3(0,0,-1), up: rig.up, back: rig.right)
precondition(tilted.valid && tilted.index(SIMD3(0,2,3.15)) == 0)
let badRig = RegionFrame(origin: .zero, right: rig.right, up: rig.up, back: -rig.back)
precondition(!badRig.valid)
let jig = RawDepthReplay(capacity: 5, budget: 5)
precondition(jig.append(view: start, points: [hit(0.12),hit(-0.15),hit(-0.11)]))
precondition(jig.append(view: side, points: [hit(0),hit(0.16),hit(0.4)]))
let regional = jig.finish(regions: rig)!
precondition(regional.regions.map { $0.winners } == [2,1])
for (i, slots) in [Set([1,2]),Set([4])].enumerated() {
    let c = regional.regions[i]
    precondition(c.strict == regional.strictSlots.intersection(slots).count)
    precondition(c.retained == regional.retainedSlots.intersection(slots).count)
}
jig.reset()
precondition(jig.append(view: start, points: [hit(-0.15)]))
precondition(jig.finish(regions: badRig) == nil)
print("Region checks passed")

let sweepRig = RegionFrame(origin: SIMD3(1.0,0.15,0), right: rig.right, up: rig.up, back: rig.back)
for delta: Float in [0.001,0.004,0.007,0.010] {
    let shifted = twig.map { Hit(position: $0.position + SIMD3(0,0,delta), confidence: 2) }
    func run(_ sweep: Bool) -> RawDepthReplay.Report {
        let r = RawDepthReplay(capacity: count, budget: count)
        precondition(r.append(view: start, points: firstView))
        precondition(r.append(view: side, points: shifted))
        return r.finish(regions: sweepRig, sensitivity: sweep)!
    }
    let plain = run(false), swept = run(true)
    precondition(plain.retainedSlots == swept.retainedSlots && plain.confirmedSlots == swept.confirmedSlots)
    for c in swept.regions {
        precondition(c.supported3 <= c.supported && c.supported <= c.supported8 && c.supported8 <= c.proposed)
    }
    if delta > 0.003 { precondition(swept.regions[0].supported3 == 0) }
    if delta < 0.005 { precondition(swept.regions[0].supported > 0) }
    if delta > 0.008 { precondition(swept.regions[0].supported8 == 0) }
}
print("PASS bounded regional sweep, identical default accepted slots")
