import CoreImage
import Foundation

// Exercise the same alignment, orientation, fusion and PNG export as the iPhone app.
// Two patches retain different fine texture in each exposure. Both share a
// non-repeating background so a valid registration has support across the frame.
@main
enum MergeTests {
    static let width = 768, height = 576
    static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!
    static let engine = Merge()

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

    static func main() throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: folder) }
        let js = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent("Source/register.js")
        let a = fixture(leftSharp: true), b = fixture(leftSharp: false)
        let urls = try [a,b].enumerated().map { index, frame -> URL in
            let url = folder.appendingPathComponent("\(index).png")
            try engine.ci.writePNGRepresentation(of: frame, to: url, format: .RGBA8, colorSpace: rgb)
            return url
        }
        let output = try engine.run(urls, columns: 0, scriptURL: js)
        defer { try? fm.removeItem(at: output) }
        guard let result = CIImage(contentsOf: output) else { throw Problem("Unreadable test PNG") }
        precondition(result.extent.width > 730 && result.extent.height > 540, "Excessive crop")
        for left in [true,false] {
            let low = try energy(left ? b : a, left: left)
            let high = try energy(left ? a : b, left: left)
            let actual = try energy(result, left: left)
            print("Left patch \(left), soft \(low), stacked \(actual), sharp \(high)")
            precondition(high > low + 4 && actual > low + 0.45 * (high - low), "Missing detail")
        }
        print("Core Image stack and PNG readback passed.")
    }
}
