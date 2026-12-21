// Normalized actuator positions, not subject distances. These thresholds
// are conservative starting values for device tests, not lens calibration.
struct SweepPlan {
    let positions: [Float]

    static let stackPixelLimit = 100_000_000

    init(center: Float, exposureSeconds: Double, iso: Float, constrained: Bool,
         framePixels: Int = 12_000_000) {
        let count: Int
        if constrained || !exposureSeconds.isFinite || exposureSeconds <= 0 ||
            !iso.isFinite || iso <= 0 || exposureSeconds >= 1.0 / 40 || iso >= 800 {
            count = 3
        } else if exposureSeconds <= 1.0 / 120 && iso <= 250 &&
                    framePixels <= Self.stackPixelLimit / 7 {
            count = 7
        } else {
            count = 5
        }

        let anchor: Float = center.isFinite ? min(1, max(0, center)) : 0.5
        let step: Float = 0.025
        // Move the scan inward at either end of travel. Keep the actual AF
        // frame as the registration reference even when it is off-center.
        let left = min(Int(anchor / step), max(count/2, count - 1 - Int((1-anchor) / step)))
        let right = count - 1 - left
        var offsets = Array((-left)...right).filter { $0 != 0 }
        if left > right { offsets.reverse() }
        positions = [anchor] + offsets.map { min(1, max(0, anchor + Float($0) * step)) }
    }
}
