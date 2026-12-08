import AppKit
import MachOParser
import Observation
import SwiftUI

/// State for one open document window: the parsed file, the sidebar tree, the selection,
/// the filtered and sorted table rows, and the inspector.
@Observable
@MainActor
final class DocumentModel {
    enum LoadState {
        case loading
        case failed(FriendlyError)
        case loaded
    }

    enum ExportScope { case selection, summary, rows(Set<Row.ID>) }

    struct ExportRequest: Identifiable {
        let id = UUID()
        let node: ExportNode
        let filename: String
    }

    let url: URL?
    private(set) var state: LoadState = .loading
    private(set) var file: BinaryFile?
    private(set) var targets: [Target] = []
    private(set) var tree: SidebarNode?
    private var nodes: [String: SidebarNode] = [:]
    private(set) var analyses: [Int: Analysis] = [:]
    private var analysisTasks: [Int: Task<Void, Never>] = [:]

    // Selection
    var selectedNodeID: String? {
        didSet {
            guard selectedNodeID != oldValue else { return }
            selectedRowIDs = []
            refreshContent()
            persist()
        }
    }
    var selectedRowIDs: Set<Row.ID> = [] {
        didSet { refreshInspector() }
    }
    var expandedNodeIDs: Set<String> = [] {
        didSet { if expandedNodeIDs != oldValue { persist() } }
    }

    // Content
    private(set) var content: NodeContent = .loading("Opening…")
    private(set) var visibleRows: [Row] = []
    private(set) var isFiltering = false
    var searchText = "" { didSet { if searchText != oldValue { scheduleFilter(debounce: true) } } }
    var sortOrder: [RowComparator] = [] { didSet { if sortOrder != oldValue { scheduleFilter(debounce: false) } } }
    var demangle = true {
        didSet {
            guard demangle != oldValue else { return }
            sortOrder = sortOrder.map { var c = $0; c.demangle = demangle; return c }
        }
    }
    private var filterTask: Task<Void, Never>?

    // Inspector
    private(set) var inspector: InspectorContent?
    /// Incremented to ask the hex view to scroll to the highlighted range.
    private(set) var hexScrollRequest = 0
    var isInspectorVisible = true

    var exportRequest: ExportRequest?

    // Per-document persistence
    private var restoring = false
    private var columnCustomizations: [String: TableColumnCustomization<Row>] = [:]

    init(url: URL?) {
        self.url = url
    }

    var displayName: String { url?.lastPathComponent ?? "Untitled" }

    var selectedNode: SidebarNode? { selectedNodeID.flatMap { nodes[$0] } }

    func node(_ id: String) -> SidebarNode? { nodes[id] }

    var currentTargetID: Int? { selectedNode?.kind.targetID ?? (targets.count == 1 ? 0 : nil) }

    var tableSpec: TableSpec? {
        if case let .table(spec, _) = content { return spec }
        return nil
    }

    private var builder: ContentBuilder? {
        file.map { ContentBuilder(file: $0, targets: targets, analyses: analyses) }
    }

    // MARK: - Loading

    func load() async {
        guard case .loading = state, file == nil else { return }
        guard let url else {
            state = .failed(FriendlyError(title: "The file couldn't be opened", message: "It has no location on disk."))
            return
        }
        do {
            let result = try await Task.detached(priority: .userInitiated) { () throws -> (BinaryFile, [Target]) in
                let file = try BinaryFile(contentsOf: url)
                return (file, Target.make(from: file))
            }.value
            let (file, targets) = result
            if targets.isEmpty, let failure = file.slices.compactMap({ slice -> MachOError? in
                if case let .failed(e) = slice.content { return e } else { return nil }
            }).first {
                throw failure
            }
            guard !targets.isEmpty else {
                throw FriendlyError(title: "There's nothing to inspect", message: "This archive doesn't contain any Mach-O object files.")
            }
            self.file = file
            self.targets = targets
            let tree = TreeBuilder.tree(for: file, targets: targets, name: displayName)
            self.tree = tree
            nodes = TreeBuilder.index(tree)
            state = .loaded
            restore()
            if let t = currentTargetID ?? defaultTargetID { startAnalysis(t) }
        } catch {
            state = .failed(FriendlyError(error))
        }
    }

    /// The host architecture's slice, so an Apple silicon Mac starts on arm64.
    private var defaultTargetID: Int? {
        let host = CPU.hostName
        return (targets.first { $0.label == host } ?? targets.first { $0.label.hasPrefix(host) } ?? targets.first)?.id
    }

