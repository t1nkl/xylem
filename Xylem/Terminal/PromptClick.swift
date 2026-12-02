//
//  PromptClick.swift
//  Xylem
//
//  A click inside Claude Code's prompt moves its cursor there, also in
//  Claude Code's classic renderer. The fullscreen renderer (`/tui
//  fullscreen`) turns on mouse reporting and places the cursor itself; the
//  classic one (the default) never sees the mouse. Xylem turns a click in
//  the classic prompt into the arrow keys that walk the cursor to it.
//
//  Measured against Claude Code 2.1.334's classic renderer: the terminal
//  cursor sits on the prompt's caret; the prompt is the rows between two
//  full-width `─` rules, its first row starts with "❯" and a no-break space
//  (selection lists use "❯" and a plain space) and every row's text
//  starts at column 2; ← and → move one character (a wide CJK or emoji
//  character is one press, and so is a placeholder like "[Pasted text #1
//  +39 lines]" or "[Image #1]"); ↑ and ↓ move one visual row and keep the
//  column, also inside a soft-wrapped line. ↑ on the prompt's first row
//  recalls history, so a move never leaves the prompt's rows.
//

import Foundation
import SwiftTerm

/// One cell of the screen as `PromptClick` needs it.
nonisolated struct PromptCell: Equatable {
    /// The cell's text; empty for a cell nothing was written to.
    let text: String
    /// Columns the cell's character takes: 1, 2 for a wide character, 0 for
    /// the continuation cell after a wide one.
    let width: Int

    init(_ text: String, width: Int = 1) {
        self.text = text
        self.width = width
    }

    /// Holds a character other than a space.
    var isWritten: Bool { !text.isEmpty && text != " " }
}

/// The live screen: rows top to bottom and the cursor, in screen rows.
nonisolated struct PromptScreen: Equatable {
    let rows: [[PromptCell]]
    let cursorRow: Int
    let cursorColumn: Int

    /// The live screen of a SwiftTerm snapshot. The continuation cell after
    /// a wide character gets width 0.
    init?(_ snapshot: TerminalContentSnapshot) {
        guard let cursorRow = snapshot.rows.firstIndex(where: { $0.absoluteRow == snapshot.cursorRow }) else { return nil }
        let rows = snapshot.rows.map { row -> [PromptCell] in
            var cells: [PromptCell] = []
            cells.reserveCapacity(row.cells.count)
            for cell in row.cells {
                let continuation = cells.last?.width == 2 && cell.isBlank
                cells.append(PromptCell(cell.isBlank ? "" : cell.text, width: continuation ? 0 : max(cell.width, 1)))
            }
            return cells
        }
        self.init(rows: rows, cursorRow: cursorRow, cursorColumn: snapshot.cursorColumn)
    }

    init(rows: [[PromptCell]], cursorRow: Int, cursorColumn: Int) {
        self.rows = rows
        self.cursorRow = cursorRow
        self.cursorColumn = cursorColumn
    }

    /// Columns of the widest row: the terminal's width.
    var width: Int { rows.map(\.count).max() ?? 0 }

    /// Whether `row` is written up to the terminal's last column, so the
    /// text on it may go on on the next row (a line wrapped in a word).
    func isFull(_ row: Int) -> Bool {
        guard rows.indices.contains(row), let last = rows[row].last else { return false }
        return rows[row].count == width && last.isWritten
    }

    func text(ofRow row: Int) -> String {
        guard rows.indices.contains(row) else { return "" }
        return rows[row].map { $0.width == 0 ? "" : ($0.text.isEmpty ? " " : $0.text) }.joined()
    }
}

