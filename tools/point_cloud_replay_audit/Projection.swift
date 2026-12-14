import Foundation
#if canImport(simd)
import simd
#else
// Matrix-column operations for a CPU fixture on Linux only.
struct simd_float3x3 {
    let v: (SIMD3<Float>,SIMD3<Float>,SIMD3<Float>)
    init(columns: (SIMD3<Float>, SIMD3<Float>, SIMD3<Float>)) { v=columns }
    static func * (a:Self,b:SIMD3<Float>) -> SIMD3<Float> {
        a.v.0*b.x + a.v.1*b.y + a.v.2*b.z
    }
}
struct simd_float4x4 {
    let v: (SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>)
    init(columns: (SIMD4<Float>,SIMD4<Float>,SIMD4<Float>,SIMD4<Float>)) { v=columns }
    static func * (a:Self,b:SIMD4<Float>) -> SIMD4<Float> {
        let xy = a.v.0*b.x + a.v.1*b.y
        let zw = a.v.2*b.z + a.v.3*b.w
        return xy+zw
    }
}
#endif

func projectionCheck() {
    // Raw camera image axes, not portrait display coordinates. Distances in metres.
    typealias Space = ImageCameraCoordinateSpace
    let fx: Float = 1500, fy: Float = 1470, cx: Float = 960, cy: Float = 720
    let sx: Float = 1920/256, sy: Float = 1440/192
    let k = simd_float3x3(columns: (SIMD3(1/fx,0,0), SIMD3(0,1/fy,0), SIMD3(-cx/fx,-cy/fy,1)))
    let kSmall = simd_float3x3(columns: (SIMD3(sx/fx,0,0), SIMD3(0,sy/fy,0), SIMD3(-cx/fx,-cy/fy,1)))
    // Yaw +90° and a translation, in addition to ARKit's image Y/Z sign changes.
    let pose = simd_float4x4(columns: (SIMD4(0,0,-1,0),SIMD4(0,1,0,0),
                                      SIMD4(1,0,0,0),SIMD4(1.5,1.2,-0.2,1)))
    func match(_ a: SIMD3<Float>,_ b: SIMD3<Float>) {
        for i in 0..<3 { precondition(abs(a[i]-b[i])<0.00001,"unprojection discrepancy") }
    }
    func project(_ x:Float,_ y:Float,_ d:Float) -> SIMD3<Float> {
        let rgb = Space.cameraPoint(imagePoint:SIMD3(x*sx,y*sy,1),depth:d,inverseIntrinsics:k)!
        let small = Space.cameraPoint(imagePoint:SIMD3(x,y,1),depth:d,inverseIntrinsics:kSmall)!
        match(rgb,small)
        // Analytical landscape-right reference, at an explicitly specified image coordinate.
        let expected = SIMD3<Float>((x*sx-cx)*d/fx, -(y*sy-cy)*d/fy, -d)
        match(rgb,expected)
        let world = Space.worldPoint(cameraPoint:rgb,transform:pose)!
        match(world,SIMD3(1.5+expected.z,1.2+expected.y,-0.2-expected.x))
        return rgb
    }
    match(project(128,96,2),SIMD3(0,0,-2))
    for d:Float in [0.5,1,2,4] {
        for x:Float in [0.5,127.5,160.5,255.5] {
            for y:Float in [0.5,63.5,96.5,191.5] { _ = project(x,y,d) }
        }
    }
    for d:Float in [0,-1,.nan,.infinity] {
        precondition(Space.cameraPoint(imagePoint:SIMD3(1,1,1),depth:d,inverseIntrinsics:k)==nil)
    }
    let delta = project(160.5,112.5,2)-project(160,112,2)
    let errorMM = 1000*(delta.x*delta.x + delta.y*delta.y + delta.z*delta.z).squareRoot()
    precondition(errorMM>7 && errorMM<7.3)
    print("PASS projection: 65 valid rays, 4 invalid depths; half-texel sensitivity at 2m (mm):",errorMM)
}