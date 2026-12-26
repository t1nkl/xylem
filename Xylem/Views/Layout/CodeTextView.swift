//
//  CodeTextView.swift
//  Xylem
//
//  Read-only code for the drawer: the Files preview and the Changes diff.
//  A native NSTextView, so text selects like in an editor - drag across
//  lines, double-click a word, ⌘A, ⌘C (SwiftUI text rows select only
//  inside one line). Line numbers, the
//  diff's +/- and the green / red line backgrounds are drawn beside the
//  text, not in it, so they are never selected or copied. Hunk headers
//  and notes are shown but left out of a copy: a copy is just the code.
//

import AppKit
import SwiftUI

/// One displayed line.
nonisolated struct CodeTextLine: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case plain, added, removed, hunk, note }

    var text: String
    /// Syntax colours; nil = plain (until they arrive).
    var runs: [SyntaxRun]?
    var kind: Kind = .plain
    /// One label per gutter column (line numbers, the +/- marker).
    var gutter: [String] = []

    /// Hunk headers and notes are not code: never copied.
    var isCopied: Bool { kind != .hunk && kind != .note }
}

/// A gutter column: its width and how its labels look.
struct CodeGutterColumn: Equatable {
    var width: CGFloat
    var alignment: NSTextAlignment = .right
    /// Labels coloured by the line's kind (the diff marker), else muted.
    var colouredByKind = false
}

/// Comments on lines (the diff; the Files preview has none): a "+" in a
/// leading gutter column on hover, and views shown under lines.
struct CodeLineComments {
    /// Lines that take a comment, by index (hunk headers and notes don't).
    var commentable: [Bool]
    /// The "+" of a line was clicked.
    var onAdd: (Int) -> Void
    /// What shows under a line (its comments, the editor), by line index.
    var blocks: [Int: AnyView]
}

struct CodeTextView: NSViewRepresentable {
    let lines: [CodeTextLine]
    let columns: [CodeGutterColumn]
    var comments: CodeLineComments? = nil

    static let lineHeight: CGFloat = 18
    static let fontSize: CGFloat = 12

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder

        let view = CodeNSTextView(usingTextLayoutManager: false)
        view.isEditable = false
        view.isSelectable = true
        view.isRichText = false
        view.drawsBackground = false
        view.usesFindBar = true
        view.isHorizontallyResizable = true
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.lineFragmentPadding = 0
        // Showing the end of a 1 MB file doesn't lay out everything above it.
        view.layoutManager?.allowsNonContiguousLayout = true
        view.selectedTextAttributes = [.backgroundColor: NSColor.selectedTextBackgroundColor]
        scroll.documentView = view
        view.show(lines, columns: columns, commenting: comments != nil)
        view.setComments(comments)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? CodeNSTextView else { return }
        view.show(lines, columns: columns, commenting: comments != nil)
        view.setComments(comments)
    }
}

/// The text view behind `CodeTextView`. Internal (not private) so tests
/// can build and draw it.
final class CodeNSTextView: NSTextView {
    private(set) var lines: [CodeTextLine] = []
    private var columns: [CodeGutterColumn] = []
    /// UTF-16 offset where each line starts in the text storage.
    private var lineStarts: [Int] = []

    private static let gap: CGFloat = 10
    /// The leading column the comment "+" shows in (only with commenting).
    static let commentColumnWidth: CGFloat = 22
    private var commenting = false
    private var leadingWidth: CGFloat { commenting ? Self.commentColumnWidth : 0 }
    private var gutterWidth: CGFloat {
        leadingWidth + columns.reduce(0) { $0 + $1.width } + (columns.isEmpty ? 0 : Self.gap)
    }

