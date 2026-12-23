import CoreImage
import Foundation
import JavaScriptCore

extension Merge {
    /// Imported stacks without lens positions use direct matches only.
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
    func registration(count: Int, js: JSContext, positions: [Float]? = nil,
                      load: (Int) throws -> CIImage) throws -> Registration {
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
        // The return value is a centre-relative pose in normalized coordinates.
        func match(_ reference: [[UInt8]], _ samples: [[UInt8]]) throws -> [Double]? {
            var pose = [Double]()
            for (index, size) in dimensions.enumerated() {
                let (w, h) = size
                let estimate: [Double] = pose.isEmpty ? [] : [pose[0]*Double(w), pose[1]*Double(h), pose[2], pose[3]]
                let args: [Any] = [reference[index], samples[index], w, h, estimate]
                let output = matcher.call(withArguments: args)
                if js.exception != nil { throw Problem("Focus registration could not run.") }
                guard let values = output?.toArray() as? [NSNumber], values.count == 5 else { return nil }
                let dx = values[0].doubleValue / Double(w), dy = values[1].doubleValue / Double(h)
                let zoom = values[2].doubleValue, roll = values[4].doubleValue
                guard abs(roll) < 0.052, abs(dx) <= 0.066, abs(dy) <= 0.066,
                      abs(zoom - 1) <= 0.061 else { return nil }
                pose = [dx, dy, zoom, roll]
            }
            return pose
        }
        func imageTransform(_ pose: [Double]) -> CGAffineTransform {
            let dx = CGFloat(pose[0])*rect.width, dy = CGFloat(pose[1])*rect.height
            // JS uses top-left coordinates, whereas Core Image's y axis points up.
            let a = CGFloat(pose[2]*cos(pose[3])), b = CGFloat(-pose[2]*sin(pose[3]))
            let corner = hypot(rect.midX,rect.midY) * hypot(a-1,b)
            if hypot(dx,dy) + corner < 0.48 { return .identity }
            let tx = (1 - a) * rect.midX + b * rect.midY + dx
            let ty = (1 - a) * rect.midY - b * rect.midX - dy
            return CGAffineTransform(a:a,b:b,c:-b,d:a,tx:tx,ty:ty)
        }
        var aligned: [(Int,CGAffineTransform)] = [(0,.identity)]
        var overlap = rect
        var order = Array(1..<count)
        if let positions {
            guard positions.count == count, positions.allSatisfy({ (0...1).contains($0) }) else {
                throw Problem("Invalid focus positions.")
            }
            order.sort { abs(positions[$0]-positions[0]) < abs(positions[$1]-positions[0]) }
        }
        // Process from the anchor outwards on both sides. Cache only the last
        // direct match on each side. A recovered frame never becomes a bridge.
        var neighbours: [Bool:(samples:[[UInt8]], pose:[Double])] = [:]
        for frameIndex in order {
            try Task.checkCancellation()
            let samples = try autoreleasepool {
                let image = try load(frameIndex)
                guard image.extent == rect else { throw Problem("Choose matching dimensions and orientation.") }
                return try dimensions.map { size in try plane(image,size.0,size.1) }
            }
            let resolved = try autoreleasepool { () throws -> [Double]? in
                if let pose = try match(anchors, samples) {
                    if let positions, positions[frameIndex] != positions[0] {
                        neighbours[positions[frameIndex] < positions[0]] = (samples, pose)
                    }
                    return pose
                }
                guard let positions, positions[frameIndex] != positions[0],
                      let neighbour = neighbours[positions[frameIndex] < positions[0]],
                      let verify = js.objectForKeyedSubscript("verifyStackBridge"), !verify.isUndefined,
                      let local = try match(neighbour.samples, samples) else { return nil }
                let (w,h) = dimensions[0]
                let args: [Any] = [anchors[0], samples[0], w, h, neighbour.pose, local]
                let result = verify.call(withArguments:args)
                if js.exception != nil { throw Problem("Focus range verification failed.") }
                guard let values = result?.toArray() as? [NSNumber], values.count == 4 else { return nil }
                return values.map { $0.doubleValue }
            }
            guard let resolved else { continue }
            let transform = imageTransform(resolved)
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
        return Registration(frames: aligned.sorted { $0.0 < $1.0 }, crop: crop)
    }
}
