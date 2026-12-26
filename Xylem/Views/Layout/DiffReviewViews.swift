//
//  DiffReviewViews.swift
//  Xylem
//
//  Review comments in the Changes drawer: the cards under diff lines, the
//  editor, the comments whose line left the diff, and the bar that sends
//  them all to Claude as one prompt.
//

import SwiftUI
import AppKit

/// What shows under one diff line: its comments, and the editor when the
/// comment being written belongs there.
struct DiffLineCommentsView: View {
    let comments: [DiffReviewComment]
    /// The draft whose editor shows here (taken by the parent with the
    /// placement, not read live: a host about to be removed must not build
    /// an editor for a draft that belongs elsewhere).
    let editor: UUID?
    let review: DiffReviewStore
    let root: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(comments) { comment in
                DiffCommentCard(comment: comment,
                                onEdit: { review.startEditing(comment, root: root) },
                                onDelete: { review.remove(comment.id, root: root) })
            }
            if let editor { DiffCommentEditor(review: review, draftID: editor).id(editor) }
        }
        .padding(.trailing, 4)
    }
}

struct DiffCommentCard: View {
    let comment: DiffReviewComment
    let onEdit: () -> Void
    let onDelete: () -> Void
    @State private var isHovering = false

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "text.bubble.fill")
                .font(.system(size: 11))
                .foregroundStyle(AppTheme.Colors.statusBlue)
                .padding(.top, 1)
            Text(comment.text)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Colors.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 10) {
                Button(action: onEdit) { Image(systemName: "pencil") }
                    .help("Edit Comment")
                Button(action: onDelete) { Image(systemName: "trash") }
                    .help("Delete Comment")
            }
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(AppTheme.Colors.textSecondary)
            .opacity(isHovering ? 1 : 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.Colors.panelBackgroundRaised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(AppTheme.Colors.statusBlue.opacity(0.35), lineWidth: 1))
        .contentShape(Rectangle())
        .onHover { isHovering = $0 }
        .onTapGesture(count: 2, perform: onEdit)
        // The buttons show on hover only (hidden from accessibility then):
        // the same actions by name, for VoiceOver.
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Review comment: \(comment.text)")
        .accessibilityAction(named: "Edit Comment", onEdit)
        .accessibilityAction(named: "Delete Comment", onDelete)
    }
}

struct DiffCommentEditor: View {
    @Bindable var review: DiffReviewStore
    let draftID: UUID
    @FocusState private var focused: Bool

    private var isEmpty: Bool { review.draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    private func takeKeyboard() {
        focused = true
        // A field that takes the keyboard selects all its text, so the next
        // key would replace an edited comment (or a draft whose editor was
        // rebuilt): the caret goes to the end.
        DispatchQueue.main.async {
            guard let editor = NSApp.mainWindow?.firstResponder as? NSTextView, editor.isFieldEditor else { return }
            editor.moveToEndOfDocument(nil)
        }
    }

    /// No view of the main window (the editor's; a sheet or Settings never
    /// becomes main) holds the keyboard.
    private var keyboardIsFree: Bool {
        guard let window = NSApp.mainWindow else { return false }
        return window.firstResponder == nil || window.firstResponder === window
    }

    private func hint(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10.5))
            .foregroundStyle(AppTheme.Colors.textMuted)
            .lineLimit(1)
            .fixedSize()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Comment for Claude…", text: $review.draftText, axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .lineLimit(2...8)
                .focused($focused)
                .onSubmit { review.saveDraft() }
                .onExitCommand { review.cancelDraft() }
            HStack(spacing: 10) {
                // The long hint, else the short one, else none: never cut.
                ViewThatFits(in: .horizontal) {
                    hint("Return adds · Option-Return new line · Esc cancels")
                    hint("⏎ adds · ⌥⏎ new line · esc")
                    Color.clear.frame(width: 0, height: 0)
                }
                Spacer(minLength: 6)
                Button("Cancel") { review.cancelDraft() }
                    .buttonStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundStyle(AppTheme.Colors.textSecondary)
                Button { review.saveDraft() } label: {
                    Text(review.draft?.editing == nil ? "Add Comment" : "Save")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(isEmpty ? AppTheme.Colors.textMuted : AppTheme.Colors.statusBlue,
                                    in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isEmpty && review.draft?.editing == nil)
            }
        }
        .padding(10)
        .background(AppTheme.Colors.panelBackgroundRaised, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous)
            .strokeBorder(AppTheme.Colors.statusBlue, lineWidth: 1))
        .onAppear {
            // On the next main-queue turn: a focus asked for while the view
            // is still being put in its window is dropped, and an editor this
            // one replaces has let go of the keyboard by then.
            DispatchQueue.main.async {
                guard review.takeFocusRequest(draftID: draftID, keyboardIsFree: keyboardIsFree) else { return }
                takeKeyboard()
            }
        }
        // The field drops the keyboard when the app goes to the background;
        // it comes back with the app if the editor had it (also when the
        // editor was rebuilt meanwhile).
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            review.editorKeyboardWhenAppLeft(focused)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            DispatchQueue.main.async {
                guard review.takeKeyboardBackOnReturn(draftID: draftID, keyboardIsFree: keyboardIsFree) else { return }
                takeKeyboard()
            }
        }
        // The removal is what counts (a focus change is reported when the
        // app merely goes to the background, minutes before a rebuild).
        .onDisappear { review.editorLostFocus() }
    }
}

