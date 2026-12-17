import CryptoKit
import Foundation
import Observation

private struct Entry: Codable {
    var printed = false
    var awaitingConfirmation = false
}

@Observable @MainActor
final class PrintQueue {
    let printer = Printer()
    private(set) var folder: URL?
    private(set) var files: [URL] = []
    var selection: URL? // The proof stays visible even if the print selection is cleared.
    var selected: Set<URL> = []
    private(set) var printed: Set<URL> = []
    private var pending: Set<URL> = []
    var unconfirmed: URL? { files.first { pending.contains($0) } }
    var uncertain: Bool { unconfirmed != nil }
    private(set) var running = false
    private(set) var stopping = false
    private(set) var loading = false
    var message: String?
    var width = 48
    var density: PrintDensity = .standard
    private(set) var orientations: [URL: StickerOrientation] = [:]
    @ObservationIgnored private var scopedURLs: Set<URL> = []
    private let historyDirectory: URL
    private var keys: [URL: String] = [:]

    init(historyDirectory: URL = URL.applicationSupportDirectory.appending(path: "StickerPress/PrintHistory")) {
        self.historyDirectory = historyDirectory
    }

    var remaining: Set<URL> { Set(files).subtracting(printed) }

    func orientation(of url: URL) -> StickerOrientation { orientations[url] ?? .upright }

    func setOrientation(_ orientation: StickerOrientation, for url: URL) {
        guard !running else { return }
        orientations[url] = orientation == .upright ? nil : orientation
    }
    var targets: Set<URL> { selected.isEmpty ? remaining : selected }
    var includesReprints: Bool { !selected.isDisjoint(with: printed) }

    func open(_ url: URL) async { await open([url]) }

    func open(_ inputs: [URL]) async {
        guard !running, !loading, !inputs.isEmpty else { return }
        loading = true
        defer { loading = false }
        let sources = Set(inputs.filter(\.isFileURL))
        let acquired = Set(sources.subtracting(scopedURLs).filter { $0.startAccessingSecurityScopedResource() })
        do {
            let (incoming, directories) = try await Task.detached(priority: .userInitiated) {
                let properties: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
                var result: [URL: String] = [:]
                var directories: [URL] = []
                func include(_ file: URL) throws {
                    guard ["png", "jpg", "jpeg"].contains(file.pathExtension.lowercased()) else { return }
                    let info = try file.resourceValues(forKeys: properties)
                    guard info.isRegularFile == true else { return }
                    result[file.standardizedFileURL] = "\(file.lastPathComponent)|\(info.fileSize ?? 0)|\(info.contentModificationDate?.timeIntervalSince1970 ?? 0)"
                }
                for source in sources {
                    if try source.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true {
                        directories.append(source)
                        for child in try FileManager.default.contentsOfDirectory(at: source, includingPropertiesForKeys: Array(properties), options: [.skipsHiddenFiles]) {
                            try include(child)
                        }
                    } else { try include(source) }
                }
                return (result, directories)
            }.value
            guard !incoming.isEmpty else { throw PrintIssue("Choose a PNG, JPEG, or a folder containing stickers.") }
            try FileManager.default.createDirectory(at: historyDirectory, withIntermediateDirectories: true)
            // Opening a folder starts a batch. Individual image drops add to the current batch.
            let replacing = !directories.isEmpty
            var updatedKeys = replacing ? [:] : keys
            updatedKeys.merge(incoming) { _, new in new }
            let items = updatedKeys.keys.sorted {
                let order = $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                return order == .orderedSame ? $0.path < $1.path : order == .orderedAscending
            }
            var finished: Set<URL> = []
            var unresolved: Set<URL> = []
            for (parent, group) in Dictionary(grouping: items, by: { $0.deletingLastPathComponent() }) {
                let records = try readHistory(for: parent)
                for item in group {
                    guard let key = updatedKeys[item], let entry = records[key] else { continue }
                    if entry.printed { finished.insert(item) }
                    if entry.awaitingConfirmation { unresolved.insert(item) }
                }
            }
            if replacing {
                for old in scopedURLs.subtracting(sources) { old.stopAccessingSecurityScopedResource() }
                scopedURLs.formIntersection(sources)
            }
            scopedURLs.formUnion(acquired)
            keys = updatedKeys
            files = items
            orientations = orientations.filter { updatedKeys[$0.key] != nil }
            let parents = Set(items.map { $0.deletingLastPathComponent() })
            folder = parents.count == 1 ? parents.first : nil
            printed = finished
            pending = unresolved
            selected = replacing ? [] : Set(incoming.keys)
            selection = unconfirmed ?? items.first(where: { incoming[$0] != nil })
            message = nil
        } catch {
            for url in acquired { url.stopAccessingSecurityScopedResource() }
            message = error.localizedDescription
        }
    }

    private func historyFile(for parent: URL) -> URL {
        let path = parent.standardizedFileURL.resolvingSymlinksInPath().path
        let id = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return historyDirectory.appending(path: id + ".json")
    }

    private func readHistory(for parent: URL) throws -> [String: Entry] {
        do { return try JSONDecoder().decode([String: Entry].self, from: Data(contentsOf: historyFile(for: parent))) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return [:] }
    }

    private func save(_ urls: Set<URL>, entry: Entry) throws {
        for (parent, group) in Dictionary(grouping: urls, by: { $0.deletingLastPathComponent() }) {
            var records = try readHistory(for: parent)
            for url in group {
                guard let key = keys[url] else { throw PrintIssue("Reopen the sticker first.") }
                records[key] = entry
            }
            try JSONEncoder().encode(records).write(to: historyFile(for: parent), options: .atomic)
            if entry.printed { printed.formUnion(group) }
        }
    }

    private func record(_ url: URL, printed confirmed: Bool, pending: Bool) throws {
        try save([url], entry: Entry(printed: confirmed, awaitingConfirmation: pending))
    }

    func markSelectedPrinted() {
        guard !running, !loading, !uncertain else { return }
        do {
            try save(selected, entry: Entry(printed: true))
            selected.removeAll()
            message = nil
        } catch { message = error.localizedDescription }
    }

    func start() {
        guard !running, !uncertain, !loading, printer.ready else { return }
        let chosen = targets
        let batch = files.filter { chosen.contains($0) }
        guard !batch.isEmpty else { return }
        selected = Set(batch)
        running = true
        stopping = false
        message = nil
        let size = width
        let quality = density
        let turns = orientations
        Task {
            defer { running = false; stopping = false }
            for url in batch {
                selection = url
                do {
                    let raster = try await Task.detached(priority: .userInitiated) { try Raster.load(url, millimeters: size, orientation: turns[url] ?? .upright) }.value
                    guard !stopping else { return }
                    // Journal before the first byte so an interrupted app cannot silently resend.
                    try record(url, printed: printed.contains(url), pending: true)
                    do {
                        try await printer.printSticker(raster, density: quality)
                        try record(url, printed: true, pending: false)
                    } catch {
                        pending.insert(url)
                        throw error
                    }
                    selected.remove(url)
                } catch {
                    message = "\(url.lastPathComponent) — \(error.localizedDescription)"
                    return
                }
                if stopping { return }
            }
        }
    }

    func stopAfterCurrent() { stopping = true }

    func resolve(printed confirmed: Bool) {
        guard let url = unconfirmed, !running else { return }
        do {
            try record(url, printed: confirmed || printed.contains(url), pending: false)
            if confirmed { selected.remove(url) } else { selected.insert(url) }
            pending.remove(url)
            if let next = unconfirmed { selection = next }
            message = nil
        } catch { message = error.localizedDescription }
    }
}
