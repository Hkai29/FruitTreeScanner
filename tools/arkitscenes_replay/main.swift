import Foundation

// Local, little-endian pipe only. No point, pose or timestamp output.
func block(_ n: Int) -> Data? {
    var data = Data()
    while data.count < n {
        let next = FileHandle.standardInput.readData(ofLength: n-data.count)
        if next.isEmpty {
            precondition(data.isEmpty, "truncated block")
            return nil
        }
        data.append(next)
    }
    return data
}
var frames = 0
var replay = RawDepthReplay(capacity: 147456, budget: 60000)
var last = -Double.infinity
var first = 0.0
print("window,raw,winners,strict,proposed,s3,s5,s8,retained")
while let header = block(24) {
    let t = header.withUnsafeBytes { $0.loadUnaligned(as: Double.self) }
    let camera = header.withUnsafeBytes { p in
        SIMD3<Float>(p.loadUnaligned(fromByteOffset: 8, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 12, as: Float.self),
                     p.loadUnaligned(fromByteOffset: 16, as: Float.self))
    }
    let n = header.withUnsafeBytes { Int($0.loadUnaligned(fromByteOffset: 20, as: UInt32.self)) }
    precondition((1...12288).contains(n) && t-last >= 0.24)
    if frames%12 == 0 { first = t }
    precondition(t-first <= 15)
    last = t
    let points = block(n*16)!.withUnsafeBytes { p -> [ViewLedger.Return] in
        func f(_ i: Int) -> Float { p.loadUnaligned(fromByteOffset: i, as: Float.self) }
        return stride(from: 0, to: n*16, by: 16).map { i in
            ViewLedger.Return(position: SIMD3(f(i), f(i+4), f(i+8)), confidence: f(i+12))
        }
    }
    precondition(replay.append(view: .init(timestamp:t, camera:camera, trusted:true), points:points))
    frames += 1
    if frames % 12 == 0 {
        let r = replay.finish(sensitivity:true)!
        let a = r.sweep!
        precondition(a.narrow <= r.confirmedSlots.count && r.confirmedSlots.count <= a.wide)
        let row = [frames/12,r.rawCount,r.winnerSlots.count,r.strictSlots.count,r.proposedSlots.count,
                   a.narrow,r.confirmedSlots.count,a.wide,r.retainedSlots.count]
        print(row.map(String.init).joined(separator:","))
        replay.reset()
    }
}
precondition(frames >= 12)
