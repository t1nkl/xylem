//
//  DiffReviewStore.swift
//  Xylem
//
//  Review comments of the Changes drawer, per repository root, for the
//  app's run (not saved). Kept apart from the drawer's own state: switching
//  tabs or closing the drawer keeps them; sending them clears them.
//

import Foundation
import Observation

@MainActor
@Observable
final class DiffReviewStore {
    /// The comment being written (a new one, or an edited one).
    struct Draft: Equatable {
        /// Each started draft is a new editor (it takes the keyboard).
        let id = UUID()
        let root: String
        let path: String
        let side: DiffReviewComment.Side
        var lineNumber: Int
        let lineText: String
        var neighbours: DiffReviewNeighbours
        /// The comment it replaces when saved; nil = a new comment.
        let editing: UUID?

        /// As a comment, to find its line with the comment rule.
        var anchor: DiffReviewComment {
            DiffReviewComment(path: path, side: side, lineNumber: lineNumber, lineText: lineText,
                              neighbours: neighbours, text: "")
        }
    }

    private(set) var comments: [String: [DiffReviewComment]] = [:]
    /// Where the comment being written goes. Its text is a property of its
    /// own, so typing redraws only the editor, not the whole diff.
    private(set) var draft: Draft?
    var draftText = ""
    /// Set when a draft starts: only then does its editor take the keyboard
    /// (an editor rebuilt because the diff changed must not take it from
    /// the terminal).
    @ObservationIgnored private var focusRequestedFor: UUID?
    /// When an editor was last removed. An editor rebuilt because its line
    /// moved in a new diff takes the keyboard back if that was just now and
    /// no view holds the keyboard (the user didn't click the terminal).
    @ObservationIgnored private var focusLostAt: ContinuousClock.Instant?
    static let focusHandOver: Duration = .seconds(1)
    /// The editor held the keyboard when the app went to the background.
    @ObservationIgnored private var keyboardLeftWithApp = false

    func comments(in root: String) -> [DiffReviewComment] { comments[root] ?? [] }

    func comments(in root: String, path: String) -> [DiffReviewComment] {
        comments(in: root).filter { $0.path == path }
    }

    /// How many comments each file of `root` has.
    func counts(in root: String) -> [String: Int] {
        comments(in: root).reduce(into: [:]) { $0[$1.path, default: 0] += 1 }
    }

    /// Starts a new comment on `line` of `path`; hunk headers and notes take
    /// none. A comment still being written is saved first, not lost.
    /// `neighbours`: the diff rows around it.
    func startComment(root: String, path: String, line: DiffLine, neighbours: DiffReviewNeighbours) {
        guard let anchor = DiffReviewComment.anchor(of: line) else { return }
        saveDraft()
        draft = Draft(root: root, path: path, side: anchor.side, lineNumber: anchor.number,
                      lineText: line.text, neighbours: neighbours, editing: nil)
        draftText = ""
        focusRequestedFor = draft?.id
    }

    func startEditing(_ comment: DiffReviewComment, root: String) {
        saveDraft()
        draft = Draft(root: root, path: comment.path, side: comment.side, lineNumber: comment.lineNumber,
                      lineText: comment.lineText, neighbours: comment.neighbours, editing: comment.id)
        draftText = comment.text
        focusRequestedFor = draft?.id
    }

    /// Whether the editor of draft `draftID` that appears takes the
    /// keyboard: once when its draft starts, or back from the editor it
    /// replaces (`keyboardIsFree`: no view holds it, as when the focused
    /// editor was just removed). Only the current draft's editor.
    func takeFocusRequest(draftID: UUID, keyboardIsFree: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard draft?.id == draftID else { return false }
        defer { focusRequestedFor = nil; focusLostAt = nil }
        let handOver = keyboardIsFree && (focusLostAt.map { now - $0 < Self.focusHandOver } ?? false)
        return focusRequestedFor == draftID || handOver
    }

    func editorLostFocus(now: ContinuousClock.Instant = .now) {
        focusLostAt = now
    }

    /// Whether the editor held the keyboard as the app went to the background.
    func editorKeyboardWhenAppLeft(_ held: Bool) {
        keyboardLeftWithApp = held
    }