    /// New text replaces the storage (selection resets); the same text with
    /// new colours only restyles it, so a selection survives the highlighter.
    func show(_ newLines: [CodeTextLine], columns newColumns: [CodeGutterColumn], commenting newCommenting: Bool = false) {
        let sameText = newLines.count == lines.count && zip(newLines, lines).allSatisfy { $0.text == $1.text && $0.kind == $1.kind }
        let columnsChanged = newColumns != columns || newCommenting != commenting
        if sameText && !columnsChanged && newLines == lines { return }
        lines = newLines
        columns = newColumns
        commenting = newCommenting
        textContainerInset = NSSize(width: gutterWidth, height: 6)
        // Attributes are rewritten below: the space under commented lines
        // is put back by `setComments`.
        spacedLines = [:]
        guard let storage = textStorage else { return }
        if sameText {
            storage.beginEditing()
            for (index, line) in lines.enumerated() {
                storage.setAttributes(Style.text, range: range(ofLine: index))
                apply(line, at: lineStarts[index], to: storage)
            }
            storage.endEditing()
        } else {
            var starts: [Int] = []
            starts.reserveCapacity(lines.count)
            let text = NSMutableString()
            for (index, line) in lines.enumerated() {
                starts.append(text.length)
                text.append(line.text)
                if index < lines.count - 1 { text.append("\n") }
            }
            // Every line then ends in a line break: the space under a line
            // is its paragraph's spacing, which TextKit leaves out after
            // the last paragraph.
            if commenting && !lines.isEmpty { text.append("\n") }
            lineStarts = starts
            storage.beginEditing()
            storage.setAttributedString(NSAttributedString(string: text as String, attributes: Style.text))
            for (index, line) in lines.enumerated() { apply(line, at: starts[index], to: storage) }
            storage.endEditing()
            setSelectedRange(NSRange(location: 0, length: 0))
        }
        needsDisplay = true
    }

    private func apply(_ line: CodeTextLine, at start: Int, to storage: NSTextStorage) {
        switch line.kind {
        case .hunk:
            storage.addAttribute(.foregroundColor, value: Style.hunk, range: NSRange(location: start, length: (line.text as NSString).length))
        case .note:
            storage.addAttribute(.foregroundColor, value: Style.muted, range: NSRange(location: start, length: (line.text as NSString).length))
        default:
            guard let runs = line.runs else { return }
            // Runs stay inside their line: a run list that doesn't match the
            // text (a clip that counted differently) must not colour the
            // next line.
            let end = start + (line.text as NSString).length
            var offset = start
            for run in runs where offset < end {
                let range = NSRange(location: offset, length: min((run.text as NSString).length, end - offset))
                offset += range.length
                storage.addAttribute(.foregroundColor, value: Style.syntax(run.scope), range: range)
                if run.scope == .comment { storage.addAttribute(.font, value: Self.italicFont, range: range) }
                if run.scope == .heading { storage.addAttribute(.font, value: Self.boldFont, range: range) }
            }
        }
    }

    // MARK: - Look

    private static let font = NSFont.monospacedSystemFont(ofSize: CodeTextView.fontSize, weight: .regular)
    private static let boldFont = NSFont.monospacedSystemFont(ofSize: CodeTextView.fontSize, weight: .semibold)
    private static let italicFont: NSFont = {
        let descriptor = font.fontDescriptor.withSymbolicTraits(.italic)
        return NSFont(descriptor: descriptor, size: CodeTextView.fontSize) ?? font
    }()