nonisolated enum PromptClick {
    /// Where the prompt's text starts on every row ("❯ " or two spaces).
    static let textColumn = 2
    /// The start of the prompt's first row: "❯" and a no-break space
    /// (U+00A0). Claude Code's selection lists use "❯" and a plain space.
    static let promptMarker = "❯\u{00A0}"

    /// The prompt's rows: the rows strictly between the two rules around the
    /// cursor, when the first of them starts with the prompt marker. Nil when
    /// the cursor is not in Claude Code's prompt (a shell, a picker, a
    /// question).
    static func promptRows(in screen: PromptScreen) -> ClosedRange<Int>? {
        let cursor = screen.cursorRow
        guard screen.rows.indices.contains(cursor), !isRule(screen.text(ofRow: cursor)) else { return nil }
        var top = cursor
        while top > 0, !isRule(screen.text(ofRow: top - 1)) { top -= 1 }
        var bottom = cursor
        while bottom < screen.rows.count - 1, !isRule(screen.text(ofRow: bottom + 1)) { bottom += 1 }
        guard top > 0, bottom < screen.rows.count - 1,
              screen.text(ofRow: top).hasPrefix(promptMarker) else { return nil }
        return top...bottom
    }

    /// A full-width horizontal rule: at least ten `─` and nothing else.
    static func isRule(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        return trimmed.count >= 10 && trimmed.allSatisfy { $0 == "─" }
    }

    /// The screen cell under `point` in the terminal view: SwiftTerm's view
    /// is not flipped and lays rows out from its top edge (`viewHeight`),
    /// row 0 at the top, column 0 at the left edge.
    static func cell(at point: CGPoint, viewHeight: CGFloat, cellSize: CGSize) -> (row: Int, column: Int)? {
        guard cellSize.width > 0, cellSize.height > 0 else { return nil }
        return (Int(floor((viewHeight - point.y) / cellSize.height)), Int(floor(point.x / cellSize.width)))
    }

    /// Whether `cellSize` is the grid's cell: SwiftTerm fits whole cells
    /// into the view, so `columns` x `rows` of them fill it with less than
    /// one cell to spare. Guards against a caret frame that is out of date.
    static func cellFits(_ cellSize: CGSize, columns: Int, rows: Int, in size: CGSize) -> Bool {
        guard cellSize.width > 0, cellSize.height > 0, columns > 0, rows > 0 else { return false }
        let width = cellSize.width * CGFloat(columns), height = cellSize.height * CGFloat(rows)
        return width <= size.width + 0.5 && size.width - width < cellSize.width + 0.5
            && height <= size.height + 0.5 && size.height - height < cellSize.height + 0.5
    }

    /// The live screen's row for a row shown in the view: a view scrolled
    /// into history shows rows above the live screen. Rows are SwiftTerm's
    /// scroll-invariant numbers.
    static func liveRow(shownRow: Int, firstShown: Int, liveTop: Int) -> Int {
        firstShown + shownRow - liveTop
    }

    /// Rows to move: negative is up. Nil when the click or the cursor is
    /// outside the prompt.
    static func verticalSteps(in screen: PromptScreen, toRow row: Int) -> Int? {
        guard let prompt = promptRows(in: screen), prompt.contains(row) else { return nil }
        return row - screen.cursorRow
    }

    /// Whether Claude Code may be showing its "@" (files) or "/" (commands)
    /// suggestions, where ↑ and ↓ move the highlight instead of the cursor:
    /// the word before the cursor starts with "@" or "/". A word that
    /// reaches the start of a prompt row continues at the end of the row
    /// above when that row is full (a wrapped line).
    static func suggestionsMayBeOpen(in screen: PromptScreen) -> Bool {
        guard let prompt = promptRows(in: screen) else { return false }
        var row = screen.cursorRow
        var column = min(screen.cursorColumn, screen.rows[row].count) - 1
        var word = ""
        while true {
            let cells = screen.rows[row]
            while column >= textColumn {
                let cell = cells[column]
                column -= 1
                if cell.width == 0 { continue }
                if !cell.isWritten { return startsSuggestions(word) }
                word = cell.text + word
            }
            let above = row - 1
            guard above >= prompt.lowerBound, screen.isFull(above) else { break }
            row = above
            column = screen.rows[above].count - 1
        }
        return startsSuggestions(word)
    }

    private static func startsSuggestions(_ word: String) -> Bool {
        word.hasPrefix("@") || word.hasPrefix("/")
    }

    /// Key presses to move on the cursor's row to reach `column`: negative
    /// is left. A column before the text goes to its start, one after the
    /// row's last character to its end, one inside a wide character or a
    /// placeholder to its nearest edge on the row.
    static func horizontalSteps(in screen: PromptScreen, toColumn column: Int) -> Int {
        guard screen.rows.indices.contains(screen.cursorRow) else { return 0 }
        let row = screen.rows[screen.cursorRow]
        let from = screen.cursorColumn
        let placeholders = placeholderSpans(in: screen, row: screen.cursorRow)
        let target = landingColumn(column, in: row, cursorColumn: from, placeholders: placeholders)
        guard target != from else { return 0 }
        let crossed = min(from, target)..<max(from, target)
        // The cursor never stands inside a placeholder, so one between it
        // and the target is crossed whole: one press.
        let presses = crossed.reduce(0) { count, index in
            // Past the written cells (the cursor after the last character).
            guard row.indices.contains(index) else { return count + 1 }
            if let span = placeholders.first(where: { $0.columns.contains(index) }) {
                return count + (index == span.columns.lowerBound ? 1 : 0)
            }
            return count + (row[index].width == 0 ? 0 : 1)
        }
        return target > from ? presses : -presses
    }

    /// The column the cursor can stand on nearest to `column`: the text
    /// runs to one past its last character, or to the cursor when it stands
    /// further right (after typed spaces); never inside a wide character,
    /// and at a placeholder's nearer edge on this row (a placeholder that
    /// wraps has only one).
    static func landingColumn(_ column: Int, in row: [PromptCell], cursorColumn: Int,
                              placeholders: [PlaceholderSpan]) -> Int {
        let lastCharacter = row.lastIndex(where: \.isWritten) ?? (textColumn - 1)
        let end = max(lastCharacter + 1, cursorColumn)
        var target = min(max(column, textColumn), max(end, textColumn))
        if let span = placeholders.first(where: { $0.columns.contains(target) && !($0.startsHere && $0.columns.lowerBound == target) }) {
            let before = span.startsHere ? span.columns.lowerBound : nil
            let after = span.endsHere ? span.columns.upperBound : nil
            switch (before, after) {
            case let (before?, after?):
                return target - before >= after - target ? after : before
            case let (before?, nil): return before
            case let (nil, after?): return after
            case (nil, nil): return cursorColumn
            }
        }
        while target > textColumn, row.indices.contains(target), row[target].width == 0 { target -= 1 }
        return target
    }

    /// The part of a placeholder on one row. A placeholder can wrap: then it
    /// starts on an earlier row or ends on a later one.
    struct PlaceholderSpan: Equatable {
        let columns: Range<Int>
        let startsHere: Bool
        let endsHere: Bool
    }

    /// The placeholders Claude Code shows for pasted text and images
    /// ("[Pasted text #1 +39 lines]", "[Image #2]") on `row`: the cursor
    /// crosses each with one key press. Claude Code wraps a long line at a
    /// space (measured: "[Pasted text" at one row's end, "#1 +39 lines]" on
    /// the next) or, for a word longer than the row, at the row's last
    /// column, so the prompt's rows are read as one text: joined directly
    /// after a full row, with a space after a shorter one.
    static func placeholderSpans(in screen: PromptScreen, row: Int) -> [PlaceholderSpan] {
        guard screen.rows.indices.contains(row) else { return [] }
        let prompt = promptRows(in: screen) ?? row...row
        // The prompt's characters with the cell each starts at (none for a
        // joining space). Scanned as characters, not a joined String:
        // joining could merge neighbouring cells into one grapheme and
        // shift the columns.
        var characters: [Character] = []
        var cells: [(row: Int, column: Int)] = []
        for index in prompt {
            if index > prompt.lowerBound, !screen.isFull(index - 1) {
                characters.append(" ")
                cells.append((-1, -1))
            }
            let text = screen.rows[index]
            let lastWritten = text.lastIndex(where: \.isWritten) ?? -1
            // Each row's text starts at `textColumn`: the marker and the
            // indent are not part of the line.
            for (column, cell) in text.enumerated() where cell.width != 0 && column >= textColumn && column <= lastWritten {
                for character in (cell.text.isEmpty ? " " : cell.text) {
                    characters.append(character)
                    cells.append((index, column))
                }
            }
        }
        var spans: [PlaceholderSpan] = []
        var index = 0
        while index < characters.count {
            guard let close = placeholderEnd(in: characters, from: index) else {
                index += 1
                continue
            }
            let start = cells[index], end = cells[close]
            if start.row <= row, end.row >= row {
                let lower = start.row == row ? start.column : textColumn
                let upper = end.row == row
                    ? end.column + max(screen.rows[row][end.column].width, 1)
                    : screen.rows[row].count
                spans.append(PlaceholderSpan(columns: lower..<upper, startsHere: start.row == row, endsHere: end.row == row))
            }
            index = close + 1
        }
        return spans
    }

    /// The index of the "]" that closes a placeholder starting at `start`
    /// ("[Pasted text #" or "[Image #", a digit, then up to "]"), or nil.
    private static func placeholderEnd(in characters: [Character], from start: Int) -> Int? {
        guard characters[start] == "[",
              let label = placeholderLabels.first(where: { characters[start...].starts(with: Array("[" + $0)) })
        else { return nil }
        let digits = start + 1 + label.count
        guard digits < characters.count, characters[digits].isNumber else { return nil }
        return characters[digits...].firstIndex(of: "]")
    }

    /// What follows "[" in a placeholder, up to its number.
    private static let placeholderLabels = ["Pasted text #", "Image #"]

    /// The keys for `steps` presses of ↑/↓ (vertical) or ←/→: CSI, or SS3 in
    /// application cursor mode (DECCKM).
    static func arrowKeys(_ steps: Int, vertical: Bool, applicationCursor: Bool) -> String {
        guard steps != 0 else { return "" }
        let final: Character = vertical ? (steps < 0 ? "A" : "B") : (steps < 0 ? "D" : "C")
        let key = (applicationCursor ? "\u{1b}O" : "\u{1b}[") + String(final)
        return String(repeating: key, count: abs(steps))
    }
}
