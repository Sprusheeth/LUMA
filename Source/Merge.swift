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
    // Keep scene colours in wide gamut until SDR output. Only registration,
    // focus scores and motion confidence are reduced to eight bits.
    let ci = CIContext(options: [
        .cacheIntermediates: false,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue)
    ])
    private let display = CGColorSpace(name: CGColorSpace.displayP3)!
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

    // Map shadows in linear light. Blend by the brightest channel so a gold
    // surface or coloured highlight keeps its hue. Black stays black. For peak
    // x the gain is 1 + (2^ev - 1)(1-x)^3, with unit gain at white.
    func develop(_ image: CIImage, studio: Bool = false) throws -> CIImage {
        let bounds = image.extent
        let sample = try plane(image,128,96).sorted()
        let median = Double(sample[sample.count / 2])
        // The darker subject may occupy only a small part of a bright scene.
        let low = Double(sample[sample.count / (studio ? 10 : 5)])
        let dark = min(1, max(0, (146 - median) / 100))
        let shadows = min(1, max(0, (72 - low) / 56))
        let ev = 0.10 + 0.85 * dark + (studio ? 0.54 : 0.32) * shadows
        let peak = image.applyingFilter("CIMaximumComponent")
        let curve = CIVector(x:1, y:-3, z:3, w:-1)
        let mask = peak.applyingFilter("CIColorPolynomial", parameters: [
            "inputRedCoefficients":curve, "inputGreenCoefficients":curve, "inputBlueCoefficients":curve])
        let lifted = image.applyingFilter("CIExposureAdjust", parameters:[kCIInputEVKey:ev])
            .applyingFilter("CIBlendWithMask", parameters: [
                kCIInputBackgroundImageKey:image, kCIInputMaskImageKey:mask])
        // Use local bandpass energy to avoid sharpening flat shadows. Taper
        // very strong edges to reduce ringing on lettering and speculars.
        let energy = focusMap(lifted)
        let band = CIVector(x:-0.06, y:48, z:-220, w:0)
        let texture = energy.applyingFilter("CIColorPolynomial", parameters:[
            "inputRedCoefficients":band, "inputGreenCoefficients":band, "inputBlueCoefficients":band])
            .applyingFilter("CIColorClamp", parameters: [
                "inputMinComponents":CIVector(x:0,y:0,z:0,w:1),
                "inputMaxComponents":CIVector(x:1,y:1,z:1,w:1)])
        let sharp = lifted.clampedToExtent().applyingFilter("CISharpenLuminance",
            parameters:[kCIInputSharpnessKey:0.42]).cropped(to:bounds)
        let detailed = sharp.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:lifted, kCIInputMaskImageKey:texture]).cropped(to:bounds)
        guard studio else { return detailed }

        // Studio gets a second, broader contrast band after temporal averaging.
        // Gate it with texture and peak-channel headroom so smooth backgrounds
        // and mirror-like highlights keep the ordinary Detail rendering.
        let radius = min(24, max(5, max(bounds.width,bounds.height) * 0.003))
        let amount = 0.22 - 0.08 * dark
        let clarity = detailed.clampedToExtent().applyingFilter("CIUnsharpMask",
            parameters:[kCIInputRadiusKey:radius, kCIInputIntensityKey:amount]).cropped(to:bounds)
        let unlit = CIImage(color:.black).cropped(to:bounds)
        let localMask = texture.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:unlit, kCIInputMaskImageKey:mask])
        return clarity.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:detailed, kCIInputMaskImageKey:localMask]).cropped(to:bounds)
    }

    func developPhoto(_ bytes: Data) throws -> URL {
        guard let image = CIImage(data:bytes,options:[.applyOrientationProperty:true]) else {
            throw Problem("Cannot read the original.")
        }
        let upright = image.transformed(by:.init(translationX:-image.extent.minX,y:-image.extent.minY))
        return try export(develop(upright), bounds:upright.extent)
    }

    func run(_ urls: [URL], columns: Int, scriptURL: URL? = nil, studio: Bool = false,
             enhance: Bool = false, positions: [Float]? = nil,
             onAligned: ([Int]) -> Void = { _ in }) throws -> URL {
        guard !studio || columns == 0 else { throw Problem("Studio needs a single, fixed composition.") }
        guard urls.count >= 2, columns >= 0, columns <= urls.count,
              columns == 0 || urls.count.isMultiple(of: columns) else {
            throw Problem("Use at least two frames and complete mosaic rows.")
        }
        guard let js = JSContext(),
              let code = scriptURL ?? Bundle.main.url(forResource: "register",withExtension: "js") else {
            throw Problem("Select at least two frames and check the app resources.")
        }
        js.evaluateScript(try String(contentsOf: code,encoding: .utf8))
        #if os(iOS)
        let inputLimit = ci.inputImageMaximumSize()
        #else
        let inputLimit = CGSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
        #endif
        func open(_ url: URL) throws -> CIImage {
            guard let im = CIImage(contentsOf: url,options: [.applyOrientationProperty: true]),
                  im.extent.width >= 128, im.extent.height >= 128,
                  im.extent.width <= inputLimit.width, im.extent.height <= inputLimit.height else {
                throw Problem("Use images at least 128 pixels per side within this device’s rendering limits.")
            }
            return im.transformed(by: .init(translationX: -im.extent.minX,y: -im.extent.minY))
        }
        if columns == 0 {
            let plan = try registration(count:urls.count, js:js, positions:positions) { try open(urls[$0]) }
            onAligned(plan.frames.map { $0.index })
            ci.clearCaches()
            let fused = try accumulate(frameCount:plan.frames.count, extent:CGRect(origin:.zero,size:plan.crop.size),
                                       studio:studio) { index in
                let next = plan.frames[index]
                return plan.apply(try open(urls[next.index]), transform:next.transform)
            }
            let result = enhance ? try develop(fused, studio:studio) : fused
            return try export(result, bounds:result.extent)
        }
        let images = try urls.map(open)
        let rect = images[0].extent
        guard images.allSatisfy({$0.extent == rect}) else { throw Problem("Choose matching dimensions and orientation.") }
        guard min(rect.width,rect.height)*96 >= max(rect.width,rect.height) else {
            throw Problem("Choose a conventional aspect ratio for registration.")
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
            #if os(iOS)
            let limit = ci.outputImageMaximumSize()
            #else
            let limit = CGSize(width:CGFloat.greatestFiniteMagnitude,height:CGFloat.greatestFiniteMagnitude)
            #endif
            guard !bounds.isEmpty, bounds.width <= limit.width, bounds.height <= limit.height else {
                throw Problem("This mosaic exceeds the device’s rendering dimensions.")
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

    // Sixth-power focus weights keep a decisive advantage for sharp detail,
    // with a softer handoff between similarly focused surfaces than d^12.
    private static let weights: [Float] = (0...255).map { score in
        let d = Float(max(8, score)) / 64
        let cube = d * d * d
        return cube * cube
    }
    private static func falloff(_ start: Int, _ end: Int) -> [Float] {
        (0...255).map { delta in
            let t = min(1, max(0, Float(delta - start) / Float(end - start)))
            return 1 - t * t * (3 - 2 * t)
        }
    }
    // Studio compares both point and neighbourhood colour at fixed focus.
    // Macro expects fine colour to change as a blurred edge comes into focus.
    private static let confidence = falloff(12,40)
    private static let macroCoarse = falloff(28,88)
    private static let macroPoint = falloff(18,72)
    private static let similarFocus = falloff(5,20)

    func fuse(_ frames: [CIImage], studio: Bool = false) throws -> CIImage {
        guard let first = frames.first else { throw Problem("Missing reference image.") }
        return try accumulate(frameCount:frames.count, extent:first.extent, studio:studio) { frames[$0] }
    }

    private func accumulate(frameCount: Int, extent: CGRect, studio: Bool,
                            load: (Int) throws -> CIImage) throws -> CIImage {
        guard frameCount >= 2, extent.origin == .zero, extent == extent.integral,
              !extent.isEmpty, extent.width * extent.height < CGFloat(Int.max / 24),
              let space = CGColorSpace(name: CGColorSpace.linearDisplayP3) else {
            throw Problem("Need at least two aligned frames with valid bounds.")
        }
        let width = Int(extent.width), height = Int(extent.height)
        let rowBytes = width * 8
        let stripHeight = max(1, 262_144 / width)
        // Core Image's Y axis points up. Check bitmap row order once so a
        // strip's bytes land in the same place as in a whole-frame render.
        let bottom = CIImage(color: .white).cropped(to: CGRect(x: 0, y: 0, width: 1, height: 1))
        let probe = bottom.composited(over: CIImage(color: .black))
        let pair = CGRect(x: 0, y: 0, width: 1, height: 2)
        var bytes = [UInt16](repeating: 0, count: 8)
        bytes.withUnsafeMutableBytes { buf in
            ci.render(probe, toBitmap: buf.baseAddress!, rowBytes: 8, bounds: pair,
                      format: .RGBA16, colorSpace: space)
        }
        guard abs(Int(bytes[0]) - Int(bytes[4])) > 32768 else {
            throw Problem("Could not initialize image processing.")
        }
        let bottomFirst = bytes[0] > bytes[4]
        let pixels = bytes.withUnsafeBytes { Data($0) }
        let roundTrip = CIImage(bitmapData: pixels, bytesPerRow: 8, size: pair.size,
                                format: .RGBA16, colorSpace: space)
        bytes.withUnsafeMutableBytes { buf in
            ci.render(roundTrip, toBitmap: buf.baseAddress!, rowBytes: 8, bounds: bottom.extent,
                      format: .RGBA16, colorSpace: space)
        }
        let flip = bytes[0] < 32768
        // Studio keeps focus fixed. A sharpness score would reward noise.
        // Compare both point colour and local average against the anchor.
        let weights = Self.weights, confidence = Self.confidence
        let coarseGate = Self.macroCoarse, pointGate = Self.macroPoint, similar = Self.similarFocus
        let sigma: Double = studio ? 4 : min(28, max(12, Double(max(width,height)) * 0.005))
        // Persist anchor bytes and running sums by strip, regardless of frame
        // count. An I/O failure throws back to the original capture.
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        func openScratch(_ name: String) throws -> FileHandle {
            let url = folder.appendingPathComponent(name)
            guard fm.createFile(atPath:url.path,contents:nil) else { throw Problem("Check free storage.") }
            return try FileHandle(forUpdating:url)
        }
        let scratch = try openScratch("accumulator")
        defer { try? scratch.close() }
        let final = try openScratch("pixels")
        defer { try? final.close() }
        func read<T>(_ array: inout [T]) throws {
            try array.withUnsafeMutableBytes { buffer in
                guard let bytes = try scratch.read(upToCount:buffer.count), bytes.count == buffer.count else {
                    throw Problem("Incomplete processing file. Check storage.")
                }
                bytes.copyBytes(to:buffer)
            }
        }
        func write<T>(_ array: [T], to file:FileHandle) throws {
            try array.withUnsafeBytes { try file.write(contentsOf:Data($0)) }
        }
        for i in 0..<frameCount {
            try Task.checkCancellation()
            try autoreleasepool {
                let frame = try load(i)
                guard frame.extent == extent else { throw Problem("Frame dimensions changed.") }
                let map = studio ? frame : focusMap(frame)
                let blurred = frame.clampedToExtent().applyingGaussianBlur(sigma:sigma).cropped(to:extent)
                for y in stride(from:0, to:height, by:stripHeight) {
                    try Task.checkCancellation()
                    try autoreleasepool {
                        let rows = min(stripHeight, height - y)
                        let bounds = CGRect(x:0, y:y, width:width, height:rows)
                        let count = width * rows
                        var sums = [SIMD4<Float>](repeating:.zero, count:count)
                        var color = [UInt16](repeating:0,count:count * 4)
                        var score = [UInt8](repeating:0,count:count * 4)
                        var mean = score, anchor = score, anchorPoint = score
                        let strideBytes = MemoryLayout<SIMD4<Float>>.stride + 8
                        let start = UInt64(y * width * strideBytes)
                        try scratch.seek(toOffset:start)
                        if i > 0 {
                            try read(&anchor)
                            try read(&anchorPoint)
                            try read(&sums)
                        }
                        color.withUnsafeMutableBytes { buf in
                            ci.render(frame, toBitmap: buf.baseAddress!, rowBytes: rowBytes,
                                      bounds: bounds, format: .RGBA16, colorSpace: space)
                        }
                        score.withUnsafeMutableBytes { buf in
                            ci.render(map, toBitmap: buf.baseAddress!, rowBytes: width * 4,
                                      bounds: bounds, format: .RGBA8, colorSpace: display)
                        }
                        mean.withUnsafeMutableBytes { buf in
                            ci.render(blurred, toBitmap: buf.baseAddress!, rowBytes: width * 4,
                                      bounds: bounds, format: .RGBA8, colorSpace: display)
                        }
                        if i == 0 { anchor = mean }
                        if studio && i == 0 { anchorPoint = score }
                        for p in 0..<count {
                            let j = p * 4
                            let delta = max(abs(Int(mean[j]) - Int(anchor[j])),
                                            abs(Int(mean[j+1]) - Int(anchor[j+1])),
                                            abs(Int(mean[j+2]) - Int(anchor[j+2])))
                            let weight: Float
                            if studio {
                                let pointDelta = max(abs(Int(score[j]) - Int(anchorPoint[j])),
                                                     abs(Int(score[j+1]) - Int(anchorPoint[j+1])),
                                                     abs(Int(score[j+2]) - Int(anchorPoint[j+2])))
                                // Identical weights over stable areas, then a soft
                                // transition to the original as evidence diverges.
                                weight = confidence[max(delta, pointDelta)]
                            } else {
                                // Store the anchor's linear RGB and focus score together.
                                // A large point discrepancy at similar sharpness suggests
                                // a displaced edge. Allow genuinely refocused texture to
                                // bypass that check, subject to the broad colour veto.
                                let r = UInt8(color[j] >> 8)
                                let g = UInt8(color[j+1] >> 8)
                                let b = UInt8(color[j+2] >> 8)
                                if i == 0 {
                                    anchorPoint[j] = r
                                    anchorPoint[j+1] = g
                                    anchorPoint[j+2] = b
                                    anchorPoint[j+3] = score[j]
                                }
                                let point = max(abs(Int(r) - Int(anchorPoint[j])),
                                                abs(Int(g) - Int(anchorPoint[j+1])),
                                                abs(Int(b) - Int(anchorPoint[j+2])))
                                let gain = max(0, Int(score[j]) - Int(anchorPoint[j+3]))
                                let agreement = 1 - similar[gain] * (1 - pointGate[point])
                                weight = weights[Int(score[j])] * coarseGate[delta] * agreement
                            }
                            let rgb = SIMD4<Float>(Float(color[j]), Float(color[j+1]), Float(color[j+2]), 1)
                            sums[p] += rgb * weight
                        }
                        if i < frameCount - 1 {
                            if i == 0 {
                                try write(anchor,to:scratch)
                                try write(anchorPoint,to:scratch)
                            } else {
                                try scratch.seek(toOffset:start + UInt64(count * 8))
                            }
                            try write(sums,to:scratch)
                        } else {
                            try final.seek(toOffset:UInt64((bottomFirst ? y : height-y-rows) * rowBytes))
                            var output = [UInt16](repeating:0,count:count * 4)
                            for p in 0..<count {
                                let j = 4 * p
                                let sum = sums[p]
                                // The anchor always has positive weight, even over a flat field.
                                let scale = 1 / sum.w
                                output[j]   = UInt16(clamping: Int((sum.x * scale).rounded()))
                                output[j+1] = UInt16(clamping: Int((sum.y * scale).rounded()))
                                output[j+2] = UInt16(clamping: Int((sum.z * scale).rounded()))
                                output[j+3] = UInt16.max
                            }
                            try write(output,to:final)
                        }
                    }
                }
            }
            ci.clearCaches()
        }
        let result = try Data(contentsOf: folder.appendingPathComponent("pixels"), options:.alwaysMapped)
        guard result.count == rowBytes * height else { throw Problem("Incomplete image output.") }
        let output = CIImage(bitmapData: result, bytesPerRow: rowBytes, size: extent.size,
                             format: .RGBA16, colorSpace: space)
        return flip ? output.oriented(.downMirrored) : output
    }

    func export(_ image: CIImage, bounds: CGRect) throws -> URL {
        try Task.checkCancellation()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PHOTERYN-\(Int(bounds.width))x\(Int(bounds.height))-\(UUID().uuidString).png")
        do {
            try ci.writePNGRepresentation(of: image.cropped(to: bounds), to: url,
                                          format: .RGBA16, colorSpace: display)
            try Task.checkCancellation()
            guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
                  let file = CGImageSourceCreateImageAtIndex(src, 0, [kCGImageSourceShouldCache: false] as CFDictionary),
                  file.bitsPerComponent == 16, file.width == Int(bounds.width),
                  file.height == Int(bounds.height) else {
                throw Problem("Could not verify the 16-bit PNG. Check available storage.")
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}
