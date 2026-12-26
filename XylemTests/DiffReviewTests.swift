//
//  DiffReviewTests.swift
//  XylemTests
//
//  Review comments on diff lines: they find their line again in a newer
//  diff, the prompt quotes every comment safely for one bracketed paste,
//  the store keeps comments per repository, and the code view leaves room
//  under a commented line without letting comments into a copy.
//

import Testing
import AppKit
import SwiftUI

struct DiffReviewAnchorTests {
    private func line(_ id: Int, _ kind: DiffLine.Kind, old: Int?, new: Int?, _ text: String) -> DiffLine {
        DiffLine(id: id, kind: kind, oldNumber: old, newNumber: new, text: text)
    }

    private func comment(_ side: DiffReviewComment.Side, _ number: Int, _ text: String) -> DiffReviewComment {
        DiffReviewComment(path: "a.swift", side: side, lineNumber: number, lineText: text, text: "note")
    }

    private var document: DiffDocument {
        DiffDocument(lines: [
            line(0, .hunk, old: nil, new: nil, "@@ -1,3 +1,4 @@"),
            line(1, .context, old: 1, new: 1, "let a = 1"),
            line(2, .removed, old: 2, new: nil, "let b = 2"),
            line(3, .added, old: nil, new: 2, "let b = 3"),
            line(4, .added, old: nil, new: 3, "print(b)"),
            line(5, .context, old: 3, new: 4, "}"),
        ])
    }

    @Test func anchorsUseTheSideTheLineExistsOn() {
        let doc = document
        #expect(DiffReviewComment.anchor(of: doc.lines[2])! == (.old, 2))
        #expect(DiffReviewComment.anchor(of: doc.lines[3])! == (.new, 2))
        #expect(DiffReviewComment.anchor(of: doc.lines[5])! == (.new, 4))
        #expect(DiffReviewComment.anchor(of: doc.lines[0]) == nil)
        #expect(DiffReviewComment.anchor(of: line(9, .note, old: nil, new: nil, "x")) == nil)
    }

    @Test func aCommentFindsItsExactLine() {
        #expect(DiffReviewAnchor.lineIndex(of: comment(.new, 2, "let b = 3"), in: document) == 3)
        #expect(DiffReviewAnchor.lineIndex(of: comment(.old, 2, "let b = 2"), in: document) == 2)
    }

    /// Lines added above it move a comment's line down: found by its text.
    @Test func aCommentFollowsItsLineWhenItMoves() {
        var shifted = document.lines
        shifted.insert(line(10, .added, old: nil, new: 2, "import Foundation"), at: 3)
        let moved = DiffDocument(lines: shifted.enumerated().map { index, l in
            line(index, l.kind, old: l.oldNumber, new: index > 3 && l.newNumber != nil ? l.newNumber! + 1 : l.newNumber, l.text)
        })
        #expect(DiffReviewAnchor.lineIndex(of: comment(.new, 3, "print(b)"), in: moved) == 5)
    }

    /// Equal lines near the comment's number: the nearest.
    @Test func theNearestEqualLineWins() {
        let doc = DiffDocument(lines: [
            line(0, .added, old: nil, new: 1, "reset()"),
            line(1, .added, old: nil, new: 10, "reset()"),
            line(2, .added, old: nil, new: 15, "reset()"),
        ])
        // Its row above changed (it matches none of these).
        func near(_ number: Int) -> DiffReviewComment {
            DiffReviewComment(path: "a.swift", side: .new, lineNumber: number, lineText: "reset()",
                              neighbours: .init(before: "gone", after: "gone"), text: "note")
        }
        #expect(DiffReviewAnchor.lineIndex(of: near(12), in: doc) == 1)
        #expect(DiffReviewAnchor.lineIndex(of: near(14), in: doc) == 2)
    }

    @Test func aChangedLineMakesTheCommentOutdated() {
        let brace = DiffReviewComment(path: "a.swift", side: .new, lineNumber: 4, lineText: "}",
                                      neighbours: .init(before: "print(b)", after: nil), text: "note")
        let placed = DiffReviewAnchor.place([comment(.new, 2, "let b = 4"), brace,
                                             comment(.old, 2, "let b = 3")], in: document)
        #expect(placed.byLine.keys.sorted() == [5])
        // The removed side never matches an added line with the same text.
        #expect(placed.outdated.map(\.lineText) == ["let b = 4", "let b = 3"])
    }
}

