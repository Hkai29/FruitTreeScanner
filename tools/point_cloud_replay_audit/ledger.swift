import Foundation
typealias L = ViewLedger
let p = SIMD3<Float>(0,0,-1)
let c = SIMD3<Float>.zero
let side = SIMD3<Float>(0.15,0,0)
func v(_ t: Double,_ camera:SIMD3<Float>,_ trusted:Bool=true) -> L.View {
 L.View(timestamp:t,camera:camera,trusted:trusted)
}
func hit(_ x:Float=0,_ confidence:Float=2) -> L.Return {
 L.Return(position:p+SIMD3<Float>(x,0,0),confidence:confidence)
}
func check(_ flag:Bool,_ text:String) { if !flag { fatalError(text) } }
func pair(_ b:L.View,_ other:L.Return=hit()) -> Bool {
 let l = L(capacity:2)
 let t0=l.reserve(start:0,length:1,view:v(1,c))!
 guard let t1=l.reserve(start:1,length:1,view:b) else {
    check(!b.timestamp.isFinite || b.timestamp < 1,"unexpected refusal")
    check(l.complete(t0,succeeded:true) && l.readyIdentity() == nil && l.reset(), "timestamp failure didn't poison")
    return false
 }
 check(l.complete(t1,succeeded:true) && l.readyIdentity()==nil,"out-of-order read")
 check(l.complete(t0,succeeded:true),"first completion")
 return l.corroborated(expected:l.readyIdentity()!,proposals:[0]) { $0==0 ? hit() : other } == [0]
}
check(pair(v(1.2,side)), "independent pair lost")
check(!pair(v(1.2,c)), "same camera")
check(!pair(v(1.2,SIMD3(0,0,0.35))),"axial")
check(!pair(v(1.2,SIMD3(0.005,0,0))),"jitter")
check(!pair(v(1.2,SIMD3(0.084,0,0))),"angle too small")
check(!pair(v(1,side)), "same time")
check(!pair(v(1.05,side)), "temporal separation")
check(!pair(v(1.3,side,false)), "untrusted")
check(!pair(v(Double.nan,side)), "nonfinite time")
check(!pair(v(1.3,SIMD3(.nan,0,0))), "nonfinite pose")
check(!pair(v(1.2,side),hit(0,1)), "low conf")
check(!pair(v(1.2,side),hit(0.006)), "far point")
check(!pair(v(1.2,side),hit(.nan)), "nan point")
check(!pair(v(1.2,side),hit(.infinity)), "infinite point")
check(pair(v(1.2,side),hit(-0.0049)), "adjacent cell")
print("independence, malformed and nearby query checks passed")
check(!pair(v(1.2,SIMD3(0,0,-2))),"opposite collinear views")
check(!pair(v(0.5,side)) && !pair(v(-0.5,side)), "time reset")
let l = L(capacity:5,maxRanges:3,maxPending:2,maxProposals:2)
let foreign = L(capacity:5)
let ft=foreign.reserve(start:0,length:3,view:v(1,c))!
let t0=l.reserve(start:0,length:3,view:v(1,c))!
let t1=l.reserve(start:3,length:4,view:v(2,side))!
check(!l.complete(ft,succeeded:true) && !l.reset() && l.readyIdentity()==nil,"epoch ownership")
check(l.reserve(start:2,length:1,view:v(3,c))==nil,"pending overflow")
check(l.complete(t1,succeeded:true) && l.readyIdentity()==nil,"overlapping early read")
check(l.complete(t0,succeeded:true) && !l.complete(t0,succeeded:true),"ticket reuse")
let old=l.readyIdentity()!
check(l.corroborated(expected:old,proposals:[2]) { _ in
 check(l.readyIdentity()==nil && !l.reset() && l.reserve(start:2,length:1,view:v(3,c))==nil,"lease violation")
 check(l.corroborated(expected:old,proposals:[2],read:{ _ in hit() })==nil,"nested read")
 return hit()
} == [2],"wrap")
check(l.corroborated(expected:old,proposals:[2,3,4],read:{_ in hit()})==nil,"proposal cap")
check(l.corroborated(expected:old,proposals:[-1],read:{_ in hit()})==nil,"invalid proposal")
check(l.reset(),"reset")
let pending = l.reserve(start:0,length:3,view:v(1,c))!
check(!l.complete(t0,succeeded:true) && l.readyIdentity()==nil, "stale ticket")
check(l.complete(pending,succeeded:false) && l.readyIdentity()==nil,"GPU poison")
check(l.reserve(start:3,length:1,view:v(3,c))==nil && l.reset(),"recover")
check(l.corroborated(expected:old,proposals:[2],read:{ _ in hit() })==nil,"stale identity")
print("generation, lease, stale callback, overlapping pending and poison checks passed")
var iterations=0
for cap in [1,2,5,11,31] {
 for rangeLimit in [1,2,3,8] {
  let ring = L(capacity:cap,maxRanges:rangeLimit)
  var owner = Array(repeating:-1,count:cap), next=0
  for i in 0..<150 {
   let size=1+(i*7+i*i*13+3)%cap
   let t=ring.reserve(start:next,length:size,view:v(Double(i),i%2==0 ? c:side))!
   for j in 0..<size {owner[(next+j)%cap]=i}
   next=(next+size)%cap
   check(ring.complete(t,succeeded:true),"complete")
   let id=ring.readyIdentity()!
   let expected=owner.indices.filter{owner[$0]>=max(0,i-rangeLimit+1)}
   var seen=Set<Int>()
   _=ring.corroborated(expected:id,proposals:Set(owner.indices)) { slot in
     seen.insert(slot)
     return nil
   }
   check(seen==Set(expected),"slot coverage \(cap) \(rangeLimit) \(i)")
   for slot in owner.indices {
    let kept=ring.corroborated(expected:id,proposals:[slot],read:{_ in hit()})!
    let expectedKeep=expected.contains(slot) && expected.contains { owner[$0]%2 != owner[slot]%2 }
    check(kept.contains(slot)==expectedKeep,"ring state \(cap) \(rangeLimit) \(i) \(slot)")
    iterations+=1
   }
  }
 }
}
print(iterations,"slot comparisons passed")
let m = L(capacity:3)
let mt = m.reserve(start:0,length:2,view:v(1,c))!
let mt2 = m.reserve(start:2,length:1,view:v(2,side))!
m.complete(mt,succeeded:true);m.complete(mt2,succeeded:true)
let confirmed=m.corroborated(expected:m.readyIdentity()!,proposals:[0,1],read:{ i in [hit(-0.002),hit(0.002),hit()][i] })!
check(confirmed.count == 1,"shared witness inflation")
print("timestamp poison, collinearity and shared-witness checks passed")