    /// Built once: every redraw draws each visible line's gutter, and
    /// `show` styles every line.
    private enum Style {
        static let text: [NSAttributedString.Key: Any] = {
            // Centre the 12 pt line in its 18 pt row like the SwiftUI rows did.
            let baseline = (CodeTextView.lineHeight - (font.ascender - font.descender)) / 2
            return [.font: font, .foregroundColor: primary, .paragraphStyle: paragraph(spacing: 0), .baselineOffset: baseline]
        }()
        /// Every line is one 18 pt row; `spacing` leaves room under it.
        static func paragraph(spacing: CGFloat) -> NSParagraphStyle {
            let paragraph = NSMutableParagraphStyle()
            paragraph.minimumLineHeight = CodeTextView.lineHeight
            paragraph.maximumLineHeight = CodeTextView.lineHeight
            paragraph.paragraphSpacing = spacing
            return paragraph
        }
        static let primary = NSColor(AppTheme.Colors.textPrimary)
        static let muted = NSColor(AppTheme.Colors.textMuted)
        static let hunk = NSColor(AppTheme.Colors.statusBlue)
        static let added = NSColor(AppTheme.Colors.statusGreen)
        static let removed = NSColor(AppTheme.Colors.statusRed)
        static let canvas = NSColor(AppTheme.Colors.terminalBackground)
        static let addedRow = added.withAlphaComponent(0.12)
        static let removedRow = removed.withAlphaComponent(0.13)
        static let hunkRow = hunk.withAlphaComponent(0.08)
        static let mutedLabel = text.merging([.foregroundColor: muted]) { $1 }
        static let addedLabel = text.merging([.foregroundColor: added]) { $1 }
        static let removedLabel = text.merging([.foregroundColor: removed]) { $1 }

        /// One NSColor per syntax scope, not one per coloured run.
        private static var syntaxColours: [SyntaxScope?: NSColor] = [:]
        static func syntax(_ scope: SyntaxScope?) -> NSColor {
            if let colour = syntaxColours[scope] { return colour }
            let colour = NSColor(SyntaxPalette.color(scope))
            syntaxColours[scope] = colour
            return colour
        }
    }

    private static func background(_ kind: CodeTextLine.Kind) -> NSColor? {
        switch kind {
        case .added: Style.addedRow
        case .removed: Style.removedRow
        case .hunk: Style.hunkRow
        default: nil
        }
    }

    // MARK: - Drawing: line backgrounds and the gutter

    override func drawBackground(in rect: NSRect) {
        Style.canvas.setFill()
        rect.fill()
        guard let layoutManager, let textContainer, !lines.isEmpty else { return }
        let origin = textContainerOrigin
        // Lines by height only: a redraw of just the gutter strip (scrolling
        // back to the left edge) lies left of the text container and would
        // find no line, erasing the numbers.
        let band = NSRect(x: 0, y: rect.minY - origin.y, width: textContainer.size.width, height: rect.height)
        let glyphs = layoutManager.glyphRange(forBoundingRect: band, in: textContainer)
        var drawn = Set<Int>()
        layoutManager.enumerateLineFragments(forGlyphRange: glyphs) { fragment, _, _, glyphRange, _ in
            let charIndex = layoutManager.characterIndexForGlyph(at: glyphRange.location)
            let line = self.lineIndex(containing: charIndex)
            guard drawn.insert(line).inserted else { return }
            let y = fragment.minY + origin.y
            let row = NSRect(x: 0, y: y, width: max(self.bounds.width, rect.maxX), height: CodeTextView.lineHeight)
            if let colour = Self.background(self.lines[line].kind) {
                colour.setFill()
                row.fill()
            }
            self.drawGutter(for: self.lines[line], in: row)
            if line == self.hoveredLine { self.drawAddButton(in: row) }
        }
        // An empty last line (no glyphs) still gets its background and gutter.
        // (With commenting the text always ends in a line break of its own,
        // which is not a row.)
        if !commenting, let last = lines.indices.last, !drawn.contains(last), layoutManager.extraLineFragmentRect.height > 0 {
            let y = layoutManager.extraLineFragmentRect.minY + origin.y
            let row = NSRect(x: 0, y: y, width: max(bounds.width, rect.maxX), height: CodeTextView.lineHeight)
            if let colour = Self.background(lines[last].kind) {
                colour.setFill()
                row.fill()
            }
            drawGutter(for: lines[last], in: row)
            if last == hoveredLine { drawAddButton(in: row) }
        }
    }

