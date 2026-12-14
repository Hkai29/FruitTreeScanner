import Foundation
#if canImport(simd)
import simd
#else
@inline(__always) func simd_dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { a.x*b.x + a.y*b.y + a.z*b.z }
@inline(__always) func simd_length_squared(_ a: SIMD3<Float>) -> Float { simd_dot(a, a) }
@inline(__always) func simd_distance_squared(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_length_squared(a-b) }
@inline(__always) func simd_distance(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float { simd_distance_squared(a,b).squareRoot() }
@inline(__always) func simd_clamp(_ a: SIMD3<Float>, _ b: SIMD3<Float>, _ c: SIMD3<Float>) -> SIMD3<Float> { SIMD3<Float>(Swift.max(b.x,Swift.min(c.x,a.x)),Swift.max(b.y,Swift.min(c.y,a.y)),Swift.max(b.z,Swift.min(c.z,a.z))) }
#endif

// CPU-only adapter. Never bound to a Metal pipeline or used as a GPU ABI.
struct ParticleUniforms {
    let position: SIMD3<Float>
    let color: SIMD3<Float>
    let confidence: Float
}
typealias MetalBuffer<T> = [T]
