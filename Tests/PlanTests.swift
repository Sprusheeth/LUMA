import Foundation

@main
enum PlanTests {
    static func main() {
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
            (1.0/40, 100, false, 3),
            (1.0/1000, 800, false, 3),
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
                    precondition(abs(ordered[i] - ordered[i-1] - 0.025) < 0.0001, "Uneven steps \(p)")
                }
                checked += 1
            }
        }
        for pixels in [12_192_768, 14_285_714, 14_285_715, 16_000_000] {
            let plan = SweepPlan(center: 0.5, exposureSeconds: 1.0/200, iso: 100,
                                 constrained: false, framePixels: pixels)
            precondition(plan.positions.count == (pixels <= 14_285_714 ? 7 : 5))
            precondition(plan.positions.count * pixels <= SweepPlan.stackPixelLimit)
            checked += 1
        }
        print("Passed \(checked) focus sweep cases.")
    }
}
