// Compiled with Queue.swift and Raster.swift. This printer double never opens Bluetooth.
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

@MainActor final class Printer {
    var ready = true
    var attempts = 0
    var shouldFail = true
    var densities: [PrintDensity] = []
    func printSticker(_ raster: Raster, density: PrintDensity) async throws {
        densities.append(density)
        attempts += 1
        try await Task.sleep(for: .milliseconds(10))
        if attempts == 2 && shouldFail { throw PrintIssue("Lost completion signal.") }
    }
}

@main struct BatchCheck {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appending(path: UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: folder) }
        // Top-left black, remaining pixels transparent. Image is 256 rows at full width.
        let width = 576, height = 256
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels[3] = 255
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        let image = CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue), provider: provider,
                            decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
        for name in ["10.png", "2.png", "1.png"] {
            let dest = CGImageDestinationCreateWithURL(folder.appending(path: name) as CFURL, UTType.png.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, image, nil)
            precondition(CGImageDestinationFinalize(dest))
        }
        try Data().write(to: folder.appending(path: "notes.txt"))
        let history = folder.appending(path: "history")
        let queue = PrintQueue(historyDirectory: history)
        await queue.open(folder)
        precondition(queue.files.map(\.lastPathComponent) == ["1.png", "2.png", "10.png"])
        let raster = try Raster.load(queue.files[0], millimeters: 48)
        precondition(raster.height == 256 && raster.dots.first == 128 && raster.dots.dropFirst().allSatisfy { $0 == 0 })
        for (density, value) in [(PrintDensity.light, UInt8(2)), (.standard, 4), (.dark, 6)] {
            precondition(raster.segments(density: density)[0] == Data([27,64,31,17,2,value,27,97,1]))
        }
        let segments = raster.segments(density: .standard)
        precondition(segments.count == 4 && segments[1].prefix(8) == Data([29,118,48,0,72,0,255,0]))
        precondition(segments[2].count == 80 && segments[2][6] == 1 && segments.last == Data([27,100,3]))
        let narrow = try Raster.load(queue.files[0], millimeters: 24)
        precondition(narrow.height == 128 && narrow.dots.count == 128 * 72)
        func waitForIdle() async throws {
            let deadline = ContinuousClock.now + .seconds(5)
            while queue.running {
                precondition(ContinuousClock.now < deadline)
                try await Task.sleep(for: .milliseconds(2))
            }
        }
        let one = queue.files[0], two = queue.files[1], ten = queue.files[2]
        queue.selected = [one, ten]
        queue.density = .dark
        queue.start()
        queue.start()
        try await waitForIdle()
        precondition(queue.printed == [one] && queue.unconfirmed == ten && queue.selected == [ten])
        precondition(queue.printer.densities == [.dark, .dark])
        queue.start()
        precondition(!queue.running)
        let reopened = PrintQueue(historyDirectory: history)
        await reopened.open(folder)
        precondition(reopened.unconfirmed == ten && reopened.printed == [one])
        reopened.resolve(printed: true)
        precondition(reopened.targets == [two] && reopened.printed == [one, ten])
        await queue.open(folder)
        precondition(!queue.uncertain && queue.targets == [two])
        queue.start()
        try await waitForIdle()
        precondition(queue.printed == Set(queue.files) && queue.printer.attempts == 3)
        await queue.open(folder)
        precondition(queue.targets.isEmpty)
        queue.selected = [one, ten]
        precondition(queue.includesReprints)
        queue.start()
        while queue.printer.attempts < 4 { try await Task.sleep(for: .milliseconds(1)) }
        queue.stopAfterCurrent()
        try await waitForIdle()
        precondition(queue.selected == [ten] && queue.printer.attempts == 4)
        try Data([0]).appendToFile(two)
        await queue.open(folder)
        precondition(queue.remaining == [two])
        queue.selected = [two]
        queue.markSelectedPrinted()
        await queue.open(folder)
        precondition(queue.remaining.isEmpty)
        let other = folder.appending(path: "Another folder")
        try fm.createDirectory(at: other, withIntermediateDirectories: true)
        let sameName = other.appending(path: one.lastPathComponent)
        try fm.copyItem(at: one, to: sameName)
        let drops = PrintQueue(historyDirectory: history)
        await drops.open([one, one])
        precondition(drops.files == [one] && drops.printed == [one])
        await drops.open([two, sameName])
        precondition(drops.files.count == 3 && drops.selected == [two, sameName])
        precondition(drops.remaining == [sameName])
        drops.markSelectedPrinted()
        await drops.open(other)
        precondition(drops.files == [sameName] && drops.printed == [sameName])
        await drops.open([folder.appending(path: "notes.txt")])
        precondition(drops.files == [sameName] && drops.message != nil)
        print("Passed individual and multiple image imports, deduplication and cross-folder history.")
        print("Passed raster, density bytes, selected subset order, interruption, relaunch, reprint, stop, changed file and manual history checks.")
    }
}

private extension Data {
    func appendToFile(_ url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: self)
    }
}