    /// The user asked for something else on the way back (a notification
    /// opened a tab): the editor doesn't take the keyboard back.
    func forgetKeyboardReturn() {
        keyboardLeftWithApp = false
    }

    /// The app is back: whether the current draft's editor takes the
    /// keyboard it held when the app left (once), and only while no view
    /// holds it (`keyboardIsFree`).
    func takeKeyboardBackOnReturn(draftID: UUID, keyboardIsFree: Bool) -> Bool {
        guard draft?.id == draftID, keyboardLeftWithApp else { return false }
        keyboardLeftWithApp = false
        return keyboardIsFree
    }

    /// A new diff of `path`: comments (and the draft) found in it take the
    /// line's current number and row above, so the prompt names the line
    /// where it is now and the next diff is matched from there.
    func reanchor(root: String, path: String, in document: DiffDocument) {
        // An empty text diff is a git that failed (a binary one has no
        // lines either, and its comments are outdated).
        guard !document.lines.isEmpty || document.isBinary else { return }
        func found(_ comment: DiffReviewComment) -> (number: Int, neighbours: DiffReviewNeighbours)? {
            guard let index = DiffReviewAnchor.lineIndex(of: comment, in: document),
                  let anchor = DiffReviewComment.anchor(of: document.lines[index]) else { return nil }
            return (anchor.number, DiffReviewAnchor.neighbours(index, in: document))
        }
        if var list = comments[root] {
            var changed = false
            for index in list.indices where list[index].path == path {
                guard let place = found(list[index]) else {
                    // Past the end of a cut diff: unknown, not changed.
                    if !document.isTruncated, !list[index].isOutdated { list[index].isOutdated = true; changed = true }
                    continue
                }
                guard place.number != list[index].lineNumber || place.neighbours != list[index].neighbours
                        || list[index].isOutdated else { continue }
                list[index].lineNumber = place.number
                list[index].neighbours = place.neighbours
                list[index].isOutdated = false
                changed = true
            }
            if changed { comments[root] = list }
        }
        if var draft, draft.root == root, draft.path == path, let place = found(draft.anchor),
           place.number != draft.lineNumber || place.neighbours != draft.neighbours {
            draft.lineNumber = place.number
            draft.neighbours = place.neighbours
            self.draft = draft
        }
    }

    /// Comments of `root` on files outside `changedPaths` (committed or
    /// reverted): their line numbers may no longer hold.
    func markOutdated(root: String, outside changedPaths: Set<String>) {
        guard var list = comments[root] else { return }
        var changed = false
        for index in list.indices where !changedPaths.contains(list[index].path) && !list[index].isOutdated {
            list[index].isOutdated = true
            changed = true
        }
        if changed { comments[root] = list }
    }

    /// Saves the draft; an empty one saves nothing (an edited comment
    /// emptied is removed).
    func saveDraft() {
        guard let draft else { return }
        self.draft = nil
        focusRequestedFor = nil
        focusLostAt = nil
        keyboardLeftWithApp = false
        let text = DiffReviewPrompt.sanitizeText(draftText)
        draftText = ""
        var list = comments[draft.root] ?? []
        if let id = draft.editing, let index = list.firstIndex(where: { $0.id == id }) {
            if text.isEmpty { list.remove(at: index) } else { list[index].text = text }
        } else if !text.isEmpty {
            list.append(DiffReviewComment(path: draft.path, side: draft.side, lineNumber: draft.lineNumber,
                                          lineText: draft.lineText, neighbours: draft.neighbours, text: text))
        }
        comments[draft.root] = list.isEmpty ? nil : list
    }

    func cancelDraft() {
        draft = nil
        draftText = ""
        focusRequestedFor = nil
        focusLostAt = nil
        keyboardLeftWithApp = false
    }

    func remove(_ id: UUID, root: String) {
        guard var list = comments[root] else { return }
        list.removeAll { $0.id == id }
        comments[root] = list.isEmpty ? nil : list
        if draft?.editing == id { cancelDraft() }
    }

    /// Drops every comment of `root` (Discard All, or after a send).
    func clear(root: String) {
        comments[root] = nil
        if draft?.root == root { cancelDraft() }
    }
}
