import CoreImage
import ImageIO
import JavaScriptCore
import Foundation
import Metal
import zlib
import os

struct Problem: LocalizedError {
    let message: String
    init(_ text: String) { message = text }
    var errorDescription: String? { message }
}

enum RenderLook: String, CaseIterable {
    case natural = "Natural", neutral = "Neutral", classic = "Classic", vivid = "Vivid"
    case studio = "Studio", flat = "Flat", legacy = "Legacy"

    static var current: Self {
        Self(rawValue: UserDefaults.standard.string(forKey:"photeryn.look") ?? "") ?? .natural
    }
}

// Per-export thumbnail, sampled in PNG scan order. Only this Gallery copy is 8-bit.
final class BandPreview {
    private(set) var image: CGImage?
    func finish(_ bytes: [UInt8], width: Int, height: Int, space: CGColorSpace) {
        guard bytes.count == width * height * 4,
              let provider = CGDataProvider(data: Data(bytes) as CFData) else { return }
        image = CGImage(width:width,height:height,bitsPerComponent:8,bitsPerPixel:32,
            bytesPerRow:width*4,space:space,bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),
            provider:provider,decode:nil,shouldInterpolate:true,intent:.defaultIntent)
    }
}

// Raw DEFLATE blocks start on byte boundaries and use no earlier dictionary.
// Two bounded workers overlap PNG compression with the next Core Image render.
private final class PNGBlock: @unchecked Sendable {
    private let ready = DispatchGroup()
    private var bytes: Data?
    init(scan:Data, last:Bool) {
        ready.enter()
        DispatchQueue.global(qos:.userInitiated).async { [self] in
            defer { ready.leave() }
            var stream = z_stream()
            guard deflateInit2_(&stream,Z_BEST_SPEED,Z_DEFLATED,-15,8,Z_DEFAULT_STRATEGY,
                                ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return }
            defer { deflateEnd(&stream) }
            var compressed = Data(count:Int(deflateBound(&stream,uLong(scan.count))) + 64)
            let valid = scan.withUnsafeBytes { input in
                compressed.withUnsafeMutableBytes { output -> Bool in
                    stream.next_in = UnsafeMutablePointer(mutating:input.bindMemory(to:Bytef.self).baseAddress)
                    stream.avail_in = uInt(input.count)
                    stream.next_out = output.bindMemory(to:Bytef.self).baseAddress
                    stream.avail_out = uInt(output.count)
                    defer { stream.next_in = nil; stream.next_out = nil }
                    let code = deflate(&stream,last ? Z_FINISH : Z_SYNC_FLUSH)
                    return code == (last ? Z_STREAM_END : Z_OK) && stream.avail_in == 0 && stream.avail_out > 0
                }
            }
            if valid {
                compressed.count = Int(stream.total_out)
                bytes = compressed
            }
        }
    }
    func take() throws -> Data {
        ready.wait()
        guard let bytes else { throw Problem("PNG compression failed.") }
        return bytes
    }
}

struct Merge {
    private let thumbnail: BandPreview?
    private let onExport: ((Int)->Void)?
    init(thumbnail: BandPreview? = nil, onExport: ((Int)->Void)? = nil) {
        self.thumbnail = thumbnail
        self.onExport = onExport
    }
    var ci: CIContext { Self.sharedContext }
    private func sensitivity(_ image: CIImage) -> Double {
        let exif = image.properties[kCGImagePropertyExifDictionary as String] as? [String:Any]
        let ratings = exif?[kCGImagePropertyExifISOSpeedRatings as String] as? [NSNumber]
        return ratings?.first?.doubleValue ?? 0
    }
    // Keep scene colours in wide gamut until SDR output. Only registration,
    // focus scores and motion confidence are reduced to eight bits.
    // Limit Core Image render intermediates independently of Metal fusion.
    private static let sharedContext: CIContext = {
        var options: [CIContextOption: Any] = [
        .cacheIntermediates: false,
        .workingColorSpace: CGColorSpace(name: CGColorSpace.extendedLinearDisplayP3)!,
        .workingFormat: NSNumber(value: CIFormat.RGBAh.rawValue)
        ]
        if #available(iOS 18.0, macOS 15.0, *) { options[.memoryTarget] = 256 }
        return CIContext(options: options)
    }()

