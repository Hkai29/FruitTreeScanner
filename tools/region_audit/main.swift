import Foundation
typealias Replay = RawDepthReplay
typealias View = ViewLedger.View
typealias Hit = ViewLedger.Return
let first = View(timestamp:1, camera:.zero, trusted:true)
let side = View(timestamp:2, camera:SIMD3(0.20,0,0), trusted:true)
func point(_ x:Float, _ y:Float = 0, _ z:Float = -1, confidence:Float = 2) -> Hit {
    Hit(position:SIMD3(x,y,z),confidence:confidence)
}
func require(_ consistent: Bool, _ message: String) {
    if !consistent { fatalError(message) }
}
func checkSets(_ r: Replay.Report, _ n:Int, _ budget:Int) {
    let wins = Set(r.winnerSlots)
    require(wins.count == r.winnerSlots.count && wins.count <= budget,"duplicate / excessive winners")
    require(wins.allSatisfy { $0 >= 0 && $0<n }, "invalid physical winner")
    require(r.strictSlots.isSubset(of:wins) && r.proposedSlots.isSubset(of:wins),"orphan decision")
    require(r.strictSlots.isDisjoint(with:r.proposedSlots),"strict/proposed overlap")
    require(r.confirmedSlots.isSubset(of:r.proposedSlots),"reuse outside proposals")
    require(r.retainedSlots == r.strictSlots.union(r.confirmedSlots),"unconfirmed promotion")
}


let rig=RegionFrame(origin:.zero,right:SIMD3(1,0,0),up:SIMD3(0,1,0),back:SIMD3(0,0,1))
let rotated=RegionFrame(origin:SIMD3(1,2,3),right:SIMD3(0,0,-1),up:rig.up,back:SIMD3(1,0,0))
for f in [rig,rotated] {
    require(f.valid,"valid basis")
    for i in 0...1 {
        let center=SIMD3<Float>(i==0 ? -0.15 : 0.15,0,-1)
        for axis in 0...2 {
            for sign:Float in [-1,1] {
                for delta:Float in [-0.00001,0,0.00001] {
                    var p=center
                    p[axis]+=sign*((axis==1 ? 0.2 : 0.08)+delta)
                    let w=f.origin+f.right*p.x+f.up*p.y+f.back*p.z
                    require(f.index(w)==(delta>0 ? nil : i),"boundary")
                }
            }
        }
    }
}
let bad=RegionFrame(origin:.zero,right:rig.right,up:rig.up,back: -rig.back)
require(!bad.valid,"handedness")
let invalid=Replay(capacity:1,budget:1)
require(invalid.append(view:first,points:[point(0.15)]) && invalid.finish(regions:bad)==nil,"invalid basis accepted")
print("PASS 72 face probes + invalid basis")
func specimen(_ name:String, repeatedGhost:Bool, witness:View, offset:Float=0.001,
              confidence:Float=2) -> [Set<Int>] {
    // Offset every centre from a 5 mm cell boundary to avoid ambiguous Float ties.
    var plane=[Hit]()
    for i in -20...20 {
        for j in -20...20 { plane.append(point(Float(i)*0.01+0.002,Float(j)*0.01-0.418,-0.998)) }
    }
    let twig = (1...24).map { point(-0.148,-0.218+Float($0)*0.02,-0.998) }
    let ghost = (1...24).map { point(0.152,-0.218+Float($0)*0.02,-0.998) }
    let raw=plane+twig+ghost
    let repeats=(twig+(repeatedGhost ? ghost : [])).map {
        Hit(position:$0.position + SIMD3<Float>(offset,0,0),confidence:confidence)
    }
    // Wrap before frame 1 so array position cannot be used as identity.
    let capacity=raw.count+repeats.count
    let prefix=11
    let replay=Replay(capacity:capacity,budget:capacity)
    let prelude=View(timestamp:0,camera:.zero,trusted:true)
    require(replay.append(view:prelude,points:Array(repeating:point(1),count:prefix)),"prelude")
    require(replay.append(view:first,points:raw),"first view")
    require(replay.append(view:witness,points:repeats),"witness view")
    let result=replay.finish(regions:rig)!
    checkSets(result,capacity,capacity)
    let physical=raw+repeats
    let winners = result.winnerSlots.map { slot -> RendererPointSample in
        let rawPoint = physical[(slot-prefix+capacity)%capacity]
        return RendererPointSample(position:rawPoint.position,color:.zero,confidence:rawPoint.confidence,slot:slot)
    }
    let reference = PointCloudDenoiser.statisticalOutlierRemovalDetailed(samples:winners,position:{$0.position})
    let allGeometry = PointCloudDenoiser.statisticalOutlierRemoval(samples:winners)
    require(Set(reference.samples.map(\.slot)) == result.strictSlots, "strict mask changed")
    require(Set(allGeometry.map(\.slot)) == result.strictSlots.union(result.proposedSlots),"geometry mask changed")

    let masks=[Set(result.winnerSlots),result.strictSlots,result.proposedSlots,result.confirmedSlots,result.retainedSlots]
    require(result.regions.count==2,"region count")
    for i in 0...1 {
        let slots=Set(winners.filter { ($0.position.x<0 ? 0 : 1)==i && abs($0.position.y) < 0.2 }.map(\.slot))
        let expected=masks.map { $0.intersection(slots).count }
        let c=result.regions[i]
        require(expected==[c.winners,c.strict,c.proposed,c.supported,c.retained],"region identity mismatch")
        if confidence != 2 || witness.camera==first.camera || (!repeatedGhost && i==1) {require(c.supported==0,"false corroboration")}
        print(name,i==0 ? "twig":"empty",expected)
    }
    return masks
}
let a=specimen("persistent",repeatedGhost:true,witness:side)
require(a==specimen("repeat",repeatedGhost:true,witness:side),"unstable masks")
_=specimen("transient",repeatedGhost:false,witness:side)
_=specimen("medium",repeatedGhost:true,witness:side,confidence:1)
_=specimen("still",repeatedGhost:true,witness:View(timestamp:2,camera:.zero,trusted:true))
for d in [4,6,9] { _=specimen("shift-\(d)",repeatedGhost:true,witness:side,offset:Float(d)/1000) }
