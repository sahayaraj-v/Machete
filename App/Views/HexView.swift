import AppKit
import MachOParser
import SwiftUI

/// A hex dump of a whole image with one byte range highlighted.
///
/// Implemented in AppKit: the document view draws only the rows in its visible rect, so images of
/// hundreds of megabytes scroll smoothly without building any per-row views or strings up front.
struct HexView: NSViewRepresentable {
    let reader: ByteReader
    /// Identifies the image (Data equality would compare every byte of the file).
    let identity: Int
    let highlight: Range<Int>?
    /// Changes when the user asks to show the selection ("Show in Hex View").
    let scrollRequest: Int

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor
        let hex = HexDocumentView()
        scrollView.documentView = hex
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let hex = scrollView.documentView as? HexDocumentView else { return }
        let readerChanged = context.coordinator.identity != identity || hex.reader == nil
        context.coordinator.identity = identity
        let highlightChanged = hex.highlight != highlight
        if readerChanged { hex.reader = reader }
        if highlightChanged || readerChanged { hex.highlight = highlight }
        hex.updateSize(minimumWidth: scrollView.contentSize.width)
        if highlightChanged || readerChanged || context.coordinator.lastScrollRequest != scrollRequest {
            context.coordinator.lastScrollRequest = scrollRequest
            hex.scrollToHighlight()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator {
        var lastScrollRequest = 0
        var identity: Int?
    }
}

final class HexDocumentView: NSView {
    var reader: ByteReader? {
        didSet {
            updateSize(minimumWidth: enclosingScrollView?.contentSize.width ?? 0)
            needsDisplay = true
        }
    }

    var highlight: Range<Int>? {
        didSet {
            needsDisplay = true
            updateAccessibility()
        }
    }

    private let bytesPerRow = 16
    private let inset = NSSize(width: 10, height: 6)
    private var font = NSFont.monospacedSystemFont(ofSize: NSFont.systemFontSize(for: .small), weight: .regular)
    private var lineHeight: CGFloat = 16
    private var charWidth: CGFloat = 7
    private var offsetDigits = 8

