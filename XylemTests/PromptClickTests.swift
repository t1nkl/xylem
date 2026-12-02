//
//  PromptClickTests.swift
//  XylemTests
//
//  `PromptClick`: a click in Claude Code's classic prompt becomes the arrow
//  keys that walk its cursor there, never leaving the prompt's rows.
//

import Testing
import Foundation
import CoreGraphics
import SwiftTerm

extension PromptScreen {
    /// Rows from plain strings, one cell per character; a character in
    /// `wide` takes two columns.
    static func plain(_ lines: [String], cursorRow: Int, cursorColumn: Int, wide: Set<Character> = []) -> PromptScreen {
        let rows = lines.map { line -> [PromptCell] in
            line.flatMap { character -> [PromptCell] in
                wide.contains(character)
                    ? [PromptCell(String(character), width: 2), PromptCell("", width: 0)]
                    : [PromptCell(String(character))]
            }
        }
        return PromptScreen(rows: rows, cursorRow: cursorRow, cursorColumn: cursorColumn)
    }
}

struct PromptClickTests {

    private let rule = String(repeating: "─", count: 40)

    /// Row 0 output, row 1 rule, prompt rows, rule, status line. "❯ " in a
    /// prompt row stands for Claude Code's "❯" + no-break space.
    private func screen(_ prompt: [String], cursorRow: Int, cursorColumn: Int, wide: Set<Character> = []) -> PromptScreen {
        let prompt = prompt.map { $0.hasPrefix("❯ ") ? "❯\u{00A0}" + $0.dropFirst(2) : $0 }
        return PromptScreen.plain(["⏺ Done.", rule] + prompt + [rule, "  ⏵⏵ auto mode on"],
                           cursorRow: cursorRow, cursorColumn: cursorColumn, wide: wide)
    }

    @Test func findsThePromptBetweenTheRules() {
        let s = screen(["❯ first", "  second"], cursorRow: 3, cursorColumn: 8)
        #expect(PromptClick.promptRows(in: s) == 2...3)
    }

    @Test func claudeCodesMarkerIsFollowedByANoBreakSpace() {
        let s = screen(["❯\u{00A0}hello"], cursorRow: 2, cursorColumn: 7)
        #expect(PromptClick.promptRows(in: s) == 2...2)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 3) == -4)
    }

    @Test func noPromptWithoutTheMarkerOrOutsideTheRules() {
        let picker = screen(["  1. Yes", "  2. No"], cursorRow: 2, cursorColumn: 2)
        #expect(PromptClick.promptRows(in: picker) == nil)
        // A selection list's "❯" is followed by a plain space.
        let list = PromptScreen.plain(["x", rule, "❯ 1. Yes", "  2. No", rule], cursorRow: 2, cursorColumn: 2)
        #expect(PromptClick.promptRows(in: list) == nil)
        let shell = PromptScreen.plain(["$ ls", "a b"], cursorRow: 1, cursorColumn: 3)
        #expect(PromptClick.promptRows(in: shell) == nil)
        let onRule = screen(["❯ x"], cursorRow: 1, cursorColumn: 5)
        #expect(PromptClick.promptRows(in: onRule) == nil)
    }

    @Test func sameRowMovesByCharacters() {
        // "❯ hello world one two three", cursor after "three" (column 27).
        let s = screen(["❯ hello world one two three"], cursorRow: 2, cursorColumn: 27)
        #expect(PromptClick.verticalSteps(in: s, toRow: 2) == 0)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 22) == -5)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 27) == 0)
    }

