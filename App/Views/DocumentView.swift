import MachOParser
import SwiftUI
import UniformTypeIdentifiers

/// The window for one open binary: a three-column split view with the structure tree,
/// a sortable table, and the inspector with a hex view.
struct DocumentView: View {
    @State private var model: DocumentModel
    @AppStorage(Preferences.demangle) private var demangle = true
    @Environment(\.openDocument) private var openDocument
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var isDropTargeted = false

    init(fileURL: URL?) {
        _model = State(initialValue: DocumentModel(url: fileURL))
    }

    var body: some View {
        Group {
            switch model.state {
            case .loading:
                ProgressView {
                    Text("Opening \(model.displayName)…")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case let .failed(error):
                ContentUnavailableView {
                    Label(error.title, systemImage: "exclamationmark.triangle")
                } description: {
                    Text(error.message)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .loaded:
                splitView
            }
        }
        .frame(minWidth: 820, minHeight: 480)
        .task { await model.load() }
        .onChange(of: demangle, initial: true) { model.demangle = demangle }
        .focusedSceneValue(\.documentModel, model)
        .background(WindowConfigurator(autosaveName: model.autosaveName))
        .dropDestination(for: URL.self) { urls, _ in
            for url in urls { Task { try? await openDocument(at: url) } }
            return !urls.isEmpty
        } isTargeted: { isDropTargeted = $0 }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, lineWidth: 3)
                    .padding(4)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .fileExporter(isPresented: exportPresented, document: model.exportRequest.map { ExportFile(node: $0.node) },
                      contentTypes: [.json, .plainText], defaultFilename: model.exportRequest?.filename) { _ in
            model.exportRequest = nil
        }
    }

    private var exportPresented: Binding<Bool> {
        Binding(get: { model.exportRequest != nil }, set: { if !$0 { model.exportRequest = nil } })
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 200, ideal: 260, max: 420)
        } content: {
            ContentColumn(model: model)
                .navigationSplitViewColumnWidth(min: 320, ideal: 460)
        } detail: {
            InspectorColumn(model: model)
        }
        .searchable(text: $model.searchText, placement: .toolbar, prompt: searchPrompt)
        .navigationTitle(model.displayName)
        .navigationSubtitle(subtitle)
        .toolbar {
            if model.targets.count > 1 {
                ToolbarItem(placement: .primaryAction) {
                    Picker("Architecture", selection: targetSelection) {
                        ForEach(model.targets) { target in
                            Text(target.label).tag(Optional(target.id))
                        }
                    }
                    .pickerStyle(.menu)
                    .fixedSize()
                    .help("Choose the architecture slice to inspect")
                }
            }
        }
    }

    private var searchPrompt: Text {
        Text(model.selectedNode.map { "Filter \($0.title)" } ?? "Filter")
    }

    private var subtitle: String {
        guard let file = model.file else { return "" }
        switch file.format {
        case .universal: return "Universal, \(file.slices.count) architectures"
        case .archive: return "Static library, \(model.targets.count) objects"
        case .machO: return model.targets.first.map { "\($0.label) \($0.image.header.fileTypeDescription)" } ?? ""
        }
    }

    private var targetSelection: Binding<Int?> {
        Binding(get: { model.currentTargetID }, set: { if let id = $0 { model.selectTarget(id) } })
    }
}

/// An exported node, written as JSON or plain text depending on the format chosen in the save panel.
struct ExportFile: FileDocument {
    static let readableContentTypes: [UTType] = []
    static let writableContentTypes: [UTType] = [.json, .plainText]

    let node: ExportNode

    init(node: ExportNode) { self.node = node }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        let data = configuration.contentType.conforms(to: .json)
            ? try ExportFormat.json(node)
            : Data(ExportFormat.text(node).utf8)
        return FileWrapper(regularFileWithContents: data)
    }
}
