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

func transactions() {
    let a=Replay(capacity:8,budget:8)
    let raw = [point(0.002,confidence:1), point(0.02), point(0.003), point(0.022),
               point(.nan),point(0,0,0),point(0.02,confidence:0),point(.infinity)]
    require(a.append(view:first,points:raw),"valid frame refused")
    let r=a.finish()!
    checkSets(r,8,8)
    require(r.winnerSlots == [2,1],"voxel replacement or equal-confidence order")
    require(a.finish()==nil && a.winnerSlots()==nil, "result reuse")
    let malformed=Replay(capacity:8,budget:8)
    let invalid=[point(0.1,confidence:3),point(0.2,confidence:.infinity),point(0.3,confidence:.nan),
                 point(0.4,confidence:1.25),point(0.5,confidence:0),point(.greatestFiniteMagnitude)]
    require(malformed.append(view:first,points:invalid) && malformed.finish()==nil,"malformed return accepted")
    let overflow=Replay(capacity:2,budget:1)
    require(!overflow.append(view:first,points:raw) && overflow.finish()==nil, "oversize frame")
    let b=Replay(capacity:6,budget:6)
    require(b.append(view:first,points:[point(0.002),point(0.012),point(0.022),point(0.032)]),"initial")
    require(b.append(view:side,points:[point(0.042),point(0.052),point(0.062),point(0.072)]),"wrap")
    let wrapped=b.finish()!
    checkSets(wrapped,6,6)
    require(wrapped.winnerSlots == [2,3,4,5,0,1],"wrong physical winners after wrap")
    let mixed=View(timestamp:2,camera:side.camera,trusted:false)
    for bad in [mixed,View(timestamp:0.9,camera:side.camera,trusted:true),
                View(timestamp:.nan,camera:side.camera,trusted:true)] {
        let t=Replay(capacity:8,budget:8)
        require(t.append(view:first,points:[point(0.01)]),"initial")
        require(!t.append(view:bad,points:[point(0.02)]) && t.finish()==nil,
                "stale or mixed provenance did not fail closed")
        t.reset()
        require(t.append(view:first,points:[point(0.03)]) && t.finish()?.winnerSlots == [0],
                "reset retained stale winners")
    }
    print("PASS transactional replay: valid replacement, stale bytes, physical wrap, mixed sources, rollback, reset")
}

func specimen(_ name:String, repeatedGhost:Bool, witness:View, offset:Float=0.001,
              confidence:Float=2) -> (Int,Int) {
    // Offset every centre from a 5 mm cell boundary to avoid ambiguous Float ties.
    var plane=[Hit]()
    for i in -20...20 {
        for j in -20...20 { plane.append(point(Float(i)*0.01+0.002,Float(j)*0.01+0.002,-0.998)) }
    }
    let twig = (1...24).map { point(0.202+Float($0)*0.02,0.002,-0.998) }
    let ghost = (1...24).map { point(-0.198-Float($0)*0.02,0.002,-0.998) }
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
    let result=replay.finish()!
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
    let right=Set((plane.count..<(plane.count+24)).map { ($0+prefix)%capacity })
    let left=Set(((plane.count+24)..<raw.count).map { ($0+prefix)%capacity })
    let t=result.retainedSlots.intersection(right).count
    let f=result.retainedSlots.intersection(left).count
    let st=result.strictSlots.intersection(right).count
    let sf=result.strictSlots.intersection(left).count
    print("CASE",name,"original twig / ghost winners out of 24:",t,f,"strict:",st,sf)
    if confidence != 2 || witness.camera == first.camera || offset>0.005 {
        require(t==st && f==sf, "unsupported restoration")
    } else {
        require(t>=18,"true positive control failed")
        if repeatedGhost { require(f>=18,"persistent twin was not reproduced") }
        else { require(f==sf,"one-view phantom restored") }
    }
    return (t,f)
}

func geometry() {
    _=specimen("two views",repeatedGhost:false,witness:side)
    _=specimen("persistent reflection",repeatedGhost:true,witness:side)
    _=specimen("static repeated",repeatedGhost:true,
               witness:View(timestamp:2,camera:.zero,trusted:true))
    _=specimen("medium witness",repeatedGhost:true,witness:side,confidence:1)
    _=specimen("shifted registration",repeatedGhost:true,witness:side,offset:0.007)
    print("FIELD REVIEW REQUIRED: repeated spatial agreement is not proof of a real twig.")
}