    private func drawGutter(for line: CodeTextLine, in row: NSRect) {
        var x: CGFloat = leadingWidth
        for (index, column) in columns.enumerated() {
            defer { x += column.width }
            guard index < line.gutter.count, !line.gutter[index].isEmpty else { continue }
            // The text's own attributes (line height, baseline), so the
            // label sits exactly on its line.
            let attributes = !column.colouredByKind ? Style.mutedLabel
                : line.kind == .added ? Style.addedLabel : Style.removedLabel
            let label = NSAttributedString(string: line.gutter[index], attributes: attributes)
            let width = ceil(label.size().width)
            let labelX: CGFloat = switch column.alignment {
            case .center: x + (column.width - width) / 2
            case .left: x
            default: x + column.width - width
            }
            label.draw(in: NSRect(x: labelX, y: row.minY, width: width + 1, height: CodeTextView.lineHeight))
        }
    }

    // MARK: - Comments: the "+" on hover and the views under lines

    private var commentable: [Bool] = []
    private var onAdd: ((Int) -> Void)?
    private var hoveredLine: Int?
    private var commentTracking: NSTrackingArea?
    private var blockViews: [Int: NSHostingView<CodeBlockHost>] = [:]
    /// Measured heights of the views under lines.
    private var blockHeights: [Int: CGFloat] = [:]
    /// The space each line has under it now (its paragraph spacing).
    private var spacedLines: [Int: CGFloat] = [:]
    private var scrollObservers: [NSObjectProtocol] = []

    private static let blockPadding: CGFloat = 4
    /// Until a view under a line has been measured.
    private static let estimatedBlockHeight: CGFloat = 40

    func setComments(_ comments: CodeLineComments?) {
        commentable = comments?.commentable ?? []
        let hadAdd = onAdd != nil
        onAdd = comments?.onAdd
        if hadAdd != (onAdd != nil) { updateTrackingAreas() }
        if let hoveredLine, !isCommentable(hoveredLine) { setHovered(nil) }

        let blocks = comments?.blocks ?? [:]
        for (line, host) in blockViews where blocks[line] == nil || !lines.indices.contains(line) {
            host.removeFromSuperview()
            blockViews[line] = nil
            blockHeights[line] = nil
        }
        for (line, content) in blocks where lines.indices.contains(line) {
            let root = CodeBlockHost(content: content) { [weak self] height in
                // After SwiftUI's layout pass, never inside it: the text
                // storage changes.
                DispatchQueue.main.async { self?.blockHeightChanged(line, to: height) }
            }
            if let host = blockViews[line] {
                host.rootView = root
            } else {
                let host = NSHostingView(rootView: root)
                host.sizingOptions = []
                addSubview(host)
                blockViews[line] = host
            }
        }
        applySpacing()
        positionBlocks()
        observeScrolling(!blockViews.isEmpty)
    }

    private func isCommentable(_ line: Int) -> Bool {
        onAdd != nil && commentable.indices.contains(line) && commentable[line]
    }

    private func blockHeightChanged(_ line: Int, to height: CGFloat) {
        guard blockViews[line] != nil, abs((blockHeights[line] ?? -1) - height) > 0.5 else { return }
        blockHeights[line] = height
        applySpacing()
        positionBlocks()
    }

    /// Gives each line with a view under it the space for that view.
    private func applySpacing() {
        guard let storage = textStorage, commenting else { return }
        var wanted: [Int: CGFloat] = [:]
        for line in blockViews.keys where lines.indices.contains(line) {
            wanted[line] = (blockHeights[line] ?? Self.estimatedBlockHeight) + Self.blockPadding * 2
        }
        guard wanted != spacedLines else { return }
        storage.beginEditing()
        for line in spacedLines.keys where wanted[line] == nil && lines.indices.contains(line) {
            storage.addAttribute(.paragraphStyle, value: Style.paragraph(spacing: 0), range: paragraphRange(ofLine: line))
        }
        for (line, space) in wanted where spacedLines[line] != space {
            storage.addAttribute(.paragraphStyle, value: Style.paragraph(spacing: space), range: paragraphRange(ofLine: line))
        }
        storage.endEditing()
        spacedLines = wanted
    }

