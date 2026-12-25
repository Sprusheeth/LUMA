import Foundation

@main
enum PlanTests {
    static func main() {
        precondition(NativeSize.tier(4032*3024) == "12 MP")
        precondition(NativeSize.tier(5712*4284) == "24 MP")
        precondition(NativeSize.tier(7984*5988) == "48 MP")
        precondition(NativeSize.tier(8064*6048) == "48 MP")
        precondition(NativeSize.tier(3840*2160) == nil)
        precondition(NativeSize.title(8064*6048).hasPrefix("48.77"))
        for center: Float in [0,0.5,1] {
            let standard = SweepPlan(center:center, exposureSeconds:0.005, iso:100, constrained:false)
            let wide = SweepPlan(center:center, exposureSeconds:0.005, iso:100, constrained:false, wide:true)
            precondition(wide.positions.first == center && Set(wide.positions).count == standard.positions.count)
            precondition(wide.positions.allSatisfy { (0...1).contains($0) })
            precondition(wide.positions.max()! - wide.positions.min()! > standard.positions.max()! - standard.positions.min()!)
        }
        for retry in [true,false] {
            for burst in [true,false] {
                for fallback in [true,false] {
                    let route = SaveRoute.resolve(retry:retry,proxy:false,movie:false,burst:burst,fallback:fallback)
                    if retry { precondition(route == .recovery) }
                    else if burst { precondition(route == (fallback ? .firstFrame : .composite)) }
                    else { precondition(route == .single) }
                    precondition(route.needsDetail(enabled:true,raw:false) == (!retry && !burst))
                    precondition(!route.needsDetail(enabled:false,raw:false))
                    precondition(!route.needsDetail(enabled:true,raw:true))
                    let message = route.success(mode:"Photo",includesAnchor:false)
                    precondition(message.contains("first frame") == (!retry && burst && fallback))
                }
            }
        }
        precondition(SaveRoute.resolve(retry:false,proxy:true,movie:false,burst:false,fallback:false) == .proxy)
        precondition(SaveRoute.resolve(retry:false,proxy:false,movie:true,burst:false,fallback:false) == .movie)
        let policies: [(Double, Float, String, Bool)] = [
            (1.0/120, Float(250), "Off", true), (1.0/119, 100, "Off", false),
            (1.0/240, 251, "Off", false), (1.0/240, 80, "On", false),
            (1.0/240, 80, "Auto", false), (Double.nan, 80, "Off", false),
            (1.0/240, Float.infinity, "Off", false), (0, 0, "Off", false)
        ]
        for (time, iso, flash, expected) in policies {
            precondition(CapturePolicy.preferDetail(seconds:time,iso:iso,flash:flash) == expected)
        }
        print("Passed 8 automatic resolution checks.")
        let cases: [(Double, Float, Bool, Int)] = [
            (1.0/200, 120, false, 7),
            (1.0/120, 250, false, 7),
            (1.0/100, 250, false, 5),
            (1.0/200, 251, false, 5),
            (1.0/60, 500, false, 5),
            (1.0/40, 100, false, 5),
            (1.0/1000, 800, false, 5),
            (1.0/20, 100, false, 3),
            (1.0/21, 1599, false, 5),
            (1.0/1000, 1600, false, 3),
            (1.0/200, 120, true, 3),
            (0, 120, false, 3),
            (.nan, 120, false, 3),
            (1.0/200, .infinity, false, 3)
        ]
        var checked = 0
        for (seconds, iso, constrained, expected) in cases {
            let centers: [Float] = (0...1000).map { Float($0)/1000 } + [-1, 2, .nan, .infinity]
            for center in centers {
                let plan = SweepPlan(center: center, exposureSeconds: seconds, iso: iso, constrained: constrained)
                let p = plan.positions
                let anchor: Float = center.isFinite ? min(1, max(0, center)) : 0.5
                precondition(p.count == expected && p.first == anchor, "Wrong count or anchor \(p)")
                precondition(p.allSatisfy { $0.isFinite && (0...1).contains($0) })
                let ordered = p.sorted()
                for i in 1..<ordered.count {
                    precondition(abs(ordered[i] - ordered[i-1] - 0.04) < 0.0001, "Uneven steps \(p)")
                }
                checked += 1
            }
        }
        let report = StackReport(targets:[0.5,0.42,0.46,0.54,0.58], aligned:[0,2,3], studio:false, balanced:true)
        precondition(report.summary == "3/5 aligned")
        precondition(report.note.contains("0.420–0.580") && report.note.contains("0.460–0.540"))
        precondition(report.note.contains("Both endpoints dropped"))
        let complete = StackReport(targets:[0.2,0.3], aligned:[0,1], studio:true, balanced:false)
        precondition(!complete.note.contains("dropped") && complete.summary == "2/2 aligned")
        let pairs:[(Float,Float)] = [(0,1),(0.34,0.16),(0.89,0.91)]
        for n in [5,9,15] {
            for (a,b) in pairs {
                let values = SweepPlan.bracket(a,b,anchor:b,count:n)!
                precondition(values.count == n && Set(values).count == n && values.first == b)
                precondition(values.min() == min(a,b) && values.max() == max(a,b))
            }
        }
        precondition(SweepPlan.bracket(0.04,0.041,anchor:0.04,count:9) == nil)
        precondition(SweepPlan.bracket(.nan,1,anchor:0,count:9) == nil)
        print("Passed manual macro bracket checks.")
        precondition(SweepPlan.supportsImmediate(8064 * 6048))
        precondition(SweepPlan.supportsImmediate(4032 * 3024))
        precondition(!SweepPlan.supportsImmediate(5712 * 4284))
        precondition(!SweepPlan.supportsImmediate(0))
        print("Passed \(checked) focus sweep cases.")
    }
}