    @Test func clicksPastTheTextOrOnTheMarkerAreClamped() {
        let s = screen(["❯ hello"], cursorRow: 2, cursorColumn: 4)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 60) == 3)   // to the end (column 7)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 0) == -2)   // to the text start
    }

    @Test func trailingSpacesKeepTheCursorWhereItIs() {
        // "❯ hi  " typed with two trailing spaces: the cursor is at column 6.
        let s = screen(["❯ hi  "], cursorRow: 2, cursorColumn: 6)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 40) == 0)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 3) == -3)
    }

    @Test func wideCharactersAreOnePressEach() {
        // "❯ 你好 end": 你 at 2-3, 好 at 4-5, space 6, e 7 n 8 d 9, cursor 10.
        let s = screen(["❯ 你好 end"], cursorRow: 2, cursorColumn: 10, wide: ["你", "好"])
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 6) == -4)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 2) == -6)
        // The right half of 好 lands on 好 itself.
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 5) == -5)
    }

    @Test func aPastedTextPlaceholderIsOnePress() {
        // Measured: "❯ start [Pasted text #1 +39 lines] tail", the cursor
        // after "tail" (column 39); ← x5 reaches column 34, the 6th jumps to
        // column 8, before the placeholder.
        let s = screen(["❯ start [Pasted text #1 +39 lines] tail"], cursorRow: 2, cursorColumn: 39)
        #expect(PromptClick.placeholderSpans(in: s, row: 2).map(\.columns) == [8..<34])
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 34) == -5)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 8) == -6)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 3) == -11)
        // Inside it: the nearer edge.
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 10) == -6)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 30) == -5)
    }

    @Test func aPlaceholderWrappedOntoTheNextRow() {
        // A 20-column terminal: "[Image #12]" starts on the first row's end
        // and finishes on the second row.
        let rule = String(repeating: "─", count: 20)
        let lines = ["x", rule, "❯\u{00A0}abc def ghi j [Ima", "  ge #12] tail", rule]
        // Cursor at the end of the second row (after "tail", column 14).
        let second = PromptScreen.plain(lines, cursorRow: 3, cursorColumn: 14)
        #expect(PromptClick.placeholderSpans(in: second, row: 3)
                == [PromptClick.PlaceholderSpan(columns: 2..<9, startsHere: false, endsHere: true)])
        // A click on its tail goes to its end (column 9), the only edge on the row.
        #expect(PromptClick.horizontalSteps(in: second, toColumn: 4) == -5)
        #expect(PromptClick.horizontalSteps(in: second, toColumn: 2) == -5)
        // On the first row, cursor after "def" (column 9): its head is at 16-19.
        let first = PromptScreen.plain(lines, cursorRow: 2, cursorColumn: 9)
        #expect(PromptClick.placeholderSpans(in: first, row: 2)
                == [PromptClick.PlaceholderSpan(columns: 16..<20, startsHere: true, endsHere: false)])
        // A click on its head goes to its start (column 16): " ghi j " is 7 presses.
        #expect(PromptClick.horizontalSteps(in: first, toColumn: 17) == 7)
    }

    @Test func aPlaceholderWrappedAtASpace() {
        // Measured on a 100-column terminal: the row ends after "[Pasted
        // text" (98 columns), "#1 +39 lines] tail" follows; from after
        // "tail" (column 20) ← x5 reaches column 15, the 6th jumps to the
        // placeholder's start on the row above (column 86).
        let rule = String(repeating: "─", count: 100)
        let head = "❯\u{00A0}" + String(repeating: "a ", count: 42) + "[Pasted text"
        let lines = ["x", rule, head, "  #1 +39 lines] tail", rule]
        let second = PromptScreen.plain(lines, cursorRow: 3, cursorColumn: 20)
        #expect(PromptClick.placeholderSpans(in: second, row: 3)
                == [PromptClick.PlaceholderSpan(columns: 2..<15, startsHere: false, endsHere: true)])
        #expect(PromptClick.horizontalSteps(in: second, toColumn: 15) == -5)
        #expect(PromptClick.horizontalSteps(in: second, toColumn: 6) == -5)
        let first = PromptScreen.plain(lines, cursorRow: 2, cursorColumn: 84)
        #expect(PromptClick.placeholderSpans(in: first, row: 2)
                == [PromptClick.PlaceholderSpan(columns: 86..<98, startsHere: true, endsHere: false)])
        #expect(PromptClick.horizontalSteps(in: first, toColumn: 90) == 2)
    }

    @Test func imagePlaceholdersAndLookalikes() {
        let s = screen(["❯ see [Image #2] and [Image] [note #3]"], cursorRow: 2, cursorColumn: 2)
        #expect(PromptClick.placeholderSpans(in: s, row: 2).map(\.columns) == [6..<16])
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 16) == 5)
    }

    @Test func verticalStaysInsideThePrompt() {
        let s = screen(["❯ first line", "  second line here", "  third"], cursorRow: 4, cursorColumn: 7)
        #expect(PromptClick.verticalSteps(in: s, toRow: 2) == -2)
        #expect(PromptClick.verticalSteps(in: s, toRow: 3) == -1)
        #expect(PromptClick.verticalSteps(in: s, toRow: 1) == nil)   // the rule above
        #expect(PromptClick.verticalSteps(in: s, toRow: 0) == nil)   // the conversation
        #expect(PromptClick.verticalSteps(in: s, toRow: 5) == nil)   // the rule below
    }

    @Test func cellUnderAPointCountsRowsFromTheTop() {
        // SwiftTerm's view is not flipped: y grows upwards, row 0 is at the top.
        let size = CGSize(width: 8, height: 16)
        #expect(PromptClick.cell(at: CGPoint(x: 4, y: 315), viewHeight: 320, cellSize: size)! == (0, 0))
        #expect(PromptClick.cell(at: CGPoint(x: 20, y: 300), viewHeight: 320, cellSize: size)! == (1, 2))
        #expect(PromptClick.cell(at: CGPoint(x: 799, y: 1), viewHeight: 320, cellSize: size)! == (19, 99))
        #expect(PromptClick.cell(at: .zero, viewHeight: 320, cellSize: .zero) == nil)
    }

    @Test func aViewScrolledIntoHistoryShowsEarlierRows() {
        // Live screen starts at row 1000; the view shows from row 990.
        #expect(PromptClick.liveRow(shownRow: 15, firstShown: 990, liveTop: 1000) == 5)
        #expect(PromptClick.liveRow(shownRow: 5, firstShown: 1000, liveTop: 1000) == 5)
    }

    @Test func theCaretFrameMustMatchTheGrid() {
        let view = CGSize(width: 805, height: 330)
        // 100 x 20 cells of 8 x 16 fill it with less than a cell to spare.
        #expect(PromptClick.cellFits(CGSize(width: 8, height: 16), columns: 100, rows: 20, in: view))
        // A caret two cells wide (an out-of-date frame over a wide character).
        #expect(!PromptClick.cellFits(CGSize(width: 16, height: 16), columns: 100, rows: 20, in: view))
        #expect(!PromptClick.cellFits(CGSize(width: 4, height: 16), columns: 100, rows: 20, in: view))
        #expect(!PromptClick.cellFits(.zero, columns: 100, rows: 20, in: view))
    }

    @Test func suggestionsMayBeOpenAfterAnAtOrSlashWord() {
        // Measured: "@" on a second prompt row opens the file list below the
        // prompt; ↑/↓ then move its highlight.
        #expect(PromptClick.suggestionsMayBeOpen(in: screen(["❯ first", "  @not"], cursorRow: 3, cursorColumn: 6)))
        #expect(PromptClick.suggestionsMayBeOpen(in: screen(["❯ /hel"], cursorRow: 2, cursorColumn: 6)))
        #expect(!PromptClick.suggestionsMayBeOpen(in: screen(["❯ see @a b"], cursorRow: 2, cursorColumn: 12)))
        #expect(!PromptClick.suggestionsMayBeOpen(in: screen(["❯ hello"], cursorRow: 2, cursorColumn: 7)))
        #expect(!PromptClick.suggestionsMayBeOpen(in: screen(["❯ "], cursorRow: 2, cursorColumn: 2)))
        // An "@" path wrapped onto the next row of a 12-column terminal.
        let rule12 = String(repeating: "─", count: 12)
        let wrapped = PromptScreen.plain(["x", rule12, "❯\u{00A0}see @src/a", "  pp/main", rule12],
                                         cursorRow: 3, cursorColumn: 9)
        #expect(PromptClick.suggestionsMayBeOpen(in: wrapped))
        // A full row ending in a plain word, continued on the next row.
        let plainWord = PromptScreen.plain(["x", rule12, "❯\u{00A0}@a hello w", "  orld", rule12],
                                           cursorRow: 3, cursorColumn: 6)
        #expect(!PromptClick.suggestionsMayBeOpen(in: plainWord))
    }

    @Test func arrowKeys() {
        #expect(PromptClick.arrowKeys(-2, vertical: false, applicationCursor: false) == "\u{1b}[D\u{1b}[D")
        #expect(PromptClick.arrowKeys(1, vertical: true, applicationCursor: false) == "\u{1b}[B")
        #expect(PromptClick.arrowKeys(-1, vertical: true, applicationCursor: true) == "\u{1b}OA")
        #expect(PromptClick.arrowKeys(0, vertical: false, applicationCursor: false).isEmpty)
    }
}