    static func checkBudget(pixels: Double, bytesPerPixel: Double, available: Double) throws {
        guard pixels.isFinite, pixels > 0,
              available > pixels * bytesPerPixel + 192_000_000 else {
            throw Problem("Low memory. Close other apps or choose a smaller capture.")
        }
    }

    private func checkPressure(_ bounds: CGRect, bytesPerPixel: Double) throws {
        #if os(iOS)
        try Self.checkBudget(pixels: Double(bounds.width * bounds.height),
                             bytesPerPixel: bytesPerPixel, available: Double(os_proc_available_memory()))
        if ProcessInfo.processInfo.thermalState == .critical {
            throw Problem("Phone too warm. Let it cool before processing.")
        }
        #endif
    }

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
    func develop(_ image: CIImage, studio: Bool = false, look: RenderLook = .natural,
                 iso: Double = 0) throws -> CIImage {
        if look == .neutral { return image }
        let studio = studio || look == .studio
        let noise = look == .legacy || !iso.isFinite ? 0 : min(1,max(0,(iso-200)/2200))
        let bounds = image.extent
        try checkPressure(bounds, bytesPerPixel: 12)
        let sample = try autoreleasepool { try plane(image,128,96).sorted() }
        ci.clearCaches()
        let median = Double(sample[sample.count / 2])
        // The darker subject may occupy only a small part of a bright scene.
        let low = Double(sample[sample.count / (studio ? 10 : 5)])
        let dark = min(1, max(0, (146 - median) / 100))
        let shadows = min(1, max(0, (72 - low) / 56))
        let legacyEV = 0.10 + 0.85 * dark + (studio ? 0.54 : 0.32) * shadows
        let lift = min(studio ? 0.58 : 0.45, 0.42 * dark + (studio ? 0.45 : 0.18) * shadows)
        let ev = look == .legacy ? legacyEV : lift * (1 - 0.5 * noise)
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
            parameters:[kCIInputSharpnessKey:0.42 * (1 - 0.75 * noise)]).cropped(to:bounds)
        // Fade sharpening as any P3 component approaches white. Protect
        // saturated threads and specular reflections without shifting hue.
        let headroom = peak.applyingFilter("CIColorPolynomial",parameters:[
            "inputRedCoefficients":CIVector(x:5,y:-5,z:0,w:0),
            "inputGreenCoefficients":CIVector(x:5,y:-5,z:0,w:0),
            "inputBlueCoefficients":CIVector(x:5,y:-5,z:0,w:0)])
            .applyingFilter("CIColorClamp")
        let protected = texture.applyingFilter("CIBlendWithMask", parameters:[
            kCIInputBackgroundImageKey:CIImage(color:.black).cropped(to:bounds),
            kCIInputMaskImageKey:headroom])
        let detailed = sharp.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:lifted, kCIInputMaskImageKey:protected]).cropped(to:bounds)
        let styled: CIImage
        switch look {
        case .classic, .vivid, .flat:
            let saturation: Double = look == .classic ? 0.93 : (look == .vivid ? 1.13 : 0.86)
            let contrast: Double = look == .flat ? 0.96 : 1.0
            let color = detailed.applyingFilter("CIColorControls",parameters:[
                kCIInputSaturationKey:saturation, kCIInputContrastKey:contrast])
            styled = color.applyingFilter("CIBlendWithMask",parameters:[
                kCIInputBackgroundImageKey:detailed, kCIInputMaskImageKey:headroom])
        default: styled = detailed
        }
        guard studio else { return styled }

        // Studio gets a second, broader contrast band after temporal averaging.
        // Gate it with texture and peak-channel headroom so smooth backgrounds
        // and mirror-like highlights keep the ordinary Detail rendering.
        let radius = min(24, max(5, max(bounds.width,bounds.height) * 0.003))
        let amount = 0.22 - 0.08 * dark
        let clarity = styled.clampedToExtent().applyingFilter("CIUnsharpMask",
            parameters:[kCIInputRadiusKey:radius, kCIInputIntensityKey:amount]).cropped(to:bounds)
        let unlit = CIImage(color:.black).cropped(to:bounds)
        let localMask = texture.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:unlit, kCIInputMaskImageKey:mask])
        return clarity.applyingFilter("CIBlendWithMask",parameters:[
            kCIInputBackgroundImageKey:styled, kCIInputMaskImageKey:localMask]).cropped(to:bounds)
    }

    func developPhoto(_ bytes: Data) throws -> URL {
        guard let image = CIImage(data:bytes,options:[.applyOrientationProperty:true]) else {
            throw Problem("Cannot read the original.")
        }
        let upright = image.transformed(by:.init(translationX:-image.extent.minX,y:-image.extent.minY))
        return try export(develop(upright, look:.current, iso:sensitivity(image)), bounds:upright.extent)
    }

    func run(_ urls: [URL], columns: Int, scriptURL: URL? = nil, studio: Bool = false,
             enhance: Bool = false, positions: [Float]? = nil,
             fullFrame: Bool = false, metal: Bool = false,
             onReport: (String) -> Void = { _ in },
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
                throw Problem("Use images at least 128 pixels per side within this device's rendering limits.")
            }
            try checkPressure(im.extent, bytesPerPixel: 8)
            return im.transformed(by: .init(translationX: -im.extent.minX,y: -im.extent.minY))
        }
        if columns == 0 {
            let plan = try registration(count:urls.count, js:js, positions:positions) { try open(urls[$0]) }
            onAligned(plan.frames.map { $0.index })
            ci.clearCaches()
            let bounds = CGRect(origin:.zero,size:plan.crop.size)
            func slice(_ index: Int) throws -> CIImage {
                let next = plan.frames[index]
                return plan.apply(try open(urls[next.index]), transform:next.transform)
            }
            let count = plan.frames.count
            let start = Date()
            var engine = metal ? "CPU fallback" : "CPU"
            let fused: CIImage
            if metal, let fast = try? metalFuse(count, bounds, studio, slice) {
                fused = fast.image
                engine = fast.note
            } else {
                try Task.checkCancellation()
                fused = try accumulate(frameCount:count, extent:bounds, studio:studio, load:slice)
            }
            let original = try open(urls[0])
            let canvas = fullFrame ? restoreBorders(fused, crop:plan.crop, reference:original) : fused
            let percent = 100 * bounds.width * bounds.height / (original.extent.width * original.extent.height)
            onReport(engine + String(format:" · %.1f s fusion · %.1f%% overlap",Date().timeIntervalSince(start),Double(percent))
                     + (fullFrame ? "\nFull frame · reference edges" : "\nOverlap crop"))
            let result = enhance ? try develop(canvas, studio:studio, look:.current, iso:sensitivity(original)) : canvas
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
                throw Problem("This mosaic exceeds the device's rendering dimensions.")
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
        return try export(result,bounds:bounds, streaming:false)
    }

    // Difference of Gaussians suppresses pixel noise and low-frequency shading.
    // Blur the absolute response over a neighborhood so adjacent pixels agree.
    // Compute on the full image graph before asking Core Image for each strip.
    // Place registered pixels back into the original canvas before development.
    func restoreBorders(_ fused: CIImage, crop: CGRect, reference: CIImage) -> CIImage {
        let moved = fused.transformed(by: .init(translationX:crop.minX,y:crop.minY))
        let radius = min(32, min(crop.width,crop.height) / 6)
        let white = CIImage(color:.white).cropped(to:crop.insetBy(dx:radius,dy:radius))
        let mask = white.composited(over:CIImage(color:.black))
            .applyingGaussianBlur(sigma:Double(radius)/3).cropped(to:crop)
            .composited(over:CIImage(color:.black)).cropped(to:reference.extent)
        return moved.clampedToExtent().applyingFilter("CIBlendWithMask",parameters:[
            kCIInputMaskImageKey:mask,kCIInputBackgroundImageKey:reference
        ]).cropped(to:reference.extent)
    }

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
        let stripHeight = max(1, 131_072 / width)
        // Scratch holds two reference samples and four floats per pixel.
        let temp = FileManager.default.temporaryDirectory
        if let free = try? temp.resourceValues(forKeys:[.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Double(free) < Double(width * height) * 32 + 128_000_000 {
            throw Problem("Not enough free storage for stack processing.")
        }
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
                    try checkPressure(extent, bytesPerPixel: 1)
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

    // One continuous zlib stream across scanlines. Render from the complete
    // graph so Core Image sees neighbouring pixels at every strip boundary.
    private func writeBands(_ image:CIImage, bounds:CGRect, url:URL) throws {
        let w = Int(bounds.width), h = Int(bounds.height)
        let failure = Problem("Could not write the full-resolution PNG.")
        guard w > 0, h > 0, w <= 65536, h <= 65536, bounds == bounds.integral,
              let icc = display.copyICCData() as Data?,
              FileManager.default.createFile(atPath:url.path,contents:nil) else { throw failure }
        let out = try FileHandle(forWritingTo:url)
        defer { try? out.close() }
        func word(_ n:Int) -> Data {
            var v = UInt32(n).bigEndian
            return withUnsafeBytes(of:&v) { Data($0) }
        }
        func chunk(_ name:String,_ payload:Data) throws {
            let tag = Data(name.utf8)
            var crc = tag.withUnsafeBytes { crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,4) }
            if !payload.isEmpty {
                crc = payload.withUnsafeBytes { crc32(crc,$0.bindMemory(to:Bytef.self).baseAddress,uInt($0.count)) }
            }
            try out.write(contentsOf:word(payload.count))
            try out.write(contentsOf:tag)
            try out.write(contentsOf:payload)
            try out.write(contentsOf:word(Int(crc)))
        }
        try out.write(contentsOf:Data([137,80,78,71,13,10,26,10]))
        var header = word(w)
        header.append(word(h))
        header.append(contentsOf:[16,6,0,0,0])
        try chunk("IHDR",header)
        var length = compressBound(uLong(icc.count))
        var profile = Data(count:Int(length))
        let status = profile.withUnsafeMutableBytes { dst in
            icc.withUnsafeBytes { src in
                compress2(dst.bindMemory(to:Bytef.self).baseAddress,&length,
                          src.bindMemory(to:Bytef.self).baseAddress,uLong(src.count),6)
            }
        }
        guard status == Z_OK else { throw failure }
        var color = Data("Display P3".utf8)
        color.append(contentsOf:[0,0])
        color.append(profile.prefix(Int(length)))
        try chunk("iCCP",color)

        // RFC 1950 wrapper for a single stream of ordered RFC 1951 blocks.
        try chunk("IDAT",Data([0x78,0x01]))
        var checksum:uLong = 1
        var pending:[PNGBlock] = []
        let bottom = CIImage(color:.white).cropped(to:CGRect(x:0,y:0,width:1,height:1))
        var probe = [UInt16](repeating:0,count:8)
        probe.withUnsafeMutableBytes {
            ci.render(bottom.composited(over:CIImage(color:.black)),toBitmap:$0.baseAddress!,
                      rowBytes:8,bounds:CGRect(x:0,y:0,width:1,height:2),format:.RGBA16,colorSpace:display)
        }
        guard abs(Int(probe[0])-Int(probe[4])) > 32768 else { throw failure }
        let reverse = probe[0] > probe[4]
        let rows = max(1,min(256,524288/w))
        let strideBytes = w*8
        let step = (max(w,h)+1599)/1600
        let tw = (w+step-1)/step, th = (h+step-1)/step
        var small = [UInt8]()
        if thumbnail != nil { small.reserveCapacity(tw*th*4) }
        var lastPercent = -5
        for top in stride(from:0,to:h,by:rows) {
            let percent = (100*top)/h
            if percent >= lastPercent+5 {
                lastPercent = percent
                onExport?(percent)
            }
            try Task.checkCancellation()
            try checkPressure(bounds,bytesPerPixel:1)
            try autoreleasepool {
                let n = min(rows,h-top)
                let area = CGRect(x:bounds.minX,y:bounds.maxY-CGFloat(top+n),width:bounds.width,height:CGFloat(n))
                var pixels = [UInt16](repeating:0,count:n*w*4)
                pixels.withUnsafeMutableBytes {
                    ci.render(image,toBitmap:$0.baseAddress!,rowBytes:strideBytes,bounds:area,
                              format:.RGBA16,colorSpace:display)
                }
                var scan = Data(count:n*(strideBytes+1))
                scan.withUnsafeMutableBytes { raw in
                    let dst = raw.bindMemory(to:UInt8.self)
                    for row in 0..<n {
                        let start = (reverse ? n-1-row : row)*w*4
                        if thumbnail != nil && (top+row).isMultiple(of:step) {
                            for x in stride(from:0,to:w,by:step) {
                                for k in 0..<4 { small.append(UInt8(pixels[start+x*4+k] >> 8)) }
                            }
                        }
                        let base = row*(strideBytes+1)
                        dst[base] = 1 // PNG Sub, eight bytes per pixel
                        var previous = SIMD8<UInt8>(repeating:0)
                        for x in 0..<w {
                            let offset = start+x*4
                            let alpha = UInt32(pixels[offset+3])
                            if alpha > 0 && alpha < 65535 {
                                for k in 0..<3 {
                                    let value = UInt32(pixels[offset+k])
                                    pixels[offset+k] = UInt16(min(65535,(value*65535+alpha/2)/alpha))
                                }
                            }
                            let rgba = SIMD4<UInt16>(pixels[offset].bigEndian,pixels[offset+1].bigEndian,
                                                    pixels[offset+2].bigEndian,pixels[offset+3].bigEndian)
                            let current = unsafeBitCast(rgba,to:SIMD8<UInt8>.self)
                            let delta = current &- previous
                            raw.storeBytes(of:delta,toByteOffset:base+1+x*8,as:SIMD8<UInt8>.self)
                            previous = current
                        }
                    }
                    checksum = adler32(checksum,dst.baseAddress,uInt(dst.count))
                }
                if pending.count == 2 { try chunk("IDAT",pending.removeFirst().take()) }
                pending.append(PNGBlock(scan:scan,last:top+n == h))
            }
        }
        for block in pending { try chunk("IDAT",block.take()) }
        try chunk("IDAT",word(Int(checksum)))
        try chunk("IEND",Data())
        try out.synchronize()
        onExport?(100)
        thumbnail?.finish(small,width:tw,height:th,space:display)
    }

    func export(_ image: CIImage, bounds: CGRect, streaming:Bool = true) throws -> URL {
        try Task.checkCancellation()
        ci.clearCaches()
        try checkPressure(bounds, bytesPerPixel: streaming ? 10 : 24)
        defer { ci.clearCaches() }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("PHOTERYN-\(Int(bounds.width))x\(Int(bounds.height))-\(UUID().uuidString).png")
        do {
            if streaming {
                try writeBands(image,bounds:bounds,url:url)
            } else {
                try ci.writePNGRepresentation(of:image.cropped(to:bounds),to:url,format:.RGBA16,colorSpace:display)
            }
            try Task.checkCancellation()
            let options = [kCGImageSourceShouldCache:false] as CFDictionary
            guard let src = CGImageSourceCreateWithURL(url as CFURL, options),
                  CGImageSourceGetStatus(src) == .statusComplete,
                  let info = CGImageSourceCopyPropertiesAtIndex(src, 0, options) as? [CFString:Any],
                  info[kCGImagePropertyDepth] as? Int == 16,
                  info[kCGImagePropertyPixelWidth] as? Int == Int(bounds.width),
                  info[kCGImagePropertyPixelHeight] as? Int == Int(bounds.height) else {
                throw Problem("Could not verify the 16-bit PNG. Check available storage.")
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }
}


// Optional streaming Metal backend. Hold the persistent state in chunks so
// no single allocation needs to span the entire image. Commit one band at a
// time before reusing its shared input buffers. The disk path stays available.
extension Merge {
    private static let program = """
    #include <metal_stdlib>
    using namespace metal;
    inline float gate(float x,float lo,float hi) { return 1.0f-smoothstep(lo,hi,x); }
    inline float distanceRGB(uchar4 a,uchar4 b) {
        float3 d=abs(float3(a.xyz)-float3(b.xyz));
        return max(d.x,max(d.y,d.z));
    }
    kernel void combine(device ushort4 *rgb [[buffer(0)]],
        device const uchar4 *score [[buffer(1)]], device const uchar4 *mean [[buffer(2)]],
        device uchar4 *base [[buffer(3)]], device uchar4 *point [[buffer(4)]],
        device float4 *sum [[buffer(5)]], constant uint4 &cfg [[buffer(6)]],
        device float *squares [[buffer(7)]], uint p [[thread_position_in_grid]]) {
        if(p>=cfg.x) return;
        ushort4 c=rgb[p];
        uchar4 s=score[p], m=mean[p];
        bool first=cfg.y==0, studio=cfg.w!=0;
        uchar4 ref=studio?s:uchar4(uchar3(c.xyz / ushort(256)),s.x);
        if(first){ base[p]=m; point[p]=ref; }
        uchar4 old=first?ref:point[p];
        float delta=first?0.0f:distanceRGB(m,base[p]);
        float diff=distanceRGB(ref,old);
        float w;
        if(studio) {
            w=gate(max(delta,diff),12,40);
        } else {
            float d=max(8.0f,float(s.x))/64.0f;
            float cube=d*d*d;
            float agreement=1.0f-gate(float(s.x)-float(old.w),5,20)*(1.0f-gate(diff,18,72));
            w=cube*cube*gate(delta,28,88)*agreement;
        }
        float4 total=(first?float4(0.0f):sum[p])+float4(float3(c.xyz),1.0f)*w;
        float q=(first?0.0f:squares[p])+w*w;
        if(cfg.y+1==cfg.z) {
            rgb[p]=ushort4(ushort3(clamp(floor(total.xyz/total.w+0.5f),0.0f,65535.0f)),65535);
            squares[p]=total.w*total.w/q;
        } else { sum[p]=total; squares[p]=q; }
    }
    """
    static let accelerator: (MTLDevice, MTLComputePipelineState)? = {
        guard let device = MTLCreateSystemDefaultDevice(),
              let library = try? device.makeLibrary(source: program, options:nil),
              let kernel = library.makeFunction(name:"combine"),
              let pipeline = try? device.makeComputePipelineState(function:kernel) else { return nil }
        return (device,pipeline)
    }()

    func metalFuse(_ count:Int, _ rect:CGRect, _ studio:Bool, _ load:(Int) throws -> CIImage)
        throws -> (image:CIImage, note:String) {
        let failure = Problem("Metal unavailable for this merge.")
        guard let (gpu, pipeline) = Self.accelerator, let queue = gpu.makeCommandQueue(),
              let space = CGColorSpace(name: CGColorSpace.linearDisplayP3),
              count >= 2, rect.origin == .zero, rect == rect.integral, !rect.isEmpty,
              rect.width * rect.height < CGFloat(Int.max / 100) else { throw failure }
        let w = Int(rect.width), h = Int(rect.height)
        #if os(iOS)
        guard UInt64(os_proc_available_memory()) > UInt64( w*h*64 + 256_000_000) else { throw failure }
        #endif
        let rows = max(1, 524288 / w)
        func buffer(_ bytes:Int) throws -> MTLBuffer {
            guard bytes <= gpu.maxBufferLength,
                  let b = gpu.makeBuffer(length:bytes,options:.storageModeShared) else { throw failure }
            return b
        }
        let bandSize = min(rows,h)*w
        let color = try buffer(bandSize*8), score = try buffer(bandSize*4), mean = try buffer(bandSize*4)
        var state = [[MTLBuffer]]()
        for y in stride(from:0,to:h,by:rows) {
            let n = w*min(rows,h-y)
            state.append([try buffer(n*4),try buffer(n*4),try buffer(n*16),try buffer(n*4)])
        }
        var pixels = Data(count:w*h*8)
        var samples = 0, effective = 0.0
        let sigma:Double = studio ? 4 : min(28,max(12,Double(max(w,h))*0.005))
        // Use a single row-order probe. Rebuild output bands in the same
        // bitmap convention as CIImage(bitmapData:).
        let test = CIImage(color:.white).cropped(to:CGRect(x:0,y:0,width:1,height:1))
            .composited(over:CIImage(color:.black))
        ci.render(test,toBitmap:color.contents(),rowBytes:8,bounds:CGRect(x:0,y:0,width:1,height:2),
                  format:.RGBA16,colorSpace:space)
        let bottomFirst = color.contents().load(as:UInt16.self) > 32000
        let probe = CIImage(bitmapData:Data(bytes:color.contents(),count:16),bytesPerRow:8,
                            size:CGSize(width:1,height:2),format:.RGBA16,colorSpace:space)
        ci.render(probe,toBitmap:color.contents(),rowBytes:8,bounds:CGRect(x:0,y:0,width:1,height:1),
                  format:.RGBA16,colorSpace:space)
        let flip = color.contents().load(as:UInt16.self) < 32768
        for i in 0..<count {
            try autoreleasepool {
                let frame = try load(i)
                guard frame.extent == rect else { throw failure }
                let map = studio ? frame : focusMap(frame)
                let blur = frame.clampedToExtent().applyingGaussianBlur(sigma:sigma).cropped(to:rect)
                for (j,y) in stride(from:0,to:h,by:rows).enumerated() {
                    try Task.checkCancellation()
                    let rh = min(rows,h-y), n = w*rh
                    let area = CGRect(x:0,y:y,width:w,height:rh)
                    ci.render(frame,toBitmap:color.contents(),rowBytes:w*8,bounds:area,format:.RGBA16,colorSpace:space)
                    ci.render(map,toBitmap:score.contents(),rowBytes:w*4,bounds:area,format:.RGBA8,colorSpace:display)
                    ci.render(blur,toBitmap:mean.contents(),rowBytes:w*4,bounds:area,format:.RGBA8,colorSpace:display)
                    guard let cmd = queue.makeCommandBuffer(), let enc = cmd.makeComputeCommandEncoder() else { throw failure }
                    enc.setComputePipelineState(pipeline)
                    for (slot,b) in ([color,score,mean]+Array(state[j].prefix(3))).enumerated() {
                        enc.setBuffer(b,offset:0,index:slot)
                    }
                    var args = SIMD4<UInt32>(UInt32(n),UInt32(i),UInt32(count),studio ? 1 : 0)
                    enc.setBytes(&args,length:16,index:6)
                    enc.setBuffer(state[j][3],offset:0,index:7)
                    let t = pipeline.threadExecutionWidth
                    enc.dispatchThreadgroups(MTLSize(width:(n+t-1)/t,height:1,depth:1),
                                             threadsPerThreadgroup:MTLSize(width:t,height:1,depth:1))
                    enc.endEncoding()
                    cmd.commit()
                    cmd.waitUntilCompleted()
                    guard cmd.status == .completed else { throw failure }
                    if i == count-1 {
                        let offset = (bottomFirst ? y : h-y-rh)*w*8
                        pixels.withUnsafeMutableBytes { (ptr:UnsafeMutableRawBufferPointer) in
                            ptr.baseAddress!.advanced(by:offset).copyMemory(from:color.contents(),byteCount:n*8)
                        }
                        let weights = state[j][3].contents().assumingMemoryBound(to:Float.self)
                        for k in stride(from:0,to:n,by:257) {
                            effective += Double(weights[k])
                            samples += 1
                        }
                    }
                }
            }
            ci.clearCaches()
        }
        let output = CIImage(bitmapData:pixels,bytesPerRow:w*8,size:rect.size,format:.RGBA16,colorSpace:space)
        let note = String(format:"Metal · %.2f effective contributors",effective/Double(max(1,samples)))
        return (flip ? output.oriented(.downMirrored) : output,note)
    }
}