func edge(_ n:Int) {
    let cap = 120000
    let raw=(0..<n).map { i -> Hit in
        let x=Float(i%512)*0.02
        let y=Float(i/512)*0.02
        let z:Float = -1 + 0.02*sin(4*x)*cos(2*y)
        return point(x,y,z)
    }
    var durations=[Double]()
    var counts=[Int]()
    for _ in 0...3 {
        let replay=Replay(capacity:n,budget:cap)
        require(replay.append(view:first,points:raw),"edge append")
        let start=DispatchTime.now().uptimeNanoseconds
        let r=replay.finish()!
        durations.append(Double(DispatchTime.now().uptimeNanoseconds-start)/1e6)
        checkSets(r,n,cap)
        require(r.winnerSlots.count == min(cap,n),"edge undersampling")
        require(r.confirmedSlots.isEmpty,"single capture corroborated itself")
        let row=[r.winnerSlots.count,r.strictSlots.count,r.proposedSlots.count,r.confirmedSlots.count,r.retainedSlots.count]
        require(counts.isEmpty || row == counts,"inconsistent repeated counts")
        counts=row
    }
    let ms=Array(durations.dropFirst())
    print("EDGE",n,"counts(winner/strict/proposed/confirmed/retained)",counts,
          "finish ms",ms,"median",ms.sorted()[1])
}

func deviceGridCheck() {
    let fx:Float=1500, fy:Float=1470
    let inverse = simd_float3x3(columns: (SIMD3(1/fx,0,0),SIMD3(0,1/fy,0), SIMD3(-960/fx,-720/fy,1)))
    func hitPosition(_ x:Int, _ y:Int, _ dx:Float) -> SIMD3<Float> {
        let u=Replay.imagePixel(x,source:256,target:1920)
        let v=Replay.imagePixel(y,source:192,target:1440)
        require(abs(u-(Float(x)*7.5+3.25))<0.0001 && abs(v-(Float(y)*7.5+3.25))<0.0001,
                "pixel-centre convention changed")
        let p=ImageCameraCoordinateSpace.cameraPoint(imagePoint:SIMD3(u,v,1),depth:2,inverseIntrinsics:inverse)!
        let pose=simd_float4x4(columns:(SIMD4(1,0,0,0),SIMD4(0,1,0,0),SIMD4(0,0,1,0),SIMD4(dx,0,0,1)))
        let world=ImageCameraCoordinateSpace.worldPoint(cameraPoint:p,transform:pose)!
        let want=SIMD3<Float>(2*(u-960)/fx+dx,2*(720-v)/fy,-2)
        for axis in 0...2 { require(abs(world[axis]-want[axis]) < 0.00001,"axis or unit change") }
        return world
    }
    let a=hitPosition(128,96,0)
    let b=hitPosition(108,96,0.2)
    require(abs(a.x-b.x)<0.00001 && a.y==b.y && a.z==b.z,"lateral camera projection")
    let coverageRay=ImageCameraCoordinateSpace.cameraPoint(imagePoint:SIMD3(960,720,1),depth:2,inverseIntrinsics:inverse)!
    let shift=a-coverageRay
    let mm=1000*(shift.x*shift.x+shift.y*shift.y+shift.z*shift.z).squareRoot()
    require(mm>6.1 && mm<6.3,"fixture sensitivity changed")
    print("PASS raw-centre and translated matched ray; offset vs direct integer scaling (mm):",mm)
    let cap=147456, budget=60000, trial=Replay(capacity:cap,budget:budget)
    var sent = 0
    for frame in 0..<12 {
        let dx=Float(frame)*0.02
        var pts=[Hit]()
        for y in stride(from:0,to:192,by:2) {
            for x in stride(from:0,to:256,by:2) {
                pts.append(Hit(position:hitPosition(x,y,dx),confidence:2))
            }
        }
        require(pts.count==12288,"probe frame shape")
        require(trial.append(view:View(timestamp:1+Double(frame)*0.25,
                                      camera:SIMD3(dx,0,0), trusted:true),points:pts),"raw fixture append")
        sent += pts.count
    }
    let start=DispatchTime.now().uptimeNanoseconds
    let r=trial.finish()!
    let ms=Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
    checkSets(r,cap,budget)
    require(r.rawCount==cap && sent-r.rawCount==0, "capture window wrap")
    require(trial.finish()==nil && trial.winnerSlots()==nil,"stale finish")
    print("DEVICE-SHAPE synthetic plane raw/ring/winners/strict/proposed/confirmed/retained",
          [sent,r.rawCount,r.winnerSlots.count,r.strictSlots.count,r.proposedSlots.count,
           r.confirmedSlots.count,r.retainedSlots.count],"single finish ms",ms)
}

projectionCheck()
transactions()
geometry()
deviceGridCheck()
if CommandLine.arguments.contains("--stress") {
    for n in [119999,120000,120001,240001] { edge(n) }
}