    private func startAnalysis(_ t: Int) {
        guard analyses[t] == nil, analysisTasks[t] == nil, targets.indices.contains(t) else { return }
        let image = targets[t].image
        analysisTasks[t] = Task {
            let result = try? await Task.detached(priority: .userInitiated) { try await Analysis.compute(for: image) }.value
            analysisTasks[t] = nil
            guard let result else { return }
            analyses[t] = result
            if selectedNode?.kind.targetID == t { refreshContent(keepSelection: true) }
        }
    }

    // MARK: - Content

    private func refreshContent(keepSelection: Bool = false) {
        guard let node = selectedNode, let builder else {
            content = .message(title: "No Selection", systemImage: "sidebar.left", description: "Select an item in the sidebar.")
            visibleRows = []
            refreshInspector()
            return
        }
        if let t = node.kind.targetID { startAnalysis(t) }
        content = builder.content(for: node)
        if !keepSelection { selectedRowIDs = [] }
        scheduleFilter(debounce: false)
        refreshInspector()
    }

    /// Filters and sorts the current rows off the main thread; 100k+ symbols stay responsive.
    private func scheduleFilter(debounce: Bool) {
        filterTask?.cancel()
        guard case let .table(_, rows) = content else {
            visibleRows = []
            return
        }
        let query = searchText.trimmingCharacters(in: .whitespaces)
        let order = sortOrder
        if query.isEmpty && order.isEmpty {
            visibleRows = rows
            isFiltering = false
            return
        }
        if rows.count < 2_000 {
            visibleRows = Self.filter(rows, query: query, order: order)
            return
        }
        isFiltering = true
        filterTask = Task {
            if debounce { try? await Task.sleep(for: .milliseconds(150)) }
            guard !Task.isCancelled else { return }
            let result = await Task.detached(priority: .userInitiated) { Self.filter(rows, query: query, order: order) }.value
            guard !Task.isCancelled else { return }
            visibleRows = result
            isFiltering = false
        }
    }

    nonisolated static func filter(_ rows: [Row], query: String, order: [RowComparator]) -> [Row] {
        var result = query.isEmpty ? rows : rows.filter { $0.matches(query) }
        if !order.isEmpty { result.sort(using: order) }
        return result
    }

    // MARK: - Inspector

    private func refreshInspector() {
        guard let node = selectedNode, let builder else {
            inspector = nil
            return
        }
        let row = selectedRowIDs.count == 1 ? currentRows.first { $0.id == selectedRowIDs.first } : nil
        inspector = builder.inspector(node: node, row: row)
    }

    private var currentRows: [Row] {
        if case let .table(_, rows) = content { return rows }
        return []
    }

    func rows(for ids: Set<Row.ID>) -> [Row] {
        currentRows.filter { ids.contains($0.id) }
    }

    func reader(for targetID: Int?) -> ByteReader? {
        targetID.flatMap { targets.indices.contains($0) ? targets[$0].image.reader : nil }
    }

    func showSelectionInHexView() {
        isInspectorVisible = true
        hexScrollRequest += 1
    }

    func showInHexView(rows ids: Set<Row.ID>) {
        if ids.count == 1 { selectedRowIDs = ids }
        showSelectionInHexView()
    }

    // MARK: - Navigation

    func selectTarget(_ id: Int) {
        let nodeID = targets.count > 1 ? "t\(id)" : "file"
        expandedNodeIDs.insert("file")
        expandedNodeIDs.insert(nodeID)
        selectedNodeID = nodeID
    }

