import MachOParser
import SwiftUI

struct ContentView: View {
    @Environment(AppModel.self) private var model
    @State private var isDropTargeted = false

    var body: some View {
        @Bindable var model = model
        NavigationSplitView {
            List(Pane.allCases, selection: $model.pane) { pane in
                Label(pane.rawValue, systemImage: pane.icon)
                    .badge(badge(for: pane))
                    .tag(pane)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
            .disabled(model.analysis == nil)
        } detail: {
            detail
                .id(model.selectedTargetID) // reset per-pane state when switching slices
                .navigationTitle(model.file.map { ($0.path as NSString).lastPathComponent } ?? "Binary Inspector")
                .navigationSubtitle(model.selectedTarget?.label ?? "")
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                if model.targets.count > 1 {
                    Picker("Architecture", selection: Binding(get: { model.selectedTargetID }, set: { model.select($0) })) {
                        ForEach(model.targets) { Text($0.label).tag(Optional($0.id)) }
                    }
                    .frame(maxWidth: 240)
                    .help("Slice or archive member to inspect")
                }
                Toggle(isOn: $model.demangle) { Label("Demangle", systemImage: "wand.and.stars") }
                    .help("Demangle Swift and C++ symbol names (⇧⌘D)")
                Button { model.presentOpenPanel() } label: { Label("Open", systemImage: "folder") }
                    .help("Open a binary (⌘O)")
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            model.open(url)
            return true
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [8]))
                    .padding(8)
                    .allowsHitTesting(false)
            }
        }
    }

    @ViewBuilder
    private var detail: some View {
        if model.isLoading {
            ProgressView("Parsing…")
        } else if let analysis = model.analysis {
            switch model.pane ?? .overview {
            case .overview: OverviewPane(analysis: analysis)
            case .loadCommands: LoadCommandsPane(image: analysis.image)
            case .segments: SegmentsPane(image: analysis.image)
            case .sections: SectionsPane(image: analysis.image)
            case .symbols: SymbolsPane(rows: analysis.symbols)
            case .libraries: LibrariesPane(image: analysis.image)
            case .exports: ExportsPane(analysis: analysis)
            case .imports: ImportsPane(analysis: analysis)
            case .strings: StringsPane(strings: analysis.strings)
            case .functions: FunctionsPane(analysis: analysis)
            case .signature: SignaturePane(analysis: analysis)
            case .hex: HexPane(image: analysis.image)
            }
        } else if let error = model.errorMessage {
            ContentUnavailableView {
                Label("Could Not Open File", systemImage: "exclamationmark.triangle")
            } description: {
                Text(error)
            } actions: {
                Button("Open Another File…") { model.presentOpenPanel() }
            }
        } else {
            ContentUnavailableView {
                Label("No Binary Open", systemImage: "cpu")
            } description: {
                Text("Drop an executable, dylib, object file, static library, app or framework here, or press ⌘O.")
            } actions: {
                Button("Open…") { model.presentOpenPanel() }
                    .buttonStyle(.borderedProminent)
            }
        }
    }

    private func badge(for pane: Pane) -> Int {
        guard let a = model.analysis else { return 0 }
        switch pane {
        case .loadCommands: return a.image.loadCommands.count
        case .segments: return a.image.segments.count
        case .sections: return a.image.sections.count
        case .symbols: return a.symbols.count
        case .libraries: return a.image.linkedLibraries.count
        case .exports: return a.exports.count
        case .imports: return a.imports.count
        case .strings: return a.strings.count
        case .functions: return a.functions.count
        default: return 0
        }
    }
}

// MARK: - Shared bits

extension View {
    func mono(size: CGFloat = 12) -> some View {
        font(.system(size: size, design: .monospaced))
    }
}

/// Footer with a row count, shown under tables.
struct CountBar: View {
    let shown: Int
    let total: Int
    var noun = "items"
    var note: String?

    var body: some View {
        HStack {
            Text(shown == total ? "\(total) \(noun)" : "\(shown) of \(total) \(noun)")
            if let note { Text("· \(note)") }
            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.bar)
    }
}

struct ErrorBanner: View {
    let message: String
    var body: some View {
        Label(message, systemImage: "exclamationmark.triangle.fill")
            .foregroundStyle(.orange)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(8)
            .background(.orange.opacity(0.1))
    }
}

func matches(_ query: String, _ fields: String...) -> Bool {
    query.isEmpty || fields.contains { $0.localizedCaseInsensitiveContains(query) }
}
