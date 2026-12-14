import Foundation
#if canImport(simd)
import simd
#else
// Linux lacks Apple's simd module. Do not use this build to infer iOS timing.
func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x*b.x + a.y*b.y + a.z*b.z }
func simd_length_squared(_ v: SIMD3<Float>) -> Float { simd_dot(v,v) }
func simd_distance_squared(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length_squared(a-b) }
func simd_distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_distance_squared(a,b).squareRoot() }
func simd_clamp(_ a: SIMD3<Float>, _ lo: SIMD3<Float>, _ hi: SIMD3<Float>) -> SIMD3<Float> {
    var result = a
    for i in 0..<3 { result[i] = min(max(a[i],lo[i]),hi[i]) }
    return result
}
#endif
struct ParticleUniforms {
    let position: SIMD3<Float>
    let color: SIMD3<Float>
    let confidence: Float
}
typealias MetalBuffer<T> = [T]
// INSERT_APP_CODE

func emit(_ obj: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])
    FileHandle.standardOutput.write(data)
}

func sampleProbe() {
    var results: [String:Any] = [:]
    let c = SIMD3<Float>(0.2,0.8,0.1)
    let invalid = ParticleUniforms(position:.zero, color:c, confidence:2)
    for (n, budget) in [(9,8), (137,31), (4096,2048), (120000,120000), (120001,120000), (240001,240000)] {
        var a = [ParticleUniforms]()
        for i in 0..<n {
            let p = SIMD3<Float>(Float(i%500)*0.01, Float(i/500)*0.01, -1)
            if i%7 == 0 { a.append(invalid) }
            if i%11 == 0 { a.append(ParticleUniforms(position:p, color:c, confidence:0)) }
            if i%19 == 0 { a.append(ParticleUniforms(position:p, color:SIMD3<Float>(.nan,0,1), confidence:2)) }
            a.append(ParticleUniforms(position:p, color:c, confidence:2))
        }
        func run(_ shift: Int) -> [Int] {
            let physical = Array(a.suffix(shift)) + Array(a.dropLast(shift))
            let points = RendererPointCloudSnapshot.makeFilteredSamples(
                particlesBuffer:physical, currentPointCount:a.count, currentPointIndex:shift,
                maxPoints:a.count,voxelSize:0.005, confidenceThreshold:1,inputSampleLimit:budget)
            precondition(points.allSatisfy { $0.confidence == 2 && $0.color == c && $0.position.z == -1 })
            return points.map { Int(($0.position.x*100).rounded()) + 500*Int(($0.position.y*100).rounded()) }.sorted()
        }
        let ids = run(0)
        let stable = ids == run(min(7,a.count))
        var selected = 0
        var maxError = 0
        for j in 1...n {
            if selected < ids.count && ids[selected] == j-1 { selected += 1 }
            maxError = max(maxError,abs(n*selected - j*budget))
        }
        var row: [String:Any] = ["count":ids.count, "budget":budget, "stable":stable,
                                 "prefix_error":Double(maxError)/Double(n)]
        if n == 2*budget { row["even"] = ids.filter { $0%2 == 0 }.count }
        results[String(n)] = row
    }
    let same = [ParticleUniforms(position:SIMD3<Float>(1,1,1),color:.zero,confidence:1),
                ParticleUniforms(position:SIMD3<Float>(1,1,1),color:c,confidence:2)]
    let best = RendererPointCloudSnapshot.makeFilteredSamples(
        particlesBuffer:same,currentPointCount:2,currentPointIndex:0,
        maxPoints:2,voxelSize:0.005,confidenceThreshold:1)
    precondition(best.count == 1 && best[0].confidence == 2 && best[0].color == c)
    emit(results)
}

func evaluate(_ repeats: Int) {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    precondition(data.count%12 == 0 && repeats>0)
    let floats = data.withUnsafeBytes { raw in Array(raw.bindMemory(to:Float.self)) }
    let tail = Int(CommandLine.arguments.dropFirst(2).first ?? "0")!
    let tailConfidence = Float(CommandLine.arguments.dropFirst(3).first ?? "2")!
    var input = [RendererPointSample]()
    for i in stride(from:0,to:floats.count,by:3) {
        let pos = SIMD3<Float>(floats[i],floats[i+1],floats[i+2])
        let color = SIMD3<Float>(Float((i/3)%251)/250,0.6,0.2)
        let level: Float = i/3 >= floats.count/3 - tail ? tailConfidence : 2
        input.append(RendererPointSample(position:pos, color:color, confidence:level))
    }
    var samples = [RendererPointSample]()
    var elapsed = [Double]()
    for _ in 0...repeats {
        samples.removeAll(keepingCapacity:false)
        let start = DispatchTime.now().uptimeNanoseconds
        samples = PointCloudDenoiser.statisticalOutlierRemoval(samples:input)
        elapsed.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6)
    }
    var usage = rusage()
    #if os(Linux)
    let success = getrusage(Int32(RUSAGE_SELF.rawValue),&usage)
    // Linux ru_maxrss can inherit the launcher's high-water mark across exec.
    let status = try! String(contentsOfFile:"/proc/self/status",encoding:.utf8)
    let hwm = status.split(separator:"\n").first { $0.hasPrefix("VmHWM:") }!
    let peakBytes = Int(hwm.split { $0.isWhitespace }[1])!*1024
    #else
    let success = getrusage(RUSAGE_SELF,&usage)
    let peakBytes = Int(usage.ru_maxrss)
    #endif
    precondition(success == 0)
    // Capture RSS before constructing the scorer's identity index.
    let ids = Dictionary(uniqueKeysWithValues: input.enumerated().map { ($0.element.position,$0.offset) })
    let kept = samples.map { sample -> Int in
        let i = ids[sample.position]!
        precondition(input[i].color == sample.color && input[i].confidence == sample.confidence)
        return i
    }
    emit(["kept":kept, "ms":Array(elapsed.dropFirst()), "peak_process_bytes":peakBytes])
}


func boundary(_ budget: Int) {
    // Contiguous valid scan, distinct voxels, mildly warped 3D surface.
    var raw = [ParticleUniforms]()
    let color = SIMD3<Float>(0.2,0.8,0.1)
    for i in 0...budget {
        let x = Float(i%500)*0.02
        let y = Float(i/500)*0.02
        let p = SIMD3<Float>(x, y, -1 + 0.02*sin(4*x)*cos(2*y))
        raw.append(ParticleUniforms(position:p,color:color,confidence:2))
    }
    var times = [Double]()
    var count = 0
    var retained = 0
    let analysis = budget == 120000
    for _ in 0...5 {
        let start = DispatchTime.now().uptimeNanoseconds
        let sampled = RendererPointCloudSnapshot.makeFilteredSamples(
            particlesBuffer:raw, currentPointCount:raw.count, currentPointIndex:0,
            maxPoints:raw.count,voxelSize:analysis ? 0.005 : 0.015,
            confidenceThreshold:1,inputSampleLimit:budget)
        count = sampled.count
        retained = analysis ? PointCloudDenoiser.statisticalOutlierRemoval(samples:sampled).count : count
        times.append(Double(DispatchTime.now().uptimeNanoseconds - start)/1e6)
    }
    emit(["input":raw.count,"sampled":count,"retained":retained,"ms":Array(times.dropFirst())])
}
if CommandLine.arguments[1] == "sample" { sampleProbe() }
else if CommandLine.arguments[1] == "edge" { boundary(Int(CommandLine.arguments[2])!) }
else { evaluate(Int(CommandLine.arguments[1])!) }
