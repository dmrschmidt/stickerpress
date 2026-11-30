import CoreTransferable
import CryptoKit
import Foundation
import UniformTypeIdentifiers

struct DroppedSticker: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        // Finder and Files provide URLs. Prefer them to preserve filenames and print history.
        ProxyRepresentation(importing: { (url: URL) in DroppedSticker(url: url) })
        DataRepresentation(importedContentType: .png) { try cache($0, extension: "png") }
        DataRepresentation(importedContentType: .jpeg) { try cache($0, extension: "jpg") }
    }

    private static func cache(_ data: Data, extension ext: String) throws -> Self {
        let directory = URL.cachesDirectory.appending(path: "StickerPress/Dropped Images")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let digest = SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
        let file = directory.appending(path: "Sticker-\(digest).\(ext)")
        if !FileManager.default.fileExists(atPath: file.path) {
            try data.write(to: file, options: .atomic)
        }
        return Self(url: file)
    }
}
