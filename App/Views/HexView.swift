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
    /// Coloured runs of bytes, sorted by offset.
    var spans: [HexSpan] = []
    /// Called with the offset of a clicked byte.
    var onClick: (Int) -> Void = { _ in }
    /// Called with a description of the byte under the pointer, or nil when it leaves.
    var onHover: (String?) -> Void = { _ in }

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
        if readerChanged {
            hex.reader = reader
            hex.spans = spans
        }
        hex.onClick = onClick
        hex.onHover = onHover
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

    var spans: [HexSpan] = [] { didSet { needsDisplay = true } }
    var onClick: (Int) -> Void = { _ in }
    var onHover: (String?) -> Void = { _ in }
    private var lastHover: String?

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

            drawSpans(row: row, start: start, count: count, y: y)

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

    // MARK: Colours

    /// Index of the first span that may overlap `offset`.
    private func firstSpan(atOrBefore offset: Int) -> Int {
        var low = 0, high = spans.count
        while low < high {
            let mid = (low + high) / 2
            if spans[mid].range.lowerBound <= offset { low = mid + 1 } else { high = mid }
        }
        var i = max(0, low - 1)
        // Step back over spans that started earlier but still reach this offset (overlaps).
        while i > 0, spans[i - 1].range.upperBound > offset, low - i < 8 { i -= 1 }
        return i
    }

    func span(at offset: Int) -> HexSpan? {
        guard !spans.isEmpty else { return nil }
        var i = firstSpan(atOrBefore: offset)
        var best: HexSpan?
        while i < spans.count, spans[i].range.lowerBound <= offset {
            if spans[i].range.contains(offset), best.map({ spans[i].range.count < $0.range.count }) ?? true { best = spans[i] }
            i += 1
        }
        return best
    }

    private func drawSpans(row: Int, start: Int, count: Int, y: CGFloat) {
        guard !spans.isEmpty else { return }
        let dark = effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let end = start + count
        var i = firstSpan(atOrBefore: start)
        while i < spans.count, spans[i].range.lowerBound < end {
            let span = spans[i]
            i += 1
            guard span.range.upperBound > start else { continue }
            let from = max(span.range.lowerBound, start) - start
            let to = min(span.range.upperBound, end) - start
            let color = Theme.byteColor(span.category)
            let alpha: CGFloat = span.category == .padding ? (dark ? 0.10 : 0.07) : (dark ? 0.30 : 0.18)
            color.withAlphaComponent(alpha).setFill()
            let left = hexColumn + (CGFloat(from * 3 + (from >= 8 ? 1 : 0)) - 0.5) * charWidth
            let right = hexColumn + (CGFloat((to - 1) * 3 + 2 + (to - 1 >= 8 ? 1 : 0)) + 0.5) * charWidth
            NSRect(x: left, y: y, width: right - left, height: lineHeight).fill()
            NSRect(x: asciiColumn + CGFloat(from) * charWidth, y: y, width: CGFloat(to - from) * charWidth, height: lineHeight).fill()
            // A bar marks where each structure starts.
            if span.range.lowerBound >= start, span.category != .padding {
                color.withAlphaComponent(0.9).setFill()
                NSRect(x: left, y: y, width: 2, height: lineHeight).fill()
            }
        }
    }

    // MARK: Mouse

    /// The offset of the byte under a point in the hex or text column.
    private func offset(at point: NSPoint) -> Int? {
        guard let reader else { return nil }
        let row = Int(floor((point.y - inset.height) / lineHeight))
        guard row >= 0, row < rowCount else { return nil }
        let index: Int
        if point.x >= hexColumn - charWidth / 2, point.x < asciiColumn - charWidth {
            let c = max(0, Int(floor((point.x - hexColumn + charWidth / 2) / charWidth)))
            index = c < 24 ? c / 3 : (c == 24 ? 7 : (c - 1) / 3)
        } else if point.x >= asciiColumn, point.x < asciiColumn + CGFloat(bytesPerRow) * charWidth {
            index = Int((point.x - asciiColumn) / charWidth)
        } else {
            return nil
        }
        let offset = row * bytesPerRow + min(max(index, 0), bytesPerRow - 1)
        return offset < reader.count ? offset : nil
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        if let offset = offset(at: convert(event.locationInWindow, from: nil)) { onClick(offset) }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    override func mouseMoved(with event: NSEvent) {
        let text = offset(at: convert(event.locationInWindow, from: nil)).map { o in
            "\(Fmt.hex(o)): \(span(at: o)?.name ?? "")"
        }
        guard text != lastHover else { return }
        lastHover = text
        onHover(text)
    }

    override func mouseExited(with event: NSEvent) {
        lastHover = nil
        onHover(nil)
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