    override init(frame: NSRect) {
        super.init(frame: frame)
        updateMetrics()
        setAccessibilityElement(true)
        setAccessibilityRole(.textArea)
        setAccessibilityLabel("Hex view")
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    private func updateMetrics() {
        lineHeight = ceil(font.ascender - font.descender + font.leading) + 2
        charWidth = ("0" as NSString).size(withAttributes: [.font: font]).width
    }

    private var rowCount: Int { ((reader?.count ?? 0) + bytesPerRow - 1) / bytesPerRow }

    /// Columns: offset, two spaces, 16 × "xx " with an extra space in the middle, a space, 16 ASCII characters.
    private var hexColumn: CGFloat { inset.width + CGFloat(offsetDigits + 2) * charWidth }
    private var asciiColumn: CGFloat { hexColumn + CGFloat(bytesPerRow * 3 + 2) * charWidth }
    private var contentWidth: CGFloat { asciiColumn + CGFloat(bytesPerRow) * charWidth + inset.width }

    func updateSize(minimumWidth: CGFloat) {
        offsetDigits = max(8, String(reader?.count ?? 0, radix: 16).count)
        let height = CGFloat(rowCount) * lineHeight + inset.height * 2
        let size = NSSize(width: max(contentWidth, minimumWidth), height: max(height, enclosingScrollView?.contentSize.height ?? 0))
        if frame.size != size { setFrameSize(size) }
    }

    func scrollToHighlight() {
        guard let highlight, !highlight.isEmpty else { return }
        let row = highlight.lowerBound / bytesPerRow
        let y = inset.height + CGFloat(row) * lineHeight
        let visible = visibleRect
        let target = NSRect(x: 0, y: y, width: 1, height: lineHeight)
        guard !visible.contains(target) || visible.isEmpty else { return }
        // Put the first highlighted row about a third of the way down.
        let origin = NSPoint(x: 0, y: max(0, y - visible.height / 3))
        scroll(origin)
        enclosingScrollView?.reflectScrolledClipView(enclosingScrollView!.contentView)
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.textBackgroundColor.setFill()
        dirtyRect.fill()
        guard let reader, reader.count > 0 else { return }

        let firstRow = max(0, Int((dirtyRect.minY - inset.height) / lineHeight))
        let lastRow = min(rowCount - 1, Int((dirtyRect.maxY - inset.height) / lineHeight) + 1)
        guard firstRow <= lastRow else { return }

        let highContrast = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
        let highlightColor = NSColor.selectedTextBackgroundColor
        // Zero bytes fade back and printable text stands out, so strings and structure are easy to spot.
        let strong = NSColor.labelColor
        let weak = highContrast ? NSColor.labelColor : NSColor.secondaryLabelColor
        let faint = highContrast ? NSColor.secondaryLabelColor : NSColor.tertiaryLabelColor
        let selected = NSColor.selectedTextColor
        let offsetAttributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: weak]

        // Hairlines between the offset, hex and text columns.
        NSColor.separatorColor.setFill()
        for x in [hexColumn - charWidth, asciiColumn - charWidth] {
            NSRect(x: floor(x), y: dirtyRect.minY, width: 1, height: dirtyRect.height).fill()
        }

        for row in firstRow...lastRow {
            let start = row * bytesPerRow
            let count = min(bytesPerRow, reader.count - start)
            guard count > 0, let bytes = try? reader.data(start, count) else { continue }
            let y = inset.height + CGFloat(row) * lineHeight

            // Highlight first, so text draws on top.
            if let highlight, highlight.overlaps(start..<(start + count)) {
                let from = max(highlight.lowerBound, start) - start
                let to = min(highlight.upperBound, start + count) - start
                highlightColor.setFill()
                let hexStart = hexColumn + CGFloat(from * 3 + (from >= 8 ? 1 : 0)) * charWidth
                let hexEnd = hexColumn + CGFloat(to * 3 + (to > 8 ? 1 : 0) - 1) * charWidth
                // Round only the ends of the highlight, so consecutive rows join into one block.
                let first = highlight.lowerBound >= start, last = highlight.upperBound <= start + count
                Self.fill(NSRect(x: hexStart - 3, y: y, width: hexEnd - hexStart + 6, height: lineHeight), roundTop: first, roundBottom: last)
                Self.fill(NSRect(x: asciiColumn + CGFloat(from) * charWidth - 1, y: y, width: CGFloat(to - from) * charWidth + 2, height: lineHeight),
                          roundTop: first, roundBottom: last)
            }

            let offset = String(start, radix: 16)
            let offsetText = String(repeating: "0", count: max(0, offsetDigits - offset.count)) + offset
            (offsetText as NSString).draw(at: NSPoint(x: inset.width, y: y + 1), withAttributes: offsetAttributes)

            let hex = NSMutableAttributedString()
            let ascii = NSMutableAttributedString()
            for (i, byte) in bytes.enumerated() {
                let isHighlighted = highlight?.contains(start + i) ?? false
                let isPrintable = (0x20..<0x7f).contains(byte)
                let color = isHighlighted ? selected : (byte == 0 ? faint : (isPrintable ? strong : weak))
                hex.append(NSAttributedString(string: Self.hexPairs[Int(byte)] + (i == 7 ? "  " : " "),
                                              attributes: [.font: font, .foregroundColor: color]))
                ascii.append(NSAttributedString(string: isPrintable ? String(UnicodeScalar(byte)) : "·",
                                                attributes: [.font: font, .foregroundColor: isHighlighted ? selected : (isPrintable ? strong : faint)]))
            }
            hex.draw(at: NSPoint(x: hexColumn, y: y + 1))
            ascii.draw(at: NSPoint(x: asciiColumn, y: y + 1))
        }
    }

    private static func fill(_ rect: NSRect, roundTop: Bool, roundBottom: Bool) {
        let radius: CGFloat = 3
        guard roundTop || roundBottom else { rect.fill(); return }
        let path = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        // Square off the corners that continue into the next or previous row.
        if !roundTop { path.append(NSBezierPath(rect: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: radius))) }
        if !roundBottom { path.append(NSBezierPath(rect: NSRect(x: rect.minX, y: rect.maxY - radius, width: rect.width, height: radius))) }
        path.windingRule = .nonZero
        path.fill()
    }

    private static let hexPairs: [String] = (0...255).map { String(format: "%02x", $0) }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    // MARK: Copy

    @objc func copy(_ sender: Any?) {
        guard let reader, let highlight, !highlight.isEmpty,
              let bytes = try? reader.data(highlight.lowerBound, min(highlight.count, 1 << 20)) else { return }
        let text = bytes.map { Self.hexPairs[Int($0)] }.joined(separator: " ")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    // MARK: Accessibility

    private func updateAccessibility() {
        guard let reader, let highlight, !highlight.isEmpty else {
            setAccessibilityValue("No bytes selected")
            return
        }
        let preview = (try? reader.data(highlight.lowerBound, min(highlight.count, 32)))
            .map { $0.map { Self.hexPairs[Int($0)] }.joined(separator: " ") } ?? ""
        setAccessibilityValue("Selected \(highlight.count) bytes at offset \(Fmt.hex(highlight.lowerBound)): \(preview)\(highlight.count > 32 ? "…" : "")")
    }
}
