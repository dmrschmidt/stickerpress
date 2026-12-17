import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@main
struct StickerPressApp: App {
    @State private var queue = PrintQueue()
    var body: some Scene {
        WindowGroup { Desk(queue: queue) }
    }
}

struct Desk: View {
    @Bindable var queue: PrintQueue
    @Environment(\.colorScheme) private var scheme
    @State private var showingStickers = false
    @State private var confirmingReprint = false
    @State private var importing = false
    @State private var pickingPhotos = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var targeted = false
    @State private var raster: Raster?
    @State private var previewError: String?
    private var locked: Bool { queue.running || queue.loading }
    private let accent = Color(red: 0.88, green: 0.31, blue: 0.09)
    struct ProofKey: Hashable { let url: URL?; let width: Int; let orientation: StickerOrientation }

    var body: some View {
        NavigationStack {
            GeometryReader { geometry in
                VStack(spacing: 0) {
                    if queue.files.isEmpty {
                        Spacer()
                        ContentUnavailableView {
                            Label("Add stickers", systemImage: "photo.stack")
                        } description: {
                            #if os(iOS)
                            Text("Pick images from your photo library, or open sticker files or a folder.")
                            #else
                            Text("Drop PNG or JPEG images, or open a sticker folder.")
                            #endif
                        } actions: {
                            #if os(iOS)
                            Button("Photo Library", systemImage: "photo.on.rectangle", action: { pickingPhotos = true })
                                .buttonStyle(.glassProminent).tint(accent)
                            Button("Files…", systemImage: "folder", action: { importing = true })
                                .buttonStyle(.glass)
                            #else
                            Button("Choose files or folder…", systemImage: "folder", action: { importing = true })
                                .buttonStyle(.glassProminent).tint(accent)
                            #endif
                        }
                        Spacer()
                    } else if geometry.size.width >= 700 {
                        HStack(spacing: 0) {
                            stickerList.frame(width: min(385, geometry.size.width * 0.40))
                            Divider()
                            proof
                        }
                    } else {
                        proof
                        Button("Stickers · \(queue.files.count)", systemImage: "checklist") { showingStickers = true }
                            .buttonStyle(.glass).padding(.bottom, 8)
                    }
                    if queue.files.isEmpty == false { controls }
                    if let message = queue.message ?? queue.printer.problem {
                        Text(message).font(.callout).foregroundStyle(.primary)
                            .frame(maxWidth: .infinity).padding(10).background(.thinMaterial)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background {
                    LinearGradient(colors: scheme == .dark ? [Color(white: 0.14), Color(white: 0.07)] :
                                    [Color(red: 0.98, green: 0.97, blue: 0.94), Color(red: 0.89, green: 0.89, blue: 0.87)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                }
                .overlay { if targeted { RoundedRectangle(cornerRadius: 12).stroke(accent, lineWidth: 3).allowsHitTesting(false) } }
            }
            .navigationTitle(queue.folder?.lastPathComponent ?? "Sticker Press")
            .toolbar {
                ToolbarItem {
                    #if os(iOS)
                    Menu("Add stickers", systemImage: "plus") {
                        Button("Photo Library", systemImage: "photo.on.rectangle") { pickingPhotos = true }
                        Button("Files", systemImage: "folder") { importing = true }
                    }.disabled(locked)
                    #else
                    Button("Choose files or folder", systemImage: "folder") { importing = true }
                        .disabled(locked)
                    #endif
                }
                ToolbarItem {
                    if queue.printer.ready {
                        let level = queue.printer.batteryPercent
                        Label(level.map { "M02 Pro · \($0)%" } ?? "M02 Pro · Battery —",
                              systemImage: batterySymbol(level))
                            .labelStyle(.titleAndIcon)
                            .monospacedDigit()
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.leading, 4)
                            .padding(.trailing, 12)
                            .accessibilityLabel(level.map { "M02 Pro connected, battery \($0) percent" }
                                                ?? "M02 Pro connected, battery level unavailable")
                    } else {
                        Button(queue.printer.searching ? "Connecting…" : "Connect M02 Pro", systemImage: "printer") {
                            queue.printer.connect()
                        }.labelStyle(.titleAndIcon).disabled(queue.printer.searching || queue.running)
                    }
                }
            }
        }
        .sheet(isPresented: $showingStickers) {
            NavigationStack {
                stickerList.navigationTitle("Stickers")
                    .toolbar { Button("Done") { showingStickers = false } }
            }.presentationDetents([.medium, .large])
        }
        .confirmationDialog("Print another copy of previously printed stickers?", isPresented: $confirmingReprint) {
            Button("Print \(queue.targets.count) selected") { queue.start() }
            Button("Cancel", role: .cancel) {}
        }
        .onChange(of: queue.selected) { previous, current in
            guard !queue.running, !queue.uncertain else { return }
            let added = current.subtracting(previous)
            if added.count == 1 { queue.selection = added.first }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder, .png, .jpeg], allowsMultipleSelection: true) { result in
            switch result {
            case .success(let urls): Task { await queue.open(urls) }
            case .failure(let error): if (error as NSError).code != NSUserCancelledError { queue.message = error.localizedDescription }
            }
        }
        .photosPicker(isPresented: $pickingPhotos, selection: $photoItems, matching: .images,
                      preferredItemEncoding: .compatible)
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task { await importPhotos(items) }
        }
        .dropDestination(for: DroppedSticker.self) { items, _ in
            let urls = items.map(\.url).filter(\.isFileURL)
            guard !locked, !urls.isEmpty else { return false }
            Task { await queue.open(urls) }
            return true
        } isTargeted: { targeted = $0 && !locked }
        .task(id: ProofKey(url: queue.selection, width: queue.width,
                           orientation: queue.selection.map(queue.orientation(of:)) ?? .upright)) {
            raster = nil
            previewError = nil
            guard let url = queue.selection else { return }
            let width = queue.width
            let orientation = queue.orientation(of: url)
            do {
                let image = try await Task.detached(priority: .userInitiated) {
                    try Raster.load(url, millimeters: width, orientation: orientation)
                }.value
                if !Task.isCancelled { raster = image }
            } catch {
                if !Task.isCancelled { previewError = error.localizedDescription }
            }
        }
    }

    private func importPhotos(_ items: [PhotosPickerItem]) async {
        var urls: [URL] = []
        var failure: String?
        for item in items {
            do {
                if let photo = try await item.loadTransferable(type: PickedPhoto.self) { urls.append(photo.url) }
            } catch { failure = error.localizedDescription }
        }
        guard !urls.isEmpty else {
            queue.message = failure ?? "Couldn’t load the selected photos as PNG or JPEG."
            return
        }
        await queue.open(urls)
        if let failure, queue.message == nil { queue.message = "Some photos couldn’t be added: \(failure)" }
    }

    private func batterySymbol(_ percent: Int?) -> String {
        guard let percent else { return "printer.fill" }
        return switch percent {
        case 0..<13: "battery.0percent"
        case 13..<38: "battery.25percent"
        case 38..<63: "battery.50percent"
        case 63..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    private var stickerList: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("\(queue.selected.count) selected").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Menu("Selection", systemImage: "checklist") {
                    Button("Select all") { queue.selected = Set(queue.files) }
                    Button("Select unprinted") { queue.selected = queue.remaining }
                    Button("Clear selection") { queue.selected = [] }
                    Divider()
                    Button("Mark selected as printed") { queue.markSelectedPrinted() }.disabled(queue.selected.isEmpty)
                }
            }.padding(10)
            List(queue.files, id: \.self, selection: $queue.selected) { url in
                HStack {
                    Button {
                        if !queue.selected.insert(url).inserted { queue.selected.remove(url) }
                        queue.selection = url
                    } label: {
                        Image(systemName: queue.selected.contains(url) ? "checkmark.square.fill" : "square")
                            .frame(minWidth: 28, minHeight: 30)
                    }.buttonStyle(.borderless)
                        .accessibilityLabel(queue.selected.contains(url) ? "Deselect \(url.lastPathComponent)" : "Select \(url.lastPathComponent)")
                    Text(url.lastPathComponent).lineLimit(1)
                    Spacer()
                    if queue.orientation(of: url) == .rotated {
                        Image(systemName: "rotate.right").foregroundStyle(.secondary)
                            .accessibilityLabel("Rotated 90 degrees")
                    }
                    if queue.unconfirmed == url {
                        Label("Check paper", systemImage: "questionmark.circle").foregroundStyle(.orange)
                    } else if queue.printed.contains(url) {
                        Label("Printed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                }.font(.callout).tag(url)
            }.listStyle(.plain)
        }.disabled(locked || queue.uncertain)
    }

    private var proof: some View {
        VStack(spacing: 12) {
            VStack(spacing: 12) {
                if let raster {
                    Image(decorative: raster.proof, scale: 1).interpolation(.none)
                        .resizable().aspectRatio(contentMode: .fit)
                        .shadow(color: .black.opacity(0.16), radius: 8, y: 4)
                    Text("\(queue.width) × \(Int((Double(raster.height) / 12).rounded())) mm")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                } else if let previewError { Text(previewError) }
                else if queue.selection != nil { ProgressView("Preparing preview…") }
                else { Text("Select a sticker") }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine).accessibilityLabel("Print preview, \(queue.selection?.lastPathComponent ?? "")")
            if let url = queue.selection {
                Picker("Orientation", selection: Binding(get: { queue.orientation(of: url) },
                                                          set: { queue.setOrientation($0, for: url) })) {
                    ForEach(StickerOrientation.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented).frame(maxWidth: 280)
                .disabled(locked || queue.uncertain)
            }
        }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var controls: some View {
        VStack(spacing: 10) {
            if queue.uncertain {
                Text("Did \(queue.unconfirmed?.lastPathComponent ?? "this sticker") print completely?").font(.headline)
                HStack {
                    Button("No, keep in queue") { queue.resolve(printed: false) }
                    Button("Yes, mark printed") { queue.resolve(printed: true) }
                }.buttonStyle(.bordered)
            }
            ProgressView(value: Double(queue.printed.count), total: Double(queue.files.count))
                .tint(accent).accessibilityLabel("Printed stickers")
            HStack {
                Menu {
                    Picker("Print width", selection: $queue.width) {
                        ForEach(10...48, id: \.self) { Text("\($0) mm").tag($0) }
                    }
                } label: { Label("\(queue.width) mm", systemImage: "ruler") }
                Picker("Print density", selection: $queue.density) {
                    ForEach(PrintDensity.allCases, id: \.self) { Text($0.title).tag($0) }
                }.pickerStyle(.menu)
            }.disabled(locked || queue.uncertain)
            HStack {
                Text("\(queue.printed.count) of \(queue.files.count) printed")
                    .font(.callout).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if queue.running {
                    Button(queue.stopping ? "Stopping…" : "Stop after sticker") { queue.stopAfterCurrent() }.disabled(queue.stopping)
                } else {
                    Button(printTitle, systemImage: "printer") {
                        if queue.includesReprints { confirmingReprint = true }
                        else { queue.start() }
                    }
                    .buttonStyle(.glassProminent).tint(accent)
                    .disabled(!queue.printer.ready || queue.targets.isEmpty || queue.uncertain || queue.loading)
                }
            }.buttonStyle(.glass).controlSize(.large)
        }.padding().background(.bar)
    }

    private var printTitle: String {
        if !queue.selected.isEmpty { return "Print selected (\(queue.selected.count))" }
        return queue.printed.isEmpty ? "Print all" : "Print remaining (\(queue.remaining.count))"
    }
}