/// Comments of the shown file whose line is no longer in its diff (the
/// file changed since): still listed, still sent with the line they quote.
struct OutdatedCommentsView: View {
    let comments: [DiffReviewComment]
    /// The draft whose editor shows here, if any (see `DiffLineCommentsView`).
    let editor: UUID?
    let review: DiffReviewStore
    let root: String
    var title: String?
    /// Name each comment's file (the list spans files).
    var showsPath = false

    /// Taller than this, the list scrolls: the code keeps its room.
    var maxHeight: CGFloat = 160
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(contentHeight, 1), maxHeight))
        .background(AppTheme.Colors.panelBackground)
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title ?? (comments.count == 1 && editor == nil ? "On a line that is no longer in the diff"
                                                              : "On lines that are no longer in the diff"))
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(AppTheme.Colors.textMuted)
            // First, so it is in view when the list scrolls.
            if let editor { DiffCommentEditor(review: review, draftID: editor).id(editor) }
            ForEach(comments) { comment in
                VStack(alignment: .leading, spacing: 3) {
                    Text((showsPath ? "\(comment.path):  " : "")
                         + DiffReviewPrompt.sanitizeLine(comment.lineText).trimmingCharacters(in: .whitespaces))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(AppTheme.Colors.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    DiffCommentCard(comment: comment,
                                    onEdit: { review.startEditing(comment, root: root) },
                                    onDelete: { review.remove(comment.id, root: root) })
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// Under the Changes drawer while the project has comments: how many,
/// Discard All, Send to Claude.
struct DiffReviewBar: View {
    let review: DiffReviewStore
    let root: String
    /// Claude's working folder (paths in the prompt are given from it).
    let directory: String?
    /// Finds every comment's line in its file's current diff (the shown
    /// file is current already; the others may have moved since).
    let refresh: () async -> Void
    /// The tab the comments go to, taken when Send is clicked.
    let target: () -> UUID?
    /// Pastes the prompt into that tab's Claude; false = nothing was sent
    /// (the comments stay).
    let send: (String, UUID) -> Bool
    @State private var sending = false

    var body: some View {
        let comments = review.comments(in: root)
        let files = Set(comments.map(\.path)).count
        HStack(spacing: 10) {
            Image(systemName: "text.bubble")
                .foregroundStyle(AppTheme.Colors.statusBlue)
            Text("\(comments.count) comment\(comments.count == 1 ? "" : "s") in \(files) file\(files == 1 ? "" : "s")")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(AppTheme.Colors.panelText)
            Spacer(minLength: 8)
            Button("Discard All") { review.clear(root: root) }
                .buttonStyle(.plain)
                .font(.system(size: 12))
                .foregroundStyle(AppTheme.Colors.textSecondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .hoverHighlight()
            Button(action: sendAll) {
                HStack(spacing: 5) {
                    Image(systemName: "paperplane.fill").font(.system(size: 10))
                    Text("Send to Claude").font(.system(size: 12, weight: .semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 11)
                .padding(.vertical, 4)
                .background(AppTheme.Colors.accent, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(sending)
            .help("Paste the comments into Claude's prompt (Return is yours to press)")
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(AppTheme.Colors.panelBackgroundRaised)
        .overlay(alignment: .top) { Rectangle().fill(AppTheme.Colors.panelBorderStrong).frame(height: 1) }
    }

    private func sendAll() {
        // A comment still being written goes too.
        if review.draft?.root == root { review.saveDraft() }
        guard !review.comments(in: root).isEmpty, let tab = target() else { NSSound.beep(); return }
        sending = true
        Task {
            await refresh()
            // And one started or edited while the diffs were read (placed
            // against the current diffs too).
            if review.draft?.root == root {
                review.saveDraft()
                await refresh()
            }
            sending = false
            let comments = review.comments(in: root)
            guard !comments.isEmpty else { return }
            if send(DiffReviewPrompt.compose(comments, root: root, cwd: directory), tab) {
                review.clear(root: root)
            }
        }
    }
}
