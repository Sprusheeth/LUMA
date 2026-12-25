import Foundation

enum NativeSize {
    static func tier(_ pixels:Int) -> String? {
        switch pixels {
        case 11_000_000...13_000_000: return "12 MP"
        case 23_000_000...25_000_000: return "24 MP"
        case 47_000_000...50_000_000: return "48 MP"
        default: return nil
        }
    }
    static func title(_ pixels:Int) -> String {
        String(format:"%.2f MP",Double(pixels)/1_000_000)
    }
}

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

    // Two user-marked lens positions, in either order. Begin at the sampled
    // plane closest to the latest autofocus reading, then cover the full span.
    static func bracket(_ a:Float, _ b:Float, anchor:Float, count:Int) -> [Float]? {
        guard [5,9,15].contains(count), a.isFinite, b.isFinite, anchor.isFinite,
              (0...1).contains(a), (0...1).contains(b), abs(a-b) >= 0.005 else { return nil }
        let lower = min(a,b), upper = max(a,b)
        var values = (0..<count).map { lower + Float($0) / Float(count-1) * (upper-lower) }
        values[count-1] = upper
        let nearest = values.indices.min { abs(values[$0]-anchor) < abs(values[$1]-anchor) } ?? 0
        let first = values.remove(at:nearest)
        if first > (lower + upper) / 2 { values.reverse() }
        return [first] + values
    }

    init(center: Float, exposureSeconds: Double, iso: Float, constrained: Bool, wide: Bool = false) {
        let count: Int
        if constrained || !exposureSeconds.isFinite || exposureSeconds <= 0 ||
            !iso.isFinite || iso <= 0 || exposureSeconds >= 1.0 / 20 || iso >= 1600 {
            count = 3
        } else if exposureSeconds <= 1.0 / 120 && iso <= 250 {
            count = 7
        } else {
            count = 5
        }

        let anchor: Float = center.isFinite ? min(1, max(0, center)) : 0.5
        let step: Float = wide && count >= 5 ? 0.055 : 0.04
        // Move the scan inward at either end of travel. Keep the actual AF
        // frame as the registration reference even when it is off-center.
        let left = min(Int(anchor / step), max(count/2, count - 1 - Int((1-anchor) / step)))
        let right = count - 1 - left
        var offsets = Array((-left)...right).filter { $0 != 0 }
        if left > right { offsets.reverse() }
        positions = [anchor] + offsets.map { min(1, max(0, anchor + Float($0) * step)) }
    }
}


struct StackReport {
    let targets: [Float]
    let aligned: [Int]
    let studio: Bool
    let balanced: Bool
    var processing = ""
    var summary: String { "\(aligned.count)/\(targets.count) aligned" }
    var note: String {
        var lines = [summary + (balanced ? " · Balanced" : " · Quality")]
        if !processing.isEmpty { lines.append(processing) }
        let used = aligned.compactMap { targets.indices.contains($0) ? targets[$0] : nil }
        if !studio, let low = targets.min(), let high = targets.max(),
           let first = used.min(), let last = used.max() {
            func span(_ a: Float, _ b: Float) -> String {
                String(format:"%.3f–%.3f", locale:Locale(identifier:"en_US_POSIX"), Double(a), Double(b))
            }
            lines.append("Lens targets " + span(low,high))
            lines.append("Aligned range " + span(first,last))
            if low != first && high != last { lines.append("Both endpoints dropped") }
            else if low != first || high != last { lines.append("One endpoint dropped") }
        }
        return lines.joined(separator:"\n")
    }
}

enum SaveRoute: Equatable {
    case single, proxy, movie, composite, firstFrame, recovery

    static func resolve(retry: Bool, proxy: Bool, movie: Bool, burst: Bool, fallback: Bool) -> Self {
        if retry { return .recovery }
        if movie { return .movie }
        if proxy { return .proxy }
        if burst { return fallback ? .firstFrame : .composite }
        return .single
    }

    func success(mode: String, includesAnchor: Bool) -> String {
        switch self {
        case .recovery: return "Earlier capture saved to Photos"
        case .movie: return "Video saved to Photos"
        case .proxy: return mode + " sent to Photos for processing"
        case .single: return mode + " original saved to Photos"
        case .firstFrame: return mode + " · first frame saved to Photos only"
        case .composite: return mode + (includesAnchor ? " + original saved to Photos" : " saved to Photos")
        }
    }

    func needsDetail(enabled: Bool, raw: Bool) -> Bool {
        self == .single && enabled && !raw
    }
}
