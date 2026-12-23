import CoreImage
import Metal
import Foundation
import JavaScriptCore

// Exercise the same alignment, orientation, fusion and PNG export as the iPhone app.
// Two patches retain different fine texture in each exposure. Both share a
// non-repeating background so a valid registration has support across the frame.
@main
enum MergeTests {
    static let width = 768, height = 576
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let p3 = CGColorSpace(name: CGColorSpace.displayP3)!
    static let engine = Merge()

    // The second frame disagrees completely on a local patch. A simple average
    // turns the green patch yellow, and an sRGB round trip reduces its gamut.
    static func withPatch(_ frame: CIImage, green: Bool) -> CIImage {
        let pixel: [UInt8] = green ? [0,255,0,255] : [255,0,0,255]
        let chip = CIImage(bitmapData: Data(pixel), bytesPerRow: 4,
                           size: CGSize(width: 1, height: 1), format: .RGBA8, colorSpace: p3)
        let patch = CGRect(x: width/2 - 32, y: height/4 - 32, width: 64, height: 64)
        return chip.clampedToExtent().cropped(to: patch).composited(over: frame)
    }

    static func verifyPatch(_ image: CIImage) {
        let bounds = CGRect(x: floor(image.extent.midX), y: floor(image.extent.height/4),
                            width: 1, height: 1)
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            engine.ci.render(image, toBitmap: buffer.baseAddress!, rowBytes: 4, bounds: bounds,
                             format: .RGBA8, colorSpace: p3)
        }
        print("Display P3 reference patch after fusion \(pixel)")
        precondition(pixel[0] < 20 && pixel[1] > 245 && pixel[2] < 20 && pixel[3] == 255,
                     "Lost P3 colour, misplaced strip or ghosted local motion")
    }

    static func verifyStudio() throws {
        // Deterministic simulated sensor noise on a flat, stationary field.
        // Keep synthetic values inside the stable confidence window.
        let side = 192
        let bounds = CGRect(x: 0, y: 0, width: side, height: side)
        var state: UInt32 = 0x71BD2E11
        var frames: [CIImage] = []
        for _ in 0..<4 {
            var pixels = [UInt8]()
            pixels.reserveCapacity(side * side * 4)
            for _ in 0..<(side * side) {
                state = state &* 1664525 &+ 1013904223
                let value = UInt8(123 + (state >> 16) % 11)
                pixels.append(contentsOf: [value, value, value, 255])
            }
            frames.append(CIImage(bitmapData: Data(pixels), bytesPerRow: side * 4,
                                  size: bounds.size, format: .RGBA8, colorSpace: p3))
        }
        func rms(_ image: CIImage) -> Double {
            var pixels = [UInt8](repeating: 0, count: side * side * 4)
            pixels.withUnsafeMutableBytes { buffer in
                engine.ci.render(image, toBitmap: buffer.baseAddress!, rowBytes: side * 4,
                                 bounds: bounds, format: .RGBA8, colorSpace: p3)
            }
            var squared = 0.0
            for i in stride(from: 0, to: pixels.count, by: 4) {
                let error = Double(pixels[i]) - 128
                squared += error * error
            }
            return sqrt(squared / Double(side * side))
        }
        let single = rms(frames[0])
        let stack = try engine.fuse(frames, studio: true)
        let merged = rms(stack)
        print("Synthetic four-frame Studio RMS noise, original \(single), merged \(merged)")
        precondition(single > 2.5 && merged < single * 0.68, "Studio failed to reduce synthetic noise")
    }

    static func fixture(leftSharp: Bool) -> CIImage {
        var data = [UInt8]()
        data.reserveCapacity(width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let u = Double(x), v = Double(y)
                let a = 36 * sin(u/22 + v/40) + 22 * cos(v/8 - u/30)
                let b = 14 * cos(u*v/7300) + 12 * sin(u/6 + v*v/10300)
                let left = x < width/2
                let patch = (95..<285).contains(x) || (480..<670).contains(x)
                let visible = patch && (130..<446).contains(y) && leftSharp == left
                let stripe = visible ? ((x/4 + y/6).isMultiple(of: 2) ? 32 : -32) : 0
                let level = UInt8(clamping: 125 + Int(a+b) + stripe)
                data.append(contentsOf: [level, level, level, 255])
            }
        }
        return CIImage(bitmapData: Data(data), bytesPerRow: width*4,
                       size: CGSize(width: width, height: height), format: .RGBA8, colorSpace: rgb)
    }

    static func energy(_ image: CIImage, left: Bool) throws -> Double {
        let x0 = image.extent.minX + image.extent.width * (left ? 0.25 : 0.75) - 64
        let area = CGRect(x: floor(x0), y: floor(image.extent.midY)-64, width: 128, height: 128)
        let crop = image.cropped(to: area).transformed(by: .init(translationX: -area.minX, y: -area.minY))
        let pixels = try engine.plane(crop,128,128)
        var sum = 0
        for i in 1..<pixels.count where i % 128 != 0 {
            sum += abs(Int(pixels[i]) - Int(pixels[i-1]))
        }
        return Double(sum)/Double(127*128)
    }

    static func verifyDetail() throws {
        let area = CGRect(x:0,y:0,width:512,height:320)
        let dark = CIImage(color:CIColor(red:0.21,green:0.21,blue:0.21)).cropped(to:area)
        let bright = CIImage(color:.white).cropped(to:CGRect(x:416,y:0,width:96,height:320))
        let field = bright.composited(over:dark)
        let developed = try engine.develop(field,look:.legacy)
        let a = try engine.plane(field,128,80)
        let b = try engine.plane(developed,128,80)
        let p = 40 * 128
        let natural = try engine.plane(engine.develop(field),128,80)
        let dim = try engine.plane(engine.develop(field,iso:3200),128,80)
        let neutral = try engine.plane(engine.develop(field,look:.neutral),128,80)
        precondition(neutral == a && natural[p+20] > a[p+20] && natural[p+20] < b[p+20])
        precondition(dim[p+20] <= natural[p+20] && dim[p+20] >= a[p+20])
        for look in RenderLook.allCases {
            let render = try engine.develop(field,look:look)
            let samples = try engine.plane(render,128,80)
            precondition(render.extent == area && samples[p+118] >= 252)
        }
        print("Shadow sample",a[p+20],b[p+20],"white",b[p+118])
        precondition(b[p+20] > a[p+20] + 9 && b[p+118] >= 252)
        let source = fixture(leftSharp:true)
        let before = try energy(source,left:true)
        let after = try energy(engine.develop(source),left:true)
        print("Texture before and after Detail",before,after)
        precondition(after > before * 0.95 && after < before * 1.8)
        let original = engine.ci.jpegRepresentation(of:field,colorSpace:rgb,options:[:])
        guard let original else { throw Problem("No JPEG") }
        let url = try engine.developPhoto(original)
        defer { try? FileManager.default.removeItem(at:url) }
        guard let result = CIImage(contentsOf:url), result.extent == area else { throw Problem("Detail size changed") }
    }

    static func verifyFocusMotion() throws {
        // A sharp repeating edge over a deeply defocused reference changes
        // point colour substantially without changing coarse neighbourhoods.
        // Moving the same sharp edge one pixel should keep the anchor intact.
        let w = 512, h = 128
        var bytes = [UInt8]()
        for _ in 0..<h {
            for x in 0..<w {
                let v: UInt8 = (x/14).isMultiple(of:2) ? 20 : 230
                bytes.append(contentsOf:[v,v,v,255])
            }
        }
        let crisp = CIImage(bitmapData:Data(bytes),bytesPerRow:w*4,
                            size:CGSize(width:w,height:h),format:.RGBA8,colorSpace:p3)
        let soft = crisp.clampedToExtent().applyingGaussianBlur(sigma:11).cropped(to:crisp.extent)
        let shifted = crisp.clampedToExtent().transformed(by:.init(translationX:1,y:0)).cropped(to:crisp.extent)
        let ref = try engine.plane(crisp,w,h)
        let recovered = try engine.plane(engine.fuse([soft,crisp]),w,h)
        let guarded = try engine.plane(engine.fuse([crisp,shifted]),w,h)
        var error = 0, worstGhost = 0
        for x in 64..<(w-64) {
            let i = h/2*w + x
            error += abs(Int(recovered[i])-Int(ref[i]))
            worstGhost = max(worstGhost,abs(Int(guarded[i])-Int(ref[i])))
        }
        let meanError = Double(error)/Double(w-128)
        print("Defocus recovery MAE",meanError,"shifted edge maximum error",worstGhost)
        precondition(meanError < 12, "A blurred anchor vetoed sharp detail")
        precondition(worstGhost < 12, "A displaced edge contaminated the sharp reference")
    }

    static func verifyStudioTone() throws {
        let bounds = CGRect(x:0,y:0,width:640,height:320)
        // A small, dark subject against a bright background. The subject falls
        // below the old fifth-of-frame shadow metering threshold.
        let subject = CIImage(color:CIColor(red:0.15,green:0.15,blue:0.15))
            .cropped(to:CGRect(x:272,y:0,width:96,height:320))
        let field = subject.composited(over:CIImage(color:.white).cropped(to:bounds))
        let single = try engine.plane(engine.develop(field),128,64)
        let studio = try engine.plane(engine.develop(field,studio:true),128,64)
        let mid = 32*128+64
        print("Small subject Detail and Studio",single[mid],studio[mid],"highlight",studio[mid+32])
        precondition(Int(studio[mid]) >= Int(single[mid])+3 && studio[mid+32] >= 252)
    }

    static func verifyLargeStack() throws {
        let rect = CGRect(x:0,y:0,width:3200,height:3000)
        let frame = CIImage(color:CIColor(red:0.5,green:0.5,blue:0.5)).cropped(to:rect)
        let result = try engine.fuse(Array(repeating:frame,count:11),studio:true)
        let samples = try engine.plane(result,160,150)
        precondition(result.extent == rect && samples.allSatisfy { $0 > 85 && $0 < 210 })
        print("Large stack passed, 11 frames, 105.6 million input pixels")
    }

    static func main() throws {
        try Merge.checkBudget(pixels: 48_771_072, bytesPerPixel: 24, available: 2_000_000_000)
        do {
            try Merge.checkBudget(pixels: 48_771_072, bytesPerPixel: 24, available: 800_000_000)
            preconditionFailure("Low-memory export must fail before rendering")
        } catch is Problem { }
        try verifyDetail()
        try verifyFocusMotion()
        try verifyStudioTone()
        try verifyLargeStack()
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let js = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Source/register.js")
        let a = fixture(leftSharp: true), b = fixture(leftSharp: false)
        // Odd dimensions force a partial final band. Compare every decoded
        // pixel including the boundaries against the native writer.
        let patchBounds = CGRect(x:3,y:7,width:751,height:537)
        let thumb = BandPreview()
        let bands = try Merge(thumbnail:thumb).export(a,bounds:patchBounds)
        precondition(thumb.image?.width == 751 && thumb.image?.height == 537)
        let native = try engine.export(a,bounds:patchBounds,streaming:false)
        defer { for url in [bands,native] { try? fm.removeItem(at:url) } }
        func decoded(_ url:URL) throws -> [UInt16] {
            guard let im = CIImage(contentsOf:url), im.extent.size == patchBounds.size else {
                throw Problem("PNG size or decode failure")
            }
            var samples = [UInt16](repeating:0,count:751*537*4)
            samples.withUnsafeMutableBytes {
                engine.ci.render(im,toBitmap:$0.baseAddress!,rowBytes:751*8,bounds:im.extent,
                                 format:.RGBA16,colorSpace:p3)
            }
            return samples
        }
        let readback = try decoded(bands), expected = try decoded(native)
        let worst = zip(readback,expected).reduce(0) { max($0,abs(Int($1.0)-Int($1.1))) }
        precondition(worst <= 256,"Strip export mismatch: \(worst)")
        print("Strip export maximum channel difference:",worst)
        let direct = try engine.fuse([a,b])
        if MTLCreateSystemDefaultDevice() != nil {
            for studio in [true,false] {
                let inputs = [a,b,a]
                let gpu = try engine.metalFuse(inputs.count,a.extent,studio) { inputs[$0] }
                let cpu = try engine.fuse(inputs,studio:studio)
                let p = try engine.plane(gpu.image,384,288)
                let q = try engine.plane(cpu,384,288)
                let error = zip(p,q).reduce(0) { $0 + abs(Int($1.0)-Int($1.1)) }
                precondition(Double(error)/Double(p.count) < 1, "GPU parity failed")
            }
        } else { print("No Metal device on runner. GPU parity pending.") }
        let localEnergy = try energy(direct,left:false)
        FileHandle.standardError.write(Data("Before alignment, right patch energy \(localEnergy)\n".utf8))
        // Check the actual JavaScriptCore -> Core Image rotation convention.
        guard let context = JSContext() else { throw Problem("No JS context") }
        context.evaluateScript(try String(contentsOf:js,encoding:.utf8))
        let turn = CGAffineTransform(translationX:a.extent.midX,y:a.extent.midY)
            .rotated(by:.pi/180).translatedBy(x:-a.extent.midX,y:-a.extent.midY)
        let tilted = a.clampedToExtent().transformed(by:turn).cropped(to:a.extent)
        let pair = try engine.alignStack([a,tilted],js:context)
        let reference = try engine.plane(pair[0],360,270)
        let aligned = try engine.plane(pair[1],360,270)
        var difference = 0
        for i in reference.indices { difference += abs(Int(reference[i])-Int(aligned[i])) }
        let mae = Double(difference)/Double(reference.count)
        print("One degree corrected grayscale MAE",mae)
        guard mae < 2.5 else { throw Problem("Rotated fixture residual \(mae)") }
        let urls = try [a,b].enumerated().map { index, frame -> URL in
            let url = folder.appendingPathComponent("\(index).png")
            try engine.ci.writePNGRepresentation(of: frame, to: url, format: .RGBA8, colorSpace: rgb)
            return url
        }
        let full = try engine.run(urls, columns:0, scriptURL:js, fullFrame:true)
        defer { try? fm.removeItem(at:full) }
        guard let master = CIImage(contentsOf:full), master.extent == a.extent else { throw Problem("Lost full frame") }
        let black = CIImage(color:.black).cropped(to:CGRect(x:0,y:0,width:128,height:128))
        let white = CIImage(color:.white).cropped(to:CGRect(x:0,y:0,width:192,height:192))
        let restored = engine.restoreBorders(black,crop:CGRect(x:32,y:32,width:128,height:128),reference:white)
        let mask = try engine.plane(restored,192,192)
        precondition(mask[0] > 250 && mask[96*192+96] < 5 && mask[192*192-1] > 250)
        let start = Date()
        var alignedIndices = [Int]()
        let output = try engine.run(urls, columns: 0, scriptURL: js, positions:[0.50,0.54],
                                    onAligned:{ alignedIndices = $0 })
        precondition(alignedIndices == [0,1], "Missing registration diagnostics")
        print("Two-frame \(width)x\(height) registration, stack and export \(Date().timeIntervalSince(start)) s")
        defer { try? fm.removeItem(at: output) }
        guard let result = CIImage(contentsOf: output) else { throw Problem("Unreadable test PNG") }
        precondition(result.extent.width > 730 && result.extent.height > 540, "Excessive crop")
        for left in [true,false] {
            let low = try energy(left ? b : a, left: left)
            let high = try energy(left ? a : b, left: left)
            let actual = try energy(result, left: left)
            print("Left patch \(left), soft \(low), stacked \(actual), sharp \(high)")
            guard high > low + 4 && actual >= 0.95 * high else {
                throw Problem("Detail regression in left=\(left), stacked \(actual), source \(high)")
            }
        }
        // A repeated out-of-focus region should not overwhelm the single sharp plane.
        let repeated = try engine.fuse([a] + Array(repeating:b,count:6))
        let baseEnergy = try energy(a,left:true)
        let repeatedEnergy = try energy(repeated,left:true)
        print("Detail retained with six softer competitors", repeatedEnergy/baseEnergy)
        precondition(repeatedEnergy > 0.9 * baseEnergy)
        let header = try Data(contentsOf: output).prefix(25)
        precondition(header.count == 25 && header[24] == 16, "Expected a 16-bit PNG IHDR")
        let fused = try engine.fuse([withPatch(a, green: true), withPatch(b, green: false)])
        let wideOutput = try engine.export(fused, bounds: fused.extent)
        defer { try? fm.removeItem(at: wideOutput) }
        guard let wide = CIImage(contentsOf: wideOutput) else { throw Problem("Unreadable P3 test PNG") }
        verifyPatch(wide)
        let stationary = try engine.fuse([withPatch(a, green: true), withPatch(a, green: false)], studio: true)
        verifyPatch(stationary)
        try verifyStudio()
        print("Core Image stack, 16-bit PNG readback, Studio and wide-gamut reference checks passed.")
    }
}