    func select(nodeID: String) {
        // Reveal the node by expanding its ancestors.
        var path = nodeID
        while let slash = path.lastIndex(of: "/") {
            path = String(path[..<slash])
            expandedNodeIDs.insert(path)
        }
        if let range = nodeID.range(of: #"^t\d+"#, options: .regularExpression) { expandedNodeIDs.insert(String(nodeID[range])) }
        expandedNodeIDs.insert("file")
        selectedNodeID = nodeID
    }

    // MARK: - Copy

    func copyText(for ids: Set<Row.ID>, column: Column = .name) -> String? {
        let rows = rows(for: ids)
        guard !rows.isEmpty else { return nil }
        let isFieldTable = tableSpec?.columns == [.name, .detail]
        let lines: [String] = rows.compactMap { row in
            switch column {
            case .address: row.address.map { Fmt.hex($0, width: 16) }
            default: isFieldTable ? row.detail : row.displayName(demangle: demangle)
            }
        }
        return lines.isEmpty ? nil : lines.joined(separator: "\n")
    }

    static func copyToPasteboard(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }

    // MARK: - Export

    func requestExport(_ scope: ExportScope) {
        guard let builder, let file else { return }
        let base = (displayName as NSString).deletingPathExtension
        switch scope {
        case .summary:
            exportRequest = ExportRequest(node: summaryExport(builder, file), filename: "\(base) Summary")
        case .selection:
            guard let node = selectedNode else { return }
            exportRequest = ExportRequest(node: nodeExport(node, builder: builder, rows: nil), filename: "\(base) \(node.title)")
        case let .rows(ids):
            guard let node = selectedNode else { return }
            exportRequest = ExportRequest(node: nodeExport(node, builder: builder, rows: ids), filename: "\(base) \(node.title)")
        }
    }

    private func nodeExport(_ node: SidebarNode, builder: ContentBuilder, rows ids: Set<Row.ID>?) -> ExportNode {
        let inspector = builder.inspector(node: node)
        var fields = Dictionary(inspector.sections.flatMap(\.fields).map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
        var rows: [ExportRow]?
        if case let .table(spec, all) = builder.content(for: node) {
            let chosen = ids.map { set in all.filter { set.contains($0.id) } } ?? all
            if spec.columns == [.name, .detail] {
                for row in chosen { fields[row.name] = row.detail }
            } else {
                rows = chosen.map { ExportRow($0, spec: spec) }
            }
        }
        return ExportNode(title: node.title, fields: fields.isEmpty ? nil : fields, rows: rows)
    }

    private func summaryExport(_ builder: ContentBuilder, _ file: BinaryFile) -> ExportNode {
        var root = ExportNode(title: displayName, fields: [
            "Path": file.path, "Size": "\(file.size)", "Format": file.formatDescription,
        ])
        root.children = targets.map { target in
            var node = ExportNode(title: target.label)
            node.fields = Dictionary(builder.overview(target).flatMap(\.fields).map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })
            let image = target.image
            node.children = [
                ExportNode(title: "Header", fields: Dictionary(image.header.fields.map { ($0.key, $0.value) }, uniquingKeysWith: { a, _ in a })),
                ExportNode(title: "Load Commands", rows: image.loadCommands.map {
                    var row = ExportRow(Row(id: $0.index, name: $0.name, offset: $0.offset, size: UInt64($0.size), detail: $0.summary),
                                        spec: TableSpec(id: ""))
                    row.type = nil
                    return row
                }),
                ExportNode(title: "Sections", rows: image.sections.map { ExportRow(builder.sectionRow($0, image), spec: TableSpec(id: "")) }),
                ExportNode(title: "Linked Libraries", rows: image.linkedLibraries.map {
                    ExportRow(Row(id: $0.commandIndex, name: $0.path, type: $0.kind, detail: $0.currentVersion.description), spec: TableSpec(id: ""))
                }),
            ]
            return node
        }
        return root
    }

    // MARK: - Column customization

    func columnCustomization(for spec: TableSpec) -> Binding<TableColumnCustomization<Row>> {
        Binding(
            get: { self.columnCustomizations[spec.id] ?? TableColumnCustomization() },
            set: {
                self.columnCustomizations[spec.id] = $0
                self.persist()
            })
    }

    // MARK: - Persistence (per document)

    private var stateKey: String? { url.map { "DocumentState:" + $0.standardizedFileURL.path } }

    private struct SavedState: Codable {
        var expanded: [String]
        var selection: String?
        var columns: [String: Data]
    }

    private func restore() {
        restoring = true
        defer { restoring = false }
        if let key = stateKey, let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode(SavedState.self, from: data) {
            expandedNodeIDs = Set(saved.expanded.filter { nodes[$0] != nil })
            for (id, data) in saved.columns {
                columnCustomizations[id] = try? JSONDecoder().decode(TableColumnCustomization<Row>.self, from: data)
            }
            if let selection = saved.selection, nodes[selection] != nil {
                selectedNodeID = selection
                return
            }
        } else {
            expandedNodeIDs = ["file"]
            if let t = defaultTargetID, targets.count > 1 { expandedNodeIDs.insert("t\(t)") }
        }
        if let t = defaultTargetID, targets.count > 1 {
            selectedNodeID = "t\(t)"
        } else {
            selectedNodeID = "file"
        }
    }

    private func persist() {
        guard !restoring, case .loaded = state, let key = stateKey else { return }
        let columns = columnCustomizations.compactMapValues { try? JSONEncoder().encode($0) }
        let saved = SavedState(expanded: expandedNodeIDs.sorted(), selection: selectedNodeID, columns: columns)
        if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: key) }
    }

    /// Name used to autosave the window frame and split-view column widths for this document.
    var autosaveName: String? {
        url.map { "BinaryInspector:" + $0.standardizedFileURL.path }
    }
}