    /// The line and its line break (every line has one while commenting).
    private func paragraphRange(ofLine index: Int) -> NSRange {
        let range = range(ofLine: index)
        let length = textStorage?.length ?? 0
        return NSRange(location: range.location, length: min(range.length + 1, length - range.location))
    }

    /// The views under lines: below their line, across the visible width
    /// (pinned while the code scrolls sideways).
    private func positionBlocks() {
        guard !blockViews.isEmpty else { return }
        let visible = visibleRect
        let x = visible.minX + gutterWidth
        let width = max(160, visible.width - gutterWidth - 12)
        for (line, host) in blockViews {
            guard let top = rowTop(ofLine: line) else { continue }
            let height = blockHeights[line] ?? Self.estimatedBlockHeight
            host.frame = NSRect(x: x, y: top + CodeTextView.lineHeight + Self.blockPadding, width: width, height: height)
        }
    }

    private func observeScrolling(_ on: Bool) {
        guard on == scrollObservers.isEmpty else { return }
        scrollObservers.forEach(NotificationCenter.default.removeObserver)
        scrollObservers = []
        guard on, let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        clip.postsFrameChangedNotifications = true
        for name in [NSView.boundsDidChangeNotification, NSView.frameDidChangeNotification] {
            scrollObservers.append(NotificationCenter.default.addObserver(forName: name, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.positionBlocks() }
            })
        }
    }

    /// Observed only while in a window: the observers go with the view.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScrolling(window != nil && !blockViews.isEmpty)
    }

    /// The top of a line's 18 pt row, in this view's coordinates.
    private func rowTop(ofLine index: Int) -> CGFloat? {
        guard let layoutManager, lines.indices.contains(index), index < lineStarts.count else { return nil }
        let length = textStorage?.length ?? 0
        guard lineStarts[index] < length else {
            let extra = layoutManager.extraLineFragmentRect
            return extra.height > 0 ? extra.minY + textContainerOrigin.y : nil
        }
        let glyph = layoutManager.glyphIndexForCharacter(at: lineStarts[index])
        return layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + textContainerOrigin.y
    }

    /// The line whose row (not the space under it) holds `point`.
    private func line(at point: NSPoint) -> Int? {
        guard let layoutManager, let textContainer, !lines.isEmpty else { return nil }
        let local = NSPoint(x: 0, y: point.y - textContainerOrigin.y)
        let glyph = layoutManager.glyphIndex(for: local, in: textContainer)
        let index = glyph < layoutManager.numberOfGlyphs
            ? lineIndex(containing: layoutManager.characterIndexForGlyph(at: glyph))
            : lines.count - 1
        guard let top = rowTop(ofLine: index), point.y >= top, point.y < top + CodeTextView.lineHeight else { return nil }
        return index
    }

    private func setHovered(_ line: Int?) {
        guard line != hoveredLine else { return }
        for old in [hoveredLine, line].compactMap({ $0 }) {
            if let top = rowTop(ofLine: old) {
                setNeedsDisplay(NSRect(x: 0, y: top, width: gutterWidth, height: CodeTextView.lineHeight))
            }
        }
        hoveredLine = line
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let commentTracking { removeTrackingArea(commentTracking) }
        commentTracking = nil
        guard onAdd != nil else { return }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        commentTracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard onAdd != nil else { return }
        let line = line(at: convert(event.locationInWindow, from: nil))
        setHovered(line.flatMap { isCommentable($0) ? $0 : nil })
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        if event.trackingArea == commentTracking { setHovered(nil) }
    }

    /// A click in the leading column of a line that takes a comment starts
    /// one; anything else selects text as before.
    override func mouseDown(with event: NSEvent) {
        if let onAdd, let line = addButtonLine(at: convert(event.locationInWindow, from: nil)) {
            onAdd(line)
            return
        }
        super.mouseDown(with: event)
    }

    /// The line whose "+" column `point` is in, when that line takes a comment.
    func addButtonLine(at point: NSPoint) -> Int? {
        guard point.x >= 0, point.x < leadingWidth, let line = line(at: point), isCommentable(line) else { return nil }
        return line
    }

    /// The views under lines are subviews of the text: accessibility (and
    /// VoiceOver) reaches them only when listed here, in line order.
    override func accessibilityChildren() -> [Any]? {
        let blocks: [Any] = blockViews.sorted { $0.key < $1.key }.map { $0.value }
        return (super.accessibilityChildren() ?? []) + blocks
    }

    /// Where the views under lines are, by line (tests).
    var blockFrames: [Int: NSRect] { blockViews.mapValues(\.frame) }

    private func drawAddButton(in row: NSRect) {
        let box = NSRect(x: 4, y: row.minY + 1, width: 16, height: 16)
        Style.hunk.setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        let plus = NSBezierPath()
        plus.lineWidth = 1.6
        plus.move(to: NSPoint(x: box.midX, y: box.minY + 4))
        plus.line(to: NSPoint(x: box.midX, y: box.maxY - 4))
        plus.move(to: NSPoint(x: box.minX + 4, y: box.midY))
        plus.line(to: NSPoint(x: box.maxX - 4, y: box.midY))
        NSColor.white.setStroke()
        plus.stroke()
    }

    // MARK: - Lines

    private func lineIndex(containing charIndex: Int) -> Int {
        // Last start <= charIndex.
        var low = 0, high = lineStarts.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if lineStarts[mid] <= charIndex { low = mid } else { high = mid - 1 }
        }
        return max(0, low)
    }

    private func range(ofLine index: Int) -> NSRange {
        NSRange(location: lineStarts[index], length: (lines[index].text as NSString).length)
    }

    // MARK: - Find

    /// ⌘F / ⌘G while the drawer's code has the keyboard search it with its
    /// own find bar, not the terminal under the drawer. False when no code
    /// view has the keyboard (the caller then searches the terminal).
    static func performFindIfFocused(_ action: NSTextFinder.Action) -> Bool {
        // The window's own first responder, not only the key window's:
        // the window that has the code focused, whether or not it is key.
        let window = NSApp.keyWindow ?? NSApp.windows.first { $0.isVisible && $0.firstResponder is CodeNSTextView }
        guard let view = window?.firstResponder as? CodeNSTextView else { return false }
        // NSTextView reads the action from the sender's tag.
        let item = NSMenuItem()
        item.tag = action.rawValue
        view.performTextFinderAction(item)
        return true
    }

    // MARK: - Copy: just the code

    /// The selected text without hunk headers and notes.
    func copiedText() -> String {
        guard let storage = textStorage, !lines.isEmpty else { return "" }
        let string = storage.string as NSString
        var pieces: [String] = []
        for value in selectedRanges {
            let selection = value.rangeValue
            guard selection.length > 0 else { continue }
            let first = lineIndex(containing: selection.location)
            let last = lineIndex(containing: NSMaxRange(selection) - 1)
            for index in first...last where lines[index].isCopied {
                let lineRange = range(ofLine: index)
                let piece = NSIntersectionRange(lineRange, selection)
                // An empty line inside the selection still counts (keeps
                // the blank lines of the code).
                guard piece.length > 0 || (lineRange.length == 0 && NSLocationInRange(lineRange.location, selection))
                else { continue }
                pieces.append(piece.length > 0 ? string.substring(with: piece) : "")
            }
        }
        return pieces.joined(separator: "\n")
    }

    override func copy(_ sender: Any?) {
        let text = copiedText()
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}

/// A view shown under a code line, reporting its height (it sizes to its
/// content at the width it is given).
struct CodeBlockHost: View {
    let content: AnyView
    let onHeight: (CGFloat) -> Void

    var body: some View {
        content
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
            .frame(maxHeight: .infinity, alignment: .top)
    }
}
