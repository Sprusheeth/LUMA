// A conservative starting policy. Only a device comparison can calibrate it.
enum CapturePolicy {
    static func preferDetail(seconds: Double, iso: Float, flash: String) -> Bool {
        seconds.isFinite && seconds > 0 && seconds <= 1.0/120 &&
        iso.isFinite && iso > 0 && iso <= 250 && flash == "Off"
    }
}

// Normalized actuator positions, not subject distances. These thresholds
// are conservative starting values for device tests, not lens calibration.
struct SweepPlan {
    let positions: [Float]

    // Intermediate photo sizes require deferred delivery. A stack needs final files.
    static func supportsImmediate(_ pixels: Int) -> Bool {
        pixels > 0 && (pixels <= 16_000_000 || pixels > 26_000_000)
    }

    init(center: Float, exposureSeconds: Double, iso: Float, constrained: Bool) {
        let count: Int
        if constrained || !exposureSeconds.isFinite || exposureSeconds <= 0 ||
            !iso.isFinite || iso <= 0 || exposureSeconds >= 1.0 / 40 || iso >= 800 {
            count = 3
        } else if exposureSeconds <= 1.0 / 120 && iso <= 250 {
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
