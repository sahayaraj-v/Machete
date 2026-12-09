import SwiftUI

/// The structure tree. Arrow keys move and expand/collapse; expansion is remembered per document.
struct SidebarView: View {
    @Bindable var model: DocumentModel

    var body: some View {
        ScrollViewReader { proxy in
            list
                .onChange(of: model.sidebarScrollRequest) {
                    // Wait a turn so newly expanded rows exist before scrolling to one.
                    guard let id = model.selectedNodeID else { return }
                    Task { @MainActor in
                        await Task.yield()
                        withAnimation { proxy.scrollTo(id, anchor: .center) }
                    }
                }
        }
    }

    private var list: some View {
        List(selection: $model.selectedNodeID) {
            if let tree = model.tree {
                NodeRow(node: tree, model: model)
            }
        }
        .listStyle(.sidebar)
        .contextMenu(forSelectionType: String.self) { ids in
            if let id = ids.first, let node = model.node(id)?.title {
                Button("Copy Value") { DocumentModel.copyToPasteboard(node) }
                Divider()
                Button("Export…") {
                    model.selectedNodeID = id
                    model.requestExport(.selection)
                }
            }
        }
        .onCopyCommand {
            guard let title = model.selectedNode?.title else { return [] }
            return [NSItemProvider(object: title as NSString)]
        }
    }
}

private struct NodeRow: View {
    let node: SidebarNode
    @Bindable var model: DocumentModel

    var body: some View {
        if node.isExpandable {
            DisclosureGroup(isExpanded: expanded) {
                // Lazy children are built only once the node is open.
                if model.expandedNodeIDs.contains(node.id) {
                    ForEach(model.children(of: node)) { child in
                        NodeRow(node: child, model: model)
                    }
                }
            } label: {
                NodeLabel(node: node)
            }
            .tag(node.id)
            .id(node.id)
        } else {
            NodeLabel(node: node)
                .tag(node.id)
                .id(node.id)
        }
    }

    private var expanded: Binding<Bool> {
        Binding(
            get: { model.expandedNodeIDs.contains(node.id) },
            set: { isExpanded in
                if isExpanded { model.expandedNodeIDs.insert(node.id) } else { model.expandedNodeIDs.remove(node.id) }
            })
    }
}

private struct NodeLabel: View {
    let node: SidebarNode

    var body: some View {
        Label {
            HStack(spacing: 6) {
                Text(node.title)
                    .lineLimit(1)
                    .layoutPriority(1)
                if let subtitle = node.subtitle, Int(subtitle) == nil {
                    Text(subtitle)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
        } icon: {
            Image(systemName: node.systemImage)
                .foregroundStyle(Theme.tint(for: node.kind, systemImage: node.systemImage))
        }
        .badge(node.subtitle.flatMap { Int($0) } ?? 0)
        .help(node.accessibilityLabel)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(node.accessibilityLabel)
    }
}

