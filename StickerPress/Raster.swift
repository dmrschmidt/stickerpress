import CoreGraphics
import Foundation
import ImageIO

struct PrintIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum PrintDensity: UInt8, CaseIterable, Sendable {
    case light = 2, standard = 4, dark = 6

    var title: String {
        switch self {
        case .light: "Light"
        case .standard: "Standard"
        case .dark: "Dark"
        }
    }
}

struct Raster: Sendable {
    static let width = 576
    let height: Int
    let dots: Data // MSB first, 1 means black
    let proof: CGImage

    static func load(_ url: URL, millimeters: Int) throws -> Raster {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else {
            throw PrintIssue("Couldn’t read \(url.lastPathComponent). Check that the file is downloaded and opens as an image.")
        }
        let rotated = (5...8).contains(props[kCGImagePropertyOrientation] as? Int ?? 1)
        let drawWidth = min(width, max(1, millimeters * 12))
        let drawHeight = max(1, (Double(drawWidth) * Double(rotated ? w : h) / Double(rotated ? h : w)).rounded())
        guard drawHeight <= 12000 else { throw PrintIssue("This sticker is longer than one metre. Reduce its width or crop the image.") }
        let height = Int(drawHeight)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(drawWidth, height),
            kCGImageSourceShouldCacheImmediately: true
        ]
        let gray = CGColorSpaceCreateDeviceGray()
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                  bytesPerRow: width, space: gray, bitmapInfo: CGImageAlphaInfo.none.rawValue),
              let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else {
            throw PrintIssue("Couldn’t prepare \(url.lastPathComponent) for printing.")
        }
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (width - drawWidth) / 2, y: 0, width: drawWidth, height: height))
        var bytes = [UInt8](repeating: 0, count: width * height / 8)
        for i in 0..<(width * height) {
            if pixels[i] < 150 {
                bytes[i / 8] |= 0x80 >> (i % 8)
                pixels[i] = 0
            } else {
                pixels[i] = 255
            }
        }
        guard let proof = ctx.makeImage() else { throw PrintIssue("Couldn’t make the print preview.") }
        return Raster(height: height, dots: Data(bytes), proof: proof)
    }

    func segments(density: PrintDensity) -> [Data] {
        var result = [Data([0x1b, 0x40, 0x1f, 0x11, 2, density.rawValue, 0x1b, 0x61, 1])]
        for row in stride(from: 0, to: height, by: 255) {
            let lines = min(255, height - row)
            var block = Data([0x1d, 0x76, 0x30, 0, 72, 0, UInt8(lines), 0])
            block.append(dots[row * 72..<(row + lines) * 72])
            result.append(block)
        }
        result.append(Data([0x1b, 0x64, 3]))
        return result
    }
}