let locked=L(capacity:2)
let q=locked.reserve(start:0,length:1,view:v(1,c))!
let q2=locked.reserve(start:1,length:1,view:v(2,side))!
locked.complete(q,succeeded:true); locked.complete(q2,succeeded:true)
let lid=locked.readyIdentity()!
let entered=DispatchSemaphore(value:0)
let release=DispatchSemaphore(value:0)
let worker=DispatchGroup()
worker.enter()
DispatchQueue.global().async {
 defer { worker.leave() }
 var once=false
 let result=locked.corroborated(expected:lid,proposals:[0]) { _ in
  if !once {
   once=true
   entered.signal()
   precondition(release.wait(timeout:.now()+5) == .success)
  }
  return hit()
 }
 precondition(result == [0])
}
check(entered.wait(timeout:.now()+5) == .success,"lease stall")
for _ in 0..<1000 {
 check(!locked.reset(),"concurrent reset")
 check(locked.reserve(start:0,length:1,view:v(3,c))==nil,"concurrent write")
 check(locked.readyIdentity()==nil,"concurrent identity")
 check(locked.corroborated(expected:lid,proposals:[0],read:{_ in hit()})==nil,"concurrent lease")
}
release.signal()
check(worker.wait(timeout:.now()+5) == .success && locked.readyIdentity()==lid,"failed unlock")
print("4,000 competing operations refused while held across two threads")
let cost=L(capacity:512000)
for j in 0..<512 {
 let t=cost.reserve(start:j*1000,length:1000,view:v(Double(j),c))!
 check(cost.complete(t,succeeded:true),"cost ticket")
}
let addresses = Set(0..<120000)
let start=DispatchTime.now().uptimeNanoseconds
let outcome=cost.corroborated(expected:cost.readyIdentity()!,proposals:addresses) { i in
 L.Return(position:SIMD3<Float>(Float(i%1000)*0.01,Float(i/1000)*0.01,-1),confidence:2)
}
let elapsed=Double(DispatchTime.now().uptimeNanoseconds-start)/1e6
check(outcome?.isEmpty == true,"all-static false corroboration")
print("512k raw, 120k proposals, no matches, single scan elapsed ms",elapsed)