/// The same rule on a screen SwiftTerm itself built from Claude Code's
/// classic-renderer output (bytes shaped like Claude Code 2.1.334's).
struct PromptClickTerminalTests {
    private final class Sink: TerminalDelegate {
        func send(source: Terminal, data: ArraySlice<UInt8>) {}
    }

    private func screen(after output: String) -> PromptScreen? {
        let sink = Sink()
        let terminal = Terminal(delegate: sink, options: TerminalOptions(cols: 60, rows: 10))
        terminal.feed(text: output)
        return PromptScreen(terminal.contentSnapshot(region: .history(maximumScrollbackRows: -1)))
    }

    @Test func readsClaudeCodesPromptFromTheTerminal() throws {
        let rule = String(repeating: "─", count: 60)
        // Output, rule, "❯" + no-break space + a draft with wide characters,
        // rule, status line; then the cursor back after "end" (CUP is 1-based).
        let output = "⏺ Done.\r\n\(rule)\r\n❯\u{00A0}你好 end\r\n\(rule)\r\n  ⏵⏵ auto mode on\u{1b}[3;11H"
        let s = try #require(screen(after: output))
        #expect(s.cursorRow == 2 && s.cursorColumn == 10)
        #expect(PromptClick.promptRows(in: s) == 2...2)
        // 你 takes columns 2-3, 好 4-5: from after "end" to 好 is 5 presses.
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 4) == -5)
        #expect(PromptClick.horizontalSteps(in: s, toColumn: 5) == -5)
    }
}
