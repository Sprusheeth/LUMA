import CoreImage
import Foundation
import JavaScriptCore

extension Merge {
    /// Match every candidate to the autofocus frame, never to a previous
    /// estimate. Reject uncertain frames rather than accumulating drift.
    func alignStack(_ images: [CIImage], js: JSContext) throws -> [CIImage] {
        let plan = try registration(count: images.count, js: js) { images[$0] }
        return plan.frames.map { plan.apply(images[$0.index], transform: $0.transform) }
    }

    struct Registration {
        let frames: [(index: Int, transform: CGAffineTransform)]
        let crop: CGRect
        func apply(_ image: CIImage, transform: CGAffineTransform) -> CIImage {
            let aligned = transform.isIdentity ? image : image.transformed(by: transform)
            return aligned.cropped(to: crop).transformed(by: .init(translationX: -crop.minX, y: -crop.minY))
        }
    }

    // Retain transforms and small samples only. Release each decoder before opening the next.
    func registration(count: Int, js: JSContext, load: (Int) throws -> CIImage) throws -> Registration {
        guard count >= 2,
              let matcher = js.objectForKeyedSubscript("registerStack"), !matcher.isUndefined else {
            throw Problem("Focus alignment needs two frames and the registration script.")
        }
        let rect = try autoreleasepool { try load(0).extent }
        let longest = max(rect.width, rect.height)
        guard rect.origin == .zero,
              min(rect.width, rect.height) / longest >= 0.4 else {
            throw Problem("Use matching focus frames with a standard photo aspect ratio.")
        }
        let widths = [min(160, Int(longest)), min(640, Int(longest))]
        let dimensions = widths.map { side -> (Int, Int) in
            let ratio = CGFloat(side) / longest
            return (Int((rect.width * ratio).rounded()), Int((rect.height * ratio).rounded()))
        }
        let anchors = try autoreleasepool {
            let reference = try load(0)
            return try dimensions.map { size in try plane(reference, size.0, size.1) }
        }
        var aligned: [(Int,CGAffineTransform)] = [(0,.identity)]
        var overlap = rect
        for frameIndex in 1..<count {
            try Task.checkCancellation()
            let transform = try autoreleasepool { () throws -> CGAffineTransform? in
                let image = try load(frameIndex)
                guard image.extent == rect else { throw Problem("Choose matching dimensions and orientation.") }
                var dx = 0.0, dy = 0.0, zoom = 1.0, roll = 0.0
                for (index, size) in dimensions.enumerated() {
                    let (w, h) = size
                    let pixels = try plane(image, w, h)
                    let estimate: [Double] = index == 0 ? [] : [dx * Double(w), dy * Double(h), zoom, roll]
                    let args: [Any] = [anchors[index], pixels, w, h, estimate]
                    let output = matcher.call(withArguments: args)
                    if js.exception != nil { throw Problem("Focus registration could not run.") }
                    guard let values = output?.toArray() as? [NSNumber], values.count == 5 else { return nil }
                    dx = values[0].doubleValue / Double(w)
                    dy = values[1].doubleValue / Double(h)
                    zoom = values[2].doubleValue
                    roll = values[4].doubleValue
                    guard abs(roll) < 0.052 else { return nil }
                    guard abs(dx) <= 0.066, abs(dy) <= 0.066, abs(zoom - 1) <= 0.061 else { return nil }
                }
                // JavaScript estimates offsets from the image center in top-left
                // image coordinates. Core Image's positive y direction is up.
                let a = CGFloat(zoom * cos(roll)), b = CGFloat(-zoom * sin(roll))
                // A focus change alone can move the correlation maximum a
                // fraction of a pixel. Avoid resampling if even the largest
                // possible corner displacement is below half a source pixel.
                let shift = hypot(CGFloat(dx) * rect.width, CGFloat(dy) * rect.height)
                let corner = hypot(rect.midX,rect.midY) * hypot(a-1,b)
                if shift + corner < 0.48 { return .identity }
                let tx = (1 - a) * rect.midX + b * rect.midY + CGFloat(dx) * rect.width
                let ty = (1 - a) * rect.midY - b * rect.midX - CGFloat(dy) * rect.height
                return CGAffineTransform(a: a, b: b, c: -b, d: a, tx: tx, ty: ty)
            }
            guard let transform else { continue }
            #if os(macOS)
            FileHandle.standardError.write(Data("Estimated transform \(transform)\n".utf8))
            #endif
            aligned.append((frameIndex, transform))
            // A rotated bounding box includes empty corners. Inset both
            // axes until every corner maps inside the source rectangle.
            let scale = hypot(transform.a, transform.b)
            let margin = abs(transform.b) * max(rect.width, rect.height) / 2
            let centre = CGPoint(x: rect.midX, y: rect.midY).applying(transform)
            let w = scale * rect.width - 2 * margin
            let h = scale * rect.height - 2 * margin
            overlap = overlap.intersection(CGRect(x: centre.x-w/2, y: centre.y-h/2, width: w, height: h))
        }
        guard aligned.count >= 2, aligned.count * 2 >= count else {
            throw Problem("Not enough frames matched. Use a textured subject and keep the phone still.")
        }
        // Round inward and exclude interpolated border pixels. A CGRect.integral
        // expansion could otherwise introduce an empty row into the fused image.
        let x = ceil(overlap.minX) + 2
        let y = ceil(overlap.minY) + 2
        let crop = CGRect(x: x, y: y, width: floor(overlap.maxX) - 2 - x,
                          height: floor(overlap.maxY) - 2 - y)
        guard crop.width >= 64, crop.height >= 64 else { throw Problem("Not enough common image area.") }
        return Registration(frames: aligned, crop: crop)
    }
}