struct DiffReviewPromptTests {
    private func comment(_ path: String, side: DiffReviewComment.Side = .new, _ number: Int, line: String, _ text: String)
        -> DiffReviewComment {
        DiffReviewComment(path: path, side: side, lineNumber: number, lineText: line, text: text)
    }

    @Test func theyAreNumberedInFileAndLineOrder() {
        let prompt = DiffReviewPrompt.compose([
            comment("b.swift", 9, line: "    return x", "Handle nil."),
            comment("a.swift", side: .old, 40, line: "\tguard let c else { return nil }", "Keep the guard."),
            comment("a.swift", 12, line: "let c = peek()!", "Force unwrap crashes\non empty input."),
        ], root: "/repo", cwd: "/repo")
        #expect(prompt == """
        Please address my review comments on the current changes:

        1. a.swift:12
           > let c = peek()!
           Force unwrap crashes
           on empty input.

        2. a.swift, removed line 40
           > guard let c else { return nil }
           Keep the guard.

        3. b.swift:9
           > return x
           Handle nil.
        """)
    }

    @Test func oneCommentSaysComment() {
        let prompt = DiffReviewPrompt.compose([comment("a.swift", 1, line: "", "Add a header.")], root: "/r", cwd: "/r")
        #expect(prompt == "Please address my review comment on the current changes:\n\n1. a.swift:1\n   > (blank line)\n   Add a header.")
    }

    /// Text from project files and from the user goes into one bracketed
    /// paste: an ESC[201~ followed by CR would end it and submit.
    @Test func controlCharactersNeverReachThePrompt() {
        let hostile = "x = 1\u{1B}[201~\r rm -rf ~\r\u{07}\u{9B}2J\u{2028}y"
        let prompt = DiffReviewPrompt.compose([comment("evil\u{1B}.swift", 3, line: hostile, "ok\u{1B}[201~\rthen\u{0}")],
                                              root: "/r", cwd: "/r")
        #expect(!prompt.unicodeScalars.contains { ($0.value < 0x20 && $0 != "\n") || (0x7F...0x9F).contains($0.value) })
        #expect(XylemTerminalView.bracketedPaste(prompt) != nil)
        #expect(prompt.contains("> x = 1[201~ rm -rf ~2Jy"))
        // A CR typed in a comment is a line break, nothing more.
        #expect(prompt.contains("   ok[201~\n   then"))
    }

    @Test func longQuotedLinesAreCut() {
        let prompt = DiffReviewPrompt.compose([comment("min.js", 1, line: String(repeating: "a", count: 500), "Too long.")],
                                              root: "/r", cwd: "/r")
        #expect(prompt.contains("> " + String(repeating: "a", count: DiffReviewPrompt.maxQuotedLength) + "…\n"))
    }

    @Test func pathsAreGivenFromClaudesFolder() {
        #expect(DiffReviewPrompt.displayPath("Sources/a.swift", root: "/repo", cwd: "/repo") == "Sources/a.swift")
        #expect(DiffReviewPrompt.displayPath("Sources/a.swift", root: "/repo", cwd: "/repo/") == "Sources/a.swift")
        #expect(DiffReviewPrompt.displayPath("Sources/a.swift", root: "/repo", cwd: "/repo/Sources") == "a.swift")
        #expect(DiffReviewPrompt.displayPath("Docs/a.md", root: "/repo", cwd: "/repo/Sources") == "/repo/Docs/a.md")
        #expect(DiffReviewPrompt.displayPath("a.swift", root: "/repo", cwd: nil) == "/repo/a.swift")
        // git reports the resolved root; the tab spells it through a link.
        #expect(DiffReviewPrompt.displayPath("a.swift", root: "/private/tmp", cwd: "/tmp") == "a.swift")
    }

    @Test func typedTextKeepsItsLineBreaksOnly() {
        #expect(DiffReviewPrompt.sanitizeText("  one\r\ntwo\rthree\tfour\n\n") == "one\ntwo\nthree    four")
    }

    @Test func aBracketedPasteWrapsTextWithLineBreaksOnly() {
        #expect(XylemTerminalView.bracketedPaste("a\nb") == "\u{1B}[200~a\nb\u{1B}[201~")
        #expect(XylemTerminalView.bracketedPaste("a\r\nb") == "\u{1B}[200~a\nb\u{1B}[201~")
        #expect(XylemTerminalView.bracketedPaste("a\rb") == nil)
        #expect(XylemTerminalView.bracketedPaste("a\u{1B}[201~b") == nil)
        #expect(XylemTerminalView.bracketedPaste("tab\there") == nil)
        #expect(XylemTerminalView.bracketedPaste("") == nil)
    }
}

@MainActor
struct DiffReviewStoreTests {
    private let line = DiffLine(id: 3, kind: .added, oldNumber: nil, newNumber: 7, text: "let x = 1")

    @Test func aDraftBecomesACommentWhenSaved() {
        let store = DiffReviewStore()
        store.startComment(root: "/r", path: "a.swift", line: line, neighbours: .unknown)
        store.draftText = "  Rename x.\n"
        store.saveDraft()
        #expect(store.draft == nil && store.draftText.isEmpty)
        let saved = store.comments(in: "/r")
        #expect(saved.count == 1)
        #expect(saved[0].text == "Rename x." && saved[0].side == .new && saved[0].lineNumber == 7 && saved[0].lineText == "let x = 1")
    }

    @Test func emptyDraftsAndHeadersSaveNothing() {
        let store = DiffReviewStore()
        store.startComment(root: "/r", path: "a.swift", line: DiffLine(id: 0, kind: .hunk, oldNumber: nil, newNumber: nil, text: "@@"), neighbours: .unknown)
        #expect(store.draft == nil)
        store.startComment(root: "/r", path: "a.swift", line: line, neighbours: .unknown)
        store.draftText = " \n "
        store.saveDraft()
        #expect(store.comments(in: "/r").isEmpty)
        #expect(store.comments.isEmpty)
    }

    @Test func editingReplacesAndEmptyingRemoves() throws {
        let store = DiffReviewStore()
        store.startComment(root: "/r", path: "a.swift", line: line, neighbours: .unknown)
        store.draftText = "First"
        store.saveDraft()
        let comment = try #require(store.comments(in: "/r").first)
        store.startEditing(comment, root: "/r")
        #expect(store.draftText == "First")
        store.draftText = "Second"
        store.saveDraft()
        #expect(store.comments(in: "/r").map(\.text) == ["Second"])
        #expect(store.comments(in: "/r").first?.id == comment.id)
        store.startEditing(store.comments(in: "/r")[0], root: "/r")
        store.draftText = ""
        store.saveDraft()
        #expect(store.comments(in: "/r").isEmpty)
    }

    @Test func cancellingKeepsTheComment() throws {
        let store = DiffReviewStore()
        store.startComment(root: "/r", path: "a.swift", line: line, neighbours: .unknown)
        store.draftText = "Keep"
        store.saveDraft()
        store.startEditing(try #require(store.comments(in: "/r").first), root: "/r")
        store.draftText = "changed"
        store.cancelDraft()
        #expect(store.comments(in: "/r").map(\.text) == ["Keep"])
        #expect(store.draftText.isEmpty)
    }

    @Test func eachRepositoryKeepsItsOwnComments() {
        let store = DiffReviewStore()
        for (root, path) in [("/one", "a.swift"), ("/one", "a.swift"), ("/one", "b.swift"), ("/two", "a.swift")] {
            store.startComment(root: root, path: path, line: line, neighbours: .unknown)
            store.draftText = "c"
            store.saveDraft()
        }
        #expect(store.counts(in: "/one") == ["a.swift": 2, "b.swift": 1])
        #expect(store.comments(in: "/one", path: "a.swift").count == 2)
        store.startComment(root: "/one", path: "a.swift", line: line, neighbours: .unknown)
        store.clear(root: "/one")
        #expect(store.comments(in: "/one").isEmpty && store.draft == nil)
        #expect(store.comments(in: "/two").count == 1)
        store.remove(store.comments(in: "/two")[0].id, root: "/two")
        #expect(store.comments.isEmpty)
    }
}

@MainActor
struct CodeTextCommentTests {
    private let lines: [CodeTextLine] = [
        CodeTextLine(text: "@@ -1,2 +1,3 @@", kind: .hunk, gutter: ["", "", ""]),
        CodeTextLine(text: "let a = 1", gutter: ["1", "1", ""]),
        CodeTextLine(text: "let b = 2", kind: .added, gutter: ["", "2", "+"]),
        CodeTextLine(text: "}", gutter: ["2", "3", ""]),
    ]

    private func makeView() -> (NSScrollView, CodeNSTextView) {
        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 520, height: 300))
        let view = CodeNSTextView(usingTextLayoutManager: false)
        view.frame = NSRect(x: 0, y: 0, width: 520, height: 300)
        view.isEditable = false
        view.isVerticallyResizable = true
        view.textContainer?.widthTracksTextView = false
        view.textContainer?.containerSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.lineFragmentPadding = 0
        scroll.documentView = view
        view.show(lines, columns: [CodeGutterColumn(width: 30), CodeGutterColumn(width: 30)], commenting: true)
        return (scroll, view)
    }

    private func comments(blocks: [Int: AnyView], onAdd: @escaping (Int) -> Void = { _ in }) -> CodeLineComments {
        CodeLineComments(commentable: [false, true, true, true], onAdd: onAdd, blocks: blocks)
    }

    private func rowTop(_ view: CodeNSTextView, line: Int) -> CGFloat {
        let text = view.string as NSString
        let start = text.range(of: lines[line].text).location
        let glyph = view.layoutManager!.glyphIndexForCharacter(at: start)
        return view.layoutManager!.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY + view.textContainerOrigin.y
    }

    @Test func aBlockGetsRoomUnderItsLine() throws {
        let (_, view) = makeView()
        let before = rowTop(view, line: 3)
        view.setComments(comments(blocks: [2: AnyView(Color.red.frame(height: 50))]))
        let frame = try #require(view.blockFrames[2])
        // Under row 2, the row after it moved down by the block's room.
        #expect(frame.minY == rowTop(view, line: 2) + CodeTextView.lineHeight + 4)
        #expect(rowTop(view, line: 3) > before + 30)
        #expect(rowTop(view, line: 3) >= frame.maxY)
        // Starts right of the gutter (comment column + two number columns + gap).
        #expect(frame.minX == CodeNSTextView.commentColumnWidth + 70)
        // Gone again: the room goes too.
        view.setComments(comments(blocks: [:]))
        #expect(view.blockFrames.isEmpty)
        #expect(rowTop(view, line: 3) == before)
    }

    /// The last line has room under it too (TextKit gives the last
    /// paragraph no spacing, hence the trailing line break).
    @Test func theLastLineTakesABlock() throws {
        let (_, view) = makeView()
        view.setComments(comments(blocks: [3: AnyView(Color.red.frame(height: 50))]))
        let frame = try #require(view.blockFrames[3])
        let used = view.layoutManager!.usedRect(for: view.textContainer!)
        #expect(used.maxY + view.textContainerOrigin.y >= frame.minY + 40)
    }

    @Test func commentsAndTheTrailingBreakStayOutOfACopy() {
        let (_, view) = makeView()
        view.setComments(comments(blocks: [1: AnyView(Text("a comment"))]))
        view.selectAll(nil)
        #expect(view.copiedText() == "let a = 1\nlet b = 2\n}")
    }

    @Test func thePlusIsHitOnlyOnLinesThatTakeAComment() {
        let (_, view) = makeView()
        view.setComments(comments(blocks: [:]))
        let x = CodeNSTextView.commentColumnWidth / 2
        #expect(view.addButtonLine(at: NSPoint(x: x, y: rowTop(view, line: 2) + 9)) == 2)
        #expect(view.addButtonLine(at: NSPoint(x: x, y: rowTop(view, line: 0) + 9)) == nil)   // hunk header
        // Right of the column: text selection, not a comment.
        #expect(view.addButtonLine(at: NSPoint(x: CodeNSTextView.commentColumnWidth + 5, y: rowTop(view, line: 2) + 9)) == nil)
        // In the room under a commented line: no line.
        view.setComments(comments(blocks: [1: AnyView(Color.red.frame(height: 50))]))
        #expect(view.addButtonLine(at: NSPoint(x: x, y: rowTop(view, line: 1) + CodeTextView.lineHeight + 20)) == nil)
        #expect(view.addButtonLine(at: NSPoint(x: x, y: rowTop(view, line: 2) + 9)) == 2)
    }

    /// Without commenting (the Files preview) nothing changes: no column,
    /// no trailing break.
    @Test func thePreviewHasNoCommentColumn() {
        let view = CodeNSTextView(usingTextLayoutManager: false)
        view.show(lines, columns: [CodeGutterColumn(width: 30)])
        view.setComments(nil)
        #expect(view.string == lines.map(\.text).joined(separator: "\n"))
        #expect(view.textContainerInset.width == 40)
        #expect(view.addButtonLine(at: NSPoint(x: 5, y: 30)) == nil)
    }

    /// New text (Claude edited the file) keeps the room under a line that
    /// still has its block.
    @Test func newTextKeepsTheRoomUnderABlock() throws {
        let (_, view) = makeView()
        view.setComments(comments(blocks: [2: AnyView(Color.red.frame(height: 50))]))
        var changed = lines
        changed[1].text = "let a = 10"
        view.show(changed, columns: [CodeGutterColumn(width: 30), CodeGutterColumn(width: 30)], commenting: true)
        view.setComments(comments(blocks: [2: AnyView(Color.red.frame(height: 50))]))
        let frame = try #require(view.blockFrames[2])
        let next = view.layoutManager!.lineFragmentRect(
            forGlyphAt: view.layoutManager!.glyphIndexForCharacter(at: (view.string as NSString).range(of: "}").location),
            effectiveRange: nil).minY + view.textContainerOrigin.y
        #expect(next >= frame.maxY)
    }
}

@MainActor
struct DiffReviewDraftSwitchTests {
    /// Starting another comment keeps the one being written.
    @Test func startingAnotherCommentSavesTheDraft() {
        let store = DiffReviewStore()
        let first = DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "a")
        let second = DiffLine(id: 2, kind: .added, oldNumber: nil, newNumber: 2, text: "b")
        store.startComment(root: "/r", path: "x", line: first, neighbours: .unknown)
        store.draftText = "on a"
        store.startComment(root: "/r", path: "x", line: second, neighbours: .unknown)
        #expect(store.comments(in: "/r").map(\.text) == ["on a"])
        #expect(store.draft?.lineNumber == 2 && store.draftText.isEmpty)
        // An empty draft is just dropped.
        store.startComment(root: "/r", path: "x", line: first, neighbours: .unknown)
        #expect(store.comments(in: "/r").count == 1)
    }
}

/// Look-alike lines and lines that moved: the comment stays on its own line
/// and the prompt names where that line is now.
@MainActor
struct DiffReviewReanchorTests {
    /// A file of `count` context lines; `text(n)` is line n's text.
    private func document(_ count: Int, _ text: (Int) -> String) -> DiffDocument {
        DiffDocument(lines: [DiffLine(id: 0, kind: .hunk, oldNumber: nil, newNumber: nil, text: "@@")]
            + (1...count).map { DiffLine(id: $0, kind: .context, oldNumber: $0, newNumber: $0, text: text($0)) })
    }

    /// Lines 1-60: "func fN() {" on 19 and 49, "}" on 20 and 50, code elsewhere.
    private func file(shiftedBy shift: Int) -> DiffDocument {
        document(60 + shift) { n in
            let m = n - shift
            if m <= 0 { return "inserted \(n)" }
            switch m {
            case 19: return "func first() {"
            case 49: return "func second() {"
            case 20, 50: return "}"
            default: return "code \(m)"
            }
        }
    }

    @Test func aBraceFollowsItsOwnNeighbourNotTheNearestLookAlike() {
        let before = file(shiftedBy: 0)
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 50, lineText: "}",
                                        neighbours: DiffReviewAnchor.neighbours(50, in: before), text: "x")
        #expect(comment.neighbours == .init(before: "func second() {", after: "code 51"))
        // 25 lines inserted at the top: the braces are now on 45 and 75.
        let after = file(shiftedBy: 25)
        let index = DiffReviewAnchor.lineIndex(of: comment, in: after)
        #expect(index.map { after.lines[$0].newNumber } == 75)
    }

    @Test func aBraceWhoseNeighboursChangedIsOutdatedOnceItMoved() {
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 50, lineText: "}",
                                        neighbours: .init(before: "func gone() {", after: "gone"), text: "x")
        // Still at its number: kept there.
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: file(shiftedBy: 0)) == 50)
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: file(shiftedBy: 3)) == nil)
    }

    @Test func codeLinesStillMatchWhenTheirNeighbourChanged() {
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 30, lineText: "code 30",
                                        neighbours: .init(before: "edited", after: "edited too"), text: "x")
        let doc = file(shiftedBy: 3)
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 33)
    }

    @Test func aNewDiffMovesTheNumbersTheStoreSends() {
        let store = DiffReviewStore()
        let before = file(shiftedBy: 0)
        store.startComment(root: "/r", path: "a", line: before.lines[30], neighbours: DiffReviewAnchor.neighbours(30, in: before))
        store.draftText = "on code 30"
        store.saveDraft()
        store.startComment(root: "/r", path: "a", line: before.lines[50], neighbours: DiffReviewAnchor.neighbours(50, in: before))
        store.reanchor(root: "/r", path: "a", in: file(shiftedBy: 25))
        #expect(store.comments(in: "/r").map(\.lineNumber) == [55])
        #expect(store.draft?.lineNumber == 75)
        let prompt = DiffReviewPrompt.compose(store.comments(in: "/r"), root: "/r", cwd: "/r")
        #expect(prompt.contains("a:55"))
        // Another file's diff leaves them alone.
        store.reanchor(root: "/r", path: "b", in: file(shiftedBy: 0))
        #expect(store.comments(in: "/r").map(\.lineNumber) == [55])
    }

    @Test func aLineWithANewNeighbourStaysPutOverAFarLookAlike() {
        // `@MainActor` (was line 10, after `let a = 1`) gets a doc comment
        // inserted right above it; a copy after `let a = 1` sits further down.
        let doc = document(100) { n in
            switch n {
            case 10: return "/// Doc."
            case 11: return "@MainActor"
            case 12: return "final class A {"
            case 89: return "let a = 1"
            case 90: return "@MainActor"
            case 91: return "final class Z {"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 10, lineText: "@MainActor",
                                        neighbours: .init(before: "let a = 1", after: "final class A {"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 11)
    }

    @Test func aMovedLineBeatsANearCopyWithOtherNeighbours() {
        // `return nil` (line 40, under `guard a`) moved 20 down; another
        // `return nil` (under `guard b`) now sits 2 lines from 40.
        let doc = document(100) { n in
            switch n {
            case 41: return "guard b else {"
            case 42: return "return nil"
            case 59: return "guard a else {"
            case 60: return "return nil"
            case 61: return "}"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 40, lineText: "return nil",
                                        neighbours: .init(before: "guard a else {", after: "}"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 60)
    }

    @Test func aRewrittenLineIsNotMovedOntoACopyThatSharesOnlyABrace() {
        // `return nil` + `}` rewritten to `return []`; another `return nil` + `}` far below.
        let doc = document(100) { n in
            switch n {
            case 40: return "return []"
            case 41, 81: return "}"
            case 80: return "return nil"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 40, lineText: "return nil",
                                        neighbours: .init(before: "guard a else {", after: "}"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc) == nil)
    }

    @Test func aLineWhoseNeighboursBothChangedBeatsAFarCopy() {
        let doc = document(100) { n in
            switch n {
            case 40, 80: return "reset()"
            case 79: return "let a = 1"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 40, lineText: "reset()",
                                        neighbours: .init(before: "let a = 1", after: "let b = 2"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 40)
    }

    @Test func aLogLineInsertedAboveDoesNotSendTheCommentToATwinBlock() {
        // Two similar functions; a log line lands right above the commented line.
        let doc = document(100) { n in
            switch n {
            case 20: return "let x = load()"
            case 21: return "log(x)"
            case 22: return "save(x)"
            case 23: return "}"
            case 60: return "let x = load()"
            case 61: return "save(x)"
            case 62: return "}"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 21, lineText: "save(x)",
                                        neighbours: .init(before: "let x = load()", after: "}"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 22)
    }

    @Test func neighboursStopAtAHunkHeader() {
        let doc = DiffDocument(lines: [
            DiffLine(id: 0, kind: .hunk, oldNumber: nil, newNumber: nil, text: "@@ -1,2 +1,2 @@"),
            DiffLine(id: 1, kind: .context, oldNumber: 1, newNumber: 1, text: "a"),
            DiffLine(id: 2, kind: .context, oldNumber: 2, newNumber: 2, text: "b"),
            DiffLine(id: 3, kind: .hunk, oldNumber: nil, newNumber: nil, text: "@@ -40,2 +40,2 @@"),
            DiffLine(id: 4, kind: .context, oldNumber: 40, newNumber: 40, text: "}"),
            DiffLine(id: 5, kind: .context, oldNumber: 41, newNumber: 41, text: "c"),
        ])
        #expect(DiffReviewAnchor.neighbours(4, in: doc) == .init(before: nil, after: "c"))
        #expect(DiffReviewAnchor.neighbours(2, in: doc) == .init(before: "a", after: nil))
        // An unknown neighbour never counts as a match.
        #expect(DiffReviewNeighbours.unknown.matches(.unknown) == 0)
    }

    @Test func aRewrittenLineIsOutdatedNotMovedOntoAFarCopy() {
        let doc = document(100) { n in n == 90 ? "return nil" : "code \(n)" }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 40, lineText: "return nil",
                                        neighbours: .init(before: "code 39", after: "code 41"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc) == nil)
    }

    @Test func theTopRowOfTheDiffIsAPlaceToo() {
        // A brace on the first code row: no row above, and look-alikes elsewhere.
        let doc = document(30) { n in n == 1 || n == 20 ? "}" : "code \(n)" }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 1, lineText: "}",
                                        neighbours: .init(before: nil, after: "code 2"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 1)
        let moved = document(30) { n in n == 20 ? "}" : "code \(n)" }
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: moved) == nil)
    }

    @Test func aRebuiltEditorTakesTheKeyboardBackOnlyIfItWentNowhere() {
        let store = DiffReviewStore()
        store.startComment(root: "/r", path: "a", line: DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "a"),
                           neighbours: .unknown)
        #expect(store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: false))
        let start = ContinuousClock.now
        // The focused editor was removed (its line moved): the new one takes it.
        store.editorLostFocus(now: start)
        #expect(store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: true, now: start + .milliseconds(20)))
        // The user clicked the terminal: the keyboard is there, not free.
        store.editorLostFocus(now: start)
        #expect(!store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: false, now: start + .milliseconds(20)))
        // Shown again much later (back from another tab).
        store.editorLostFocus(now: start)
        #expect(!store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: true, now: start + .seconds(5)))
        // Nothing lost: nothing taken.
        #expect(!store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: true, now: start))
        // Cancelled: forgotten.
        store.editorLostFocus(now: start)
        store.cancelDraft()
        #expect(!store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: true, now: start))
    }

    @Test func onlyTheCurrentDraftsEditorTakesTheKeyboard() {
        let store = DiffReviewStore()
        let line = DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "a")
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        let old = store.draft!.id
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        // A leftover editor of the previous draft can't use up the request.
        #expect(!store.takeFocusRequest(draftID: old, keyboardIsFree: true))
        #expect(store.takeFocusRequest(draftID: store.draft!.id, keyboardIsFree: false))
    }

    @Test func theKeyboardComesBackWithTheAppOnlyIfTheEditorHadIt() {
        let store = DiffReviewStore()
        let line = DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "a")
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        let id = store.draft!.id
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
        store.editorKeyboardWhenAppLeft(true)
        #expect(store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
        // Left without the keyboard: nothing on the way back.
        store.editorKeyboardWhenAppLeft(true)
        store.editorKeyboardWhenAppLeft(false)
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
        // Something else has the keyboard (the terminal): left alone, and forgotten.
        store.editorKeyboardWhenAppLeft(true)
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: false))
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
        // A tab picked on the way back.
        store.editorKeyboardWhenAppLeft(true)
        store.forgetKeyboardReturn()
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
        // The draft ended.
        store.editorKeyboardWhenAppLeft(true)
        store.cancelDraft()
        #expect(!store.takeKeyboardBackOnReturn(draftID: id, keyboardIsFree: true))
    }

    @Test func anOutdatedCommentSaysItsNumberIsWhereTheLineWas() {
        var new = DiffReviewComment(path: "a.swift", side: .new, lineNumber: 22, lineText: "}", text: "x")
        var old = DiffReviewComment(path: "a.swift", side: .old, lineNumber: 7, lineText: "y", text: "z")
        new.isOutdated = true
        old.isOutdated = true
        let prompt = DiffReviewPrompt.compose([new, old], root: "/r", cwd: "/r")
        #expect(prompt.contains("a.swift, was line 22 (changed since)"))
        #expect(prompt.contains("a.swift, removed line 7 (changed since)"))
    }

    @Test func reanchoringMarksAndClearsOutdated() {
        let store = DiffReviewStore()
        let doc = document(10) { n in n == 5 ? "reset()" : "code \(n)" }
        let line = doc.lines.first { $0.newNumber == 5 }!
        store.startComment(root: "/r", path: "a", line: line,
                           neighbours: DiffReviewAnchor.neighbours(doc.lines.firstIndex(of: line)!, in: doc))
        store.draftText = "x"
        store.saveDraft()
        let gone = document(10) { n in "code \(n)" }
        store.reanchor(root: "/r", path: "a", in: gone)
        #expect(store.comments(in: "/r").first?.isOutdated == true)
        store.reanchor(root: "/r", path: "a", in: doc)
        #expect(store.comments(in: "/r").first?.isOutdated == false)
        // The file left the list of changes (committed or reverted).
        store.markOutdated(root: "/r", outside: ["b"])
        #expect(store.comments(in: "/r").first?.isOutdated == true)
    }

    @Test func aBraceFollowedByABlankLineIsNotTakenByALookAlikeSharingTheBlank() {
        let doc = document(100) { n in
            switch n {
            case 50, 76: return "}"
            case 51, 77: return ""
            case 75: return "return total"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 50, lineText: "}",
                                        neighbours: .init(before: "return total", after: ""), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 76)
    }

    @Test func aMovedLineBeatsANearCopySharingOnlyItsBrace() {
        // `return nil` under `guard a` moved 25 down; another `return nil` + `}` is 2 lines from 40.
        let doc = document(100) { n in
            switch n {
            case 41: return "guard b else {"
            case 42, 65: return "return nil"
            case 43, 66: return "}"
            case 64: return "guard a else {"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 40, lineText: "return nil",
                                        neighbours: .init(before: "guard a else {", after: "}"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 65)
    }

    @Test func aFailedDiffKeepsCommentsAsTheyWere() {
        let store = DiffReviewStore()
        let doc = document(10) { n in n == 5 ? "reset()" : "code \(n)" }
        let line = doc.lines.first { $0.newNumber == 5 }!
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        store.draftText = "x"
        store.saveDraft()
        store.reanchor(root: "/r", path: "a", in: DiffDocument(lines: []))
        #expect(store.comments(in: "/r").first?.isOutdated == false)
        var cut = document(3) { n in "code \(n)" }
        cut.isTruncated = true
        store.reanchor(root: "/r", path: "a", in: cut)
        #expect(store.comments(in: "/r").first?.isOutdated == false)
        store.reanchor(root: "/r", path: "a", in: DiffDocument(lines: [], isBinary: true))
        #expect(store.comments(in: "/r").first?.isOutdated == true)
    }

    @Test func aBraceMovedFarWithItsNeighboursBeatsALookAlikeAtItsOldNumber() {
        // `}` commented at 50; 25 lines inserted above put another `}` at 50.
        let doc = document(100) { n in
            switch n {
            case 50, 76: return "}"
            case 75: return "func second() {"
            case 77: return "let tail = 1"
            default: return "code \(n)"
            }
        }
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 50, lineText: "}",
                                        neighbours: .init(before: "func second() {", after: "let tail = 1"), text: "x")
        #expect(DiffReviewAnchor.lineIndex(of: comment, in: doc).map { doc.lines[$0].newNumber } == 76)
    }

    @Test func eachStartedDraftIsANewEditor() {
        let store = DiffReviewStore()
        let line = DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "a")
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        let first = store.draft?.id
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        #expect(store.draft?.id != first)
        // A draft whose line moved keeps its editor.
        let id = store.draft?.id
        store.reanchor(root: "/r", path: "a", in: DiffDocument(lines: [
            DiffLine(id: 0, kind: .added, oldNumber: nil, newNumber: 1, text: "new"),
            DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 2, text: "a"),
        ]))
        #expect(store.draft?.lineNumber == 2 && store.draft?.id == id)
    }

    @Test func onlyAStartedDraftAsksForTheKeyboard() {
        let store = DiffReviewStore()
        #expect(!store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: true))
        let line = DiffLine(id: 1, kind: .added, oldNumber: nil, newNumber: 1, text: "a")
        store.startComment(root: "/r", path: "a", line: line, neighbours: .unknown)
        #expect(store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: false))
        // The editor rebuilt later (the diff changed) does not take it again.
        #expect(!store.takeFocusRequest(draftID: store.draft?.id ?? UUID(), keyboardIsFree: false))
    }

    @Test func aBlankLineIsNamedInThePrompt() {
        let comment = DiffReviewComment(path: "a", side: .new, lineNumber: 4, lineText: "   ", text: "Drop it.")
        #expect(DiffReviewPrompt.compose([comment], root: "/r", cwd: "/r").contains("   > (blank line)\n   Drop it."))
    }
}
