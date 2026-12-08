import AppKit
import SwiftUI

/// Gives each document window an autosave name derived from the file's path, so AppKit
/// remembers the window frame and the split-view column widths separately for every document.
struct WindowConfigurator: NSViewRepresentable {
    let autosaveName: String?

    func makeNSView(context: Context) -> NSView {
        let view = ConfiguringView()
        view.autosaveName = autosaveName
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard let view = view as? ConfiguringView, view.autosaveName != autosaveName else { return }
        view.autosaveName = autosaveName
        view.configure()
    }

    final class ConfiguringView: NSView {
        var autosaveName: String?
        private var configuredWindow: NSWindow?
        private var configuredSplitView: NSSplitView?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configure()
            // The split view is created after this view joins the window; look again shortly.
            DispatchQueue.main.async { [weak self] in self?.configure() }
        }

        func configure() {
            guard let window, let autosaveName else { return }
            if configuredWindow !== window {
                configuredWindow = window
                window.setFrameAutosaveName(autosaveName)
            }
            if configuredSplitView == nil, let split = window.contentView.flatMap(Self.firstSplitView) {
                configuredSplitView = split
                split.autosaveName = autosaveName + ":columns"
            }
        }

        private static func firstSplitView(in view: NSView) -> NSSplitView? {
            if let split = view as? NSSplitView, split.isVertical { return split }
            for subview in view.subviews {
                if let found = firstSplitView(in: subview) { return found }
            }
            return nil
        }
    }
}

/// Moves keyboard focus to the window's toolbar search field (⌘F).
enum SearchFieldFocus {
    @MainActor static func focus() {
        guard let window = NSApp.keyWindow ?? NSApp.mainWindow else { return }
        if let item = window.toolbar?.items.compactMap({ $0 as? NSSearchToolbarItem }).first {
            item.beginSearchInteraction()
            return
        }
        let roots = [window.contentView?.superview, window.toolbar.flatMap { _ in window.contentView?.superview?.superview }].compactMap { $0 }
        for root in roots {
            if let field = findSearchField(in: root) {
                window.makeFirstResponder(field)
                return
            }
        }
    }

    @MainActor private static func findSearchField(in view: NSView) -> NSSearchField? {
        if let field = view as? NSSearchField { return field }
        for subview in view.subviews {
            if let found = findSearchField(in: subview) { return found }
        }
        return nil
    }
}
