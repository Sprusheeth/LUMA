import CoreImage
import ImageIO
import JavaScriptCore
import Foundation

struct Problem: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

struct Merge {
    let ci = CIContext(options: [.cacheIntermediates: false])
    let gray = CGColorSpaceCreateDeviceGray()

    func plane(_ image: CIImage, _ w: Int, _ h: Int) throws -> [UInt8] {
        let size = image.extent.size
        let small = image.applyingFilter("CILanczosScaleTransform", parameters: [
            kCIInputScaleKey: CGFloat(h)/size.height,
            kCIInputAspectRatioKey: CGFloat(w)*size.height/(CGFloat(h)*size.width)])
        let bounds = CGRect(x: 0,y: 0,width: w,height: h)
        guard let cg = ci.createCGImage(small, from: bounds),
              let ctx = CGContext(data: nil,width: w,height: h,bitsPerComponent: 8,
                                  bytesPerRow: w,space: gray,bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let p = ctx.data else { throw Problem("Could not sample image.") }
        ctx.draw(cg,in: bounds)
        return Array(UnsafeBufferPointer(start: p.assumingMemoryBound(to: UInt8.self),count: w*h))
    }

    func run(_ urls: [URL], columns: Int, scriptURL: URL? = nil) throws -> URL {
        guard (2...9).contains(urls.count), columns >= 0, columns <= urls.count,
              columns == 0 || urls.count.isMultiple(of: columns) else {
            throw Problem("Use 2–9 frames and complete mosaic rows.")
        }
        guard let js = JSContext(),
              let code = scriptURL ?? Bundle.main.url(forResource: "register",withExtension: "js") else {
            throw Problem("Select at least two frames and check the app resources.")
        }
        js.evaluateScript(try String(contentsOf: code,encoding: .utf8))
        let images = try urls.map { url -> CIImage in
            guard let im = CIImage(contentsOf: url,options: [.applyOrientationProperty: true]),
                  im.extent.width >= 128, im.extent.height >= 128,
                  im.extent.width*im.extent.height <= 52_000_000 else {
                throw Problem("Use JPEG or HEIF images from 128 px per side up to 52 MP.")
            }
            return im.transformed(by: .init(translationX: -im.extent.minX,y: -im.extent.minY))
        }
        let rect = images[0].extent
        guard images.allSatisfy({$0.extent == rect}) else { throw Problem("Choose matching dimensions and orientation.") }
        guard max(rect.width,rect.height) <= 16384, min(rect.width,rect.height)*96 >= max(rect.width,rect.height) else {
            throw Problem("Use a smaller image with a conventional aspect ratio.")
        }
        if columns == 0 {
            guard rect.width * rect.height * CGFloat(images.count) <= CGFloat(SweepPlan.stackPixelLimit) else {
                throw Problem("Focus stacks support up to 100 MP across all inputs. Try fewer or smaller frames.")
            }
            let registered = try alignStack(images, js: js)
            let fused = try fuse(registered)
            return try export(fused, bounds: fused.extent)
        }
        var points = [CGPoint.zero]
        for i in 1..<images.count {
            try Task.checkCancellation()
            let axis = i % columns == 0 ? 2 : 1
            let ref = axis == 2 ? i-columns : i-1
            var guess: [Double] = []
            for side in [192, 960] {
                let scale = CGFloat(side)/max(rect.width,rect.height)
                let w = Int((rect.width*scale).rounded()), h = Int((rect.height*scale).rounded())
                let a = try plane(images[ref],w,h), b = try plane(images[i],w,h)
                let prior: Any = guess.isEmpty ? (NSNull() as Any) : (guess as Any)
                guard let out = js.objectForKeyedSubscript("register")?.call(withArguments: [a,b,w,h,axis,prior]),
                      let values = out.toArray() as? [NSNumber], values.count == 3 else {
                    throw Problem("Cannot align frame \(i+1). Check order, texture and overlap.")
                }
                guess = [values[0].doubleValue,values[1].doubleValue]
                if side == 192 { guess = guess.map { $0*5 } }
                else {
                    var dx = (CGFloat(guess[0])*rect.width/CGFloat(w)).rounded()
                    var dy = -(CGFloat(guess[1])*rect.height/CGFloat(h)).rounded()
                    let shared = rect.intersection(rect.offsetBy(dx:dx,dy:dy))
                    let n = min(320,Int(min(shared.width,shared.height)))
                    if n >= 96 {
                        let patch = CGRect(x:floor(shared.midX)-CGFloat(n/2),y:floor(shared.midY)-CGFloat(n/2),width:CGFloat(n),height:CGFloat(n))
                        func sample(_ im:CIImage) throws -> [UInt8] {
                            let local = im.cropped(to:patch).transformed(by:.init(translationX:-patch.minX,y:-patch.minY))
                            return try plane(local,n,n)
                        }
                        let first = try sample(images[ref])
                        let second = try sample(images[i].transformed(by:.init(translationX:dx,y:dy)))
                        if let fine = js.objectForKeyedSubscript("register")?.call(withArguments:[first,second,n,n,0,[0,0]]),
                           let shift = fine.toArray() as? [NSNumber],shift.count == 3,shift[2].doubleValue > 0.75 {
                            dx += CGFloat(shift[0].doubleValue)
                            dy -= CGFloat(shift[1].doubleValue)
                        }
                    }
                    points.append(CGPoint(x:points[ref].x+dx,y:points[ref].y+dy))
                }
            }
        }
        var result = images[0], bounds = rect
        for i in 1..<images.count {
            let p = points[i]
            let next = images[i].transformed(by: .init(translationX: p.x,y: p.y))
            let r = next.extent
            bounds = bounds.union(r)
            guard !bounds.isEmpty, bounds.width*bounds.height <= 110_000_000,
                  max(bounds.width,bounds.height) <= 16384 else {
                throw Problem("Output exceeds the 110 MP or 16,384 px limit. Try fewer or smaller frames.")
            }
            do {
                var tile = next
                func fade(_ a: CGPoint,_ b: CGPoint) {
                    let gradient = CIFilter(name: "CILinearGradient",parameters: [
                        "inputPoint0": CIVector(cgPoint:a),"inputPoint1": CIVector(cgPoint:b),
                        "inputColor0": CIColor.clear,"inputColor1": CIColor.white])!.outputImage!
                    tile = tile.applyingFilter("CISourceInCompositing",parameters: [kCIInputBackgroundImageKey: gradient]).cropped(to:r)
                }
                if i % columns != 0 { fade(CGPoint(x:r.minX,y:0),CGPoint(x:r.minX+r.width*0.14,y:0)) }
                if i >= columns { fade(CGPoint(x:0,y:r.maxY),CGPoint(x:0,y:r.maxY-r.height*0.14)) }
                result = tile.composited(over:result)
            }
        }
        return try export(result,bounds:bounds)
    }

    // Difference of Gaussians suppresses pixel noise and low-frequency shading.
    // Blur the absolute response over a neighborhood so adjacent pixels agree.
    // Compute on the full image graph before asking Core Image for each strip.
    private func focusMap(_ image: CIImage) -> CIImage {
        let luminance = image.clampedToExtent()
            .applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 0])
        let fine = luminance.applyingGaussianBlur(sigma: 0.72)
        let coarse = luminance.applyingGaussianBlur(sigma: 2.4)
        return fine.applyingFilter("CIDifferenceBlendMode", parameters: [kCIInputBackgroundImageKey: coarse])
            .applyingGaussianBlur(sigma: 3.5).cropped(to: image.extent)
    }

    // Score bytes are sRGB-encoded contrast. A small floor lets flat regions
    // average across frames, and the fourth power favors genuinely sharp edges.
    private static let weights: [Float] = (0...255).map { score in
        let d = Float(max(8, score)) / 64
        return d * d * d * d
    }
    private static let linear: [Float] = (0...255).map { byte in
        let v = Double(byte) / 255
        return Float(v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4))
    }
    private static let encoded: [UInt8] = (0...4096).map { index in
        let v = Double(index) / 4096
        let gamma = v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1.0 / 2.4) - 0.055
        return UInt8(clamping: Int((gamma * 255).rounded()))
    }

    // Weighted sum divided by total confidence in linear light. Only one strip of
    // floating-point sums and two byte buffers are needed, independent of depth.
    // The final RGBA output and decoder surfaces still scale with resolution.
    private func fuse(_ frames: [CIImage]) throws -> CIImage {
        guard frames.count >= 2, let first = frames.first,
              first.extent.origin == .zero, first.extent == first.extent.integral,
              !first.extent.isEmpty, frames.allSatisfy({ $0.extent == first.extent }),
              let space = CGColorSpace(name: CGColorSpace.sRGB) else {
            throw Problem("Need at least two aligned frames with matching bounds.")
        }
        let width = Int(first.extent.width), height = Int(first.extent.height)
        let rowBytes = width * 4
        let stripHeight = max(1, 786_432 / width)
        // Core Image's Y axis points up. Check bitmap row order once so a
        // strip's bytes land in the same place as in a whole-frame render.
        let bottom = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let probe = bottom.composited(over: CIImage(color: .black))
        let pair = CGRect(x: 0, y: 0, width: 1, height: 2)
        var bytes = [UInt8](repeating: 0, count: 8)
        bytes.withUnsafeMutableBytes { buf in
            ci.render(probe, toBitmap: buf.baseAddress!, rowBytes: 4, bounds: pair,
                      format: .RGBA8, colorSpace: space)
        }
        guard abs(Int(bytes[0]) - Int(bytes[4])) > 128 else {
            throw Problem("Could not initialize image processing.")
        }
        let bottomFirst = bytes[0] > bytes[4]
        let roundTrip = CIImage(bitmapData: Data(bytes), bytesPerRow: 4, size: pair.size,
                                format: .RGBA8, colorSpace: space)
        bytes.withUnsafeMutableBytes { buf in
            ci.render(roundTrip, toBitmap: buf.baseAddress!, rowBytes: 4, bounds: bottom.extent,
                      format: .RGBA8, colorSpace: space)
        }
        let flip = bytes[0] < 128
        let maps = frames.map { focusMap($0) }
        let linear = Self.linear, encoded = Self.encoded, weights = Self.weights
        var result = Data(count: rowBytes * height)
        try result.withUnsafeMutableBytes { (raw: UnsafeMutableRawBufferPointer) throws -> Void in
            let output = raw.bindMemory(to: UInt8.self)
            for y in stride(from: 0, to: height, by: stripHeight) {
                let rows = min(stripHeight, height - y)
                let bounds = CGRect(x: 0, y: y, width: width, height: rows)
                let count = width * rows
                var sums = [SIMD4<Float>](repeating: .zero, count: count)
                var color = [UInt8](repeating: 0, count: count * 4)
                var score = color
                for i in frames.indices {
                    try Task.checkCancellation()
                    autoreleasepool {
                        color.withUnsafeMutableBytes { buf in
                            ci.render(frames[i], toBitmap: buf.baseAddress!, rowBytes: rowBytes,
                                      bounds: bounds, format: .RGBA8, colorSpace: space)
                        }
                        score.withUnsafeMutableBytes { buf in
                            ci.render(maps[i], toBitmap: buf.baseAddress!, rowBytes: rowBytes,
                                      bounds: bounds, format: .RGBA8, colorSpace: space)
                        }
                    }
                    for p in 0..<count {
                        let j = p * 4
                        let rgb = SIMD4<Float>(linear[Int(color[j])], linear[Int(color[j+1])],
                                               linear[Int(color[j+2])], 1)
                        sums[p] += rgb * weights[Int(score[j])]
                    }
                }
                let offset = (bottomFirst ? y : height - y - rows) * rowBytes
                for p in 0..<count {
                    let j = offset + 4 * p
                    let sum = sums[p]
                    let scale = Float(4096) / sum.w
                    output[j]   = encoded[Int((sum.x * scale).rounded())]
                    output[j+1] = encoded[Int((sum.y * scale).rounded())]
                    output[j+2] = encoded[Int((sum.z * scale).rounded())]
                    output[j+3] = 255
                }
            }
        }
        let output = CIImage(bitmapData: result, bytesPerRow: rowBytes, size: first.extent.size,
                             format: .RGBA8, colorSpace: space)
        return flip ? output.oriented(.downMirrored) : output
    }

    private func export(_ image: CIImage, bounds: CGRect) throws -> URL {
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Luma-\(Int(bounds.width))x\(Int(bounds.height))-\(UUID().uuidString.prefix(5)).png")
        do {
            try ci.writePNGRepresentation(of:image.cropped(to:bounds),to:url,format:.RGBA8,colorSpace:CGColorSpace(name:CGColorSpace.sRGB)!)
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
