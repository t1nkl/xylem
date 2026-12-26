//
//  DiffReview.swift
//  Xylem
//
//  Review comments on diff lines in the Changes drawer, sent to Claude as
//  one prompt. A comment is anchored by its file, side, line number and
//  the line's text - not by a row of one parse: the drawer re-reads the
//  diff whenever the file changes (Claude editing it is the normal case),
//  so the comment finds its line again in each new diff, or shows as
//  outdated and is still sent with the line it quoted.
//

import Foundation

/// One review comment on a diff line.
nonisolated struct DiffReviewComment: Identifiable, Equatable, Sendable {
    /// Which file version the line number counts in: a removed line exists
    /// only in the old file, the rest in the new one.
    enum Side: Equatable, Sendable { case old, new }

    let id: UUID
    /// The file, relative to the repository root (as `GitFileChange.path`).
    let path: String
    let side: Side
    /// Where the line was last found (moved as lines above it change).
    var lineNumber: Int
    /// The line's text when the comment was made (quoted in the prompt).
    let lineText: String
    /// The rows around it when last found: tell apart lines with the same
    /// text (`}`, blank lines, repeated calls).
    var neighbours: DiffReviewNeighbours
    var text: String
    /// Not found in the file's latest diff (rewritten, or the file is no
    /// longer changed): `lineNumber` is where it was, not where it is.
    var isOutdated = false

    init(id: UUID = UUID(), path: String, side: Side, lineNumber: Int, lineText: String,
         neighbours: DiffReviewNeighbours = .unknown, text: String) {
        self.id = id
        self.path = path
        self.side = side
        self.lineNumber = lineNumber
        self.lineText = lineText
        self.neighbours = neighbours
        self.text = text
    }

    /// The anchor of a comment made on `line`; nil for hunk headers and notes.
    static func anchor(of line: DiffLine) -> (side: Side, number: Int)? {
        switch line.kind {
        case .removed: line.oldNumber.map { (.old, $0) }
        case .added, .context: line.newNumber.map { (.new, $0) }
        case .hunk, .note: nil
        }
    }
}

/// The texts of the diff rows right above and below a line, within its
/// hunk; nil where there is none (a hunk's edge: the row across a hunk
/// header is not the file's next line).
nonisolated struct DiffReviewNeighbours: Equatable, Sendable {
    var before: String?
    var after: String?

    static let unknown = DiffReviewNeighbours(before: nil, after: nil)

    /// How many known neighbours of `self` read the same in `other` (0-2);
    /// `meaningful`: only those with a letter or digit (a `}` or blank line
    /// next to a line says little about where it is).
    func matches(_ other: DiffReviewNeighbours, meaningful: Bool = false) -> Int {
        func same(_ mine: String?, _ theirs: String?) -> Bool {
            guard let mine, mine == theirs else { return false }
            return !meaningful || !DiffReviewAnchor.isTrivial(mine)
        }
        return (same(before, other.before) ? 1 : 0) + (same(after, other.after) ? 1 : 0)
    }
}

nonisolated enum DiffReviewAnchor {
    /// A line whose neighbours changed is still taken this close to its
    /// last number (lines inserted right around it); further away it needs
    /// a neighbour with a letter or digit that reads the same.
    static let nearbyLines = 5
    /// What a neighbour that no longer matches costs, in lines of distance.
    static let neighbourCost = 10
    /// What a changed `}` or blank neighbour costs: it tells less, but
    /// still tells a line from a copy.
    static let trivialNeighbourCost = 5
    /// Distance counts up to this: a line moved far with its neighbours
    /// beats a copy near its old number with a changed neighbour, and the
    /// line itself one row away with a new row above ties a far twin block
    /// (then the nearer wins).
    static let distanceCap = neighbourCost + 1

    /// The row of `document` a comment belongs to, among the lines with its
    /// side and text. Only neighbours with a letter or digit count (a `}` or
    /// blank line next to a line says nothing about where it is).
    ///
    /// A line counts when such a neighbour still matches (lines were added or
    /// removed: any distance) or it is within `nearbyLines` of the last
    /// number. A line without letters or digits (`}`, blank) has look-alikes
    /// everywhere: it counts only at its exact number, and the one with the
    /// most matching neighbours wins, then the nearest. Any other line: the
    /// cheapest wins, its distance (capped at `distanceCap`) plus what its
    /// changed neighbours cost, then the nearest - the line itself with a
    /// new row above beats a far twin block, a moved line with its
    /// neighbours beats a near copy without them.
    /// Nil when the line is gone (the comment is outdated): a rewritten line
    /// is not moved onto a far copy that shares only a `}` with it.
    static func lineIndex(of comment: DiffReviewComment, in document: DiffDocument) -> Int? {
        let trivial = isTrivial(comment.lineText)
        let near = trivial ? 0 : nearbyLines
        var best: (index: Int, rank: Int, distance: Int)?
        for (index, line) in document.lines.enumerated() {
            guard let anchor = DiffReviewComment.anchor(of: line), anchor.side == comment.side,
                  line.text == comment.lineText else { continue }
            let around = neighbours(index, in: document)
            let matches = comment.neighbours.matches(around, meaningful: true)
            let distance = abs(anchor.number - comment.lineNumber)
            guard matches > 0 || distance <= near else { continue }
            // Lower is better.
            let rank = trivial ? -matches : min(distance, distanceCap) + changeCost(comment.neighbours, around)
            if let current = best, current.rank < rank || current.rank == rank && current.distance <= distance {
                continue
            }
            best = (index, rank, distance)
        }
        return best?.index
    }

    /// What the neighbours that no longer match cost (an unknown one never
    /// matches).
    private static func changeCost(_ was: DiffReviewNeighbours, _ now: DiffReviewNeighbours) -> Int {
        func cost(_ mine: String?, _ theirs: String?) -> Int {
            guard let mine else { return neighbourCost }
            if mine == theirs { return 0 }
            return isTrivial(mine) ? trivialNeighbourCost : neighbourCost
        }
        return cost(was.before, now.before) + cost(was.after, now.after)
    }

    /// The rows right around row `index` within its hunk.
    static func neighbours(_ index: Int, in document: DiffDocument) -> DiffReviewNeighbours {
        func text(at row: Int) -> String? {
            guard document.lines.indices.contains(row) else { return nil }
            let line = document.lines[row]
            return line.kind == .hunk || line.kind == .note ? nil : line.text
        }
        return DiffReviewNeighbours(before: text(at: index - 1), after: text(at: index + 1))
    }

    /// A line with no letter or digit: `}`, `)`, a blank line.
    static func isTrivial(_ text: String) -> Bool {
        !text.unicodeScalars.contains { CharacterSet.alphanumerics.contains($0) }
    }

    /// Every comment of one file placed on its row; the rest are outdated.
    static func place(_ comments: [DiffReviewComment], in document: DiffDocument)
        -> (byLine: [Int: [DiffReviewComment]], outdated: [DiffReviewComment]) {
        var byLine: [Int: [DiffReviewComment]] = [:]
        var outdated: [DiffReviewComment] = []
        for comment in comments {
            if let index = lineIndex(of: comment, in: document) {
                byLine[index, default: []].append(comment)
            } else {
                outdated.append(comment)
            }
        }
        return (byLine, outdated)
    }
}

nonisolated enum DiffReviewPrompt {
    /// A quoted line longer than this is cut (minified code).
    static let maxQuotedLength = 200

    /// The prompt for `comments`, in file then line order. Paths are given
    /// from Claude's working folder `cwd` when the file is inside it, else
    /// absolute. Free of control characters except the line breaks it adds
    /// itself (and the ones typed in a comment), so it can go into the
    /// terminal as one bracketed paste: an ESC inside a quoted line could
    /// otherwise end the paste and act as keys.
    static func compose(_ comments: [DiffReviewComment], root: String, cwd: String?) -> String {
        let ordered = comments.enumerated().sorted { a, b in
            if a.element.path != b.element.path { return a.element.path < b.element.path }
            if a.element.lineNumber != b.element.lineNumber { return a.element.lineNumber < b.element.lineNumber }
            return a.offset < b.offset
        }.map(\.element)
        var out = ordered.count == 1
            ? "Please address my review comment on the current changes:\n"
            : "Please address my review comments on the current changes:\n"
        for (number, comment) in ordered.enumerated() {
            let path = displayPath(comment.path, root: root, cwd: cwd)
            let place = switch (comment.side, comment.isOutdated) {
            case (.old, false): "\(path), removed line \(comment.lineNumber)"
            case (.new, false): "\(path):\(comment.lineNumber)"
            case (.old, true): "\(path), removed line \(comment.lineNumber) (changed since)"
            case (.new, true): "\(path), was line \(comment.lineNumber) (changed since)"
            }
            out += "\n\(number + 1). \(sanitizeLine(place))\n"
            let quoted = sanitizeLine(comment.lineText).trimmingCharacters(in: .whitespaces)
            out += quoted.isEmpty ? "   > (blank line)\n" : "   > \(cut(quoted))\n"
            for line in sanitizeText(comment.text).split(separator: "\n", omittingEmptySubsequences: false) {
                out += "   \(line)\n"
            }
        }
        return out.trimmingCharacters(in: .newlines)
    }

    /// `path` (relative to `root`) as Claude in `cwd` should read it.
    static func displayPath(_ path: String, root: String, cwd: String?) -> String {
        let absolute = (root as NSString).appendingPathComponent(path)
        guard let cwd else { return absolute }
        let base = cwd.hasSuffix("/") ? String(cwd.dropLast()) : cwd
        let rootBase = root.hasSuffix("/") ? String(root.dropLast()) : root
        // The usual case, also when git reports a resolved root
        // (`/private/tmp/…`) for a cwd spelled `/tmp/…`.
        if base == rootBase || (base as NSString).resolvingSymlinksInPath == (rootBase as NSString).resolvingSymlinksInPath {
            return path
        }
        let resolvedBase = (base as NSString).resolvingSymlinksInPath
        let resolvedFile = (absolute as NSString).resolvingSymlinksInPath
        if resolvedFile.hasPrefix(resolvedBase + "/") { return String(resolvedFile.dropFirst(resolvedBase.count + 1)) }
        return absolute
    }

    /// One line: every control character dropped, tabs as spaces.
    static func sanitizeLine(_ text: String) -> String {
        String(String.UnicodeScalarView(text.unicodeScalars.compactMap { scalar -> [Unicode.Scalar]? in
            if scalar == "\t" { return [" ", " ", " ", " "] }
            return isControl(scalar) ? nil : [scalar]
        }.joined()))
    }

    /// Typed text: line breaks kept (CR / CRLF as LF), other control
    /// characters dropped, tabs as spaces, blank lines at the ends trimmed.
    static func sanitizeText(_ text: String) -> String {
        let unified = text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        return unified.split(separator: "\n", omittingEmptySubsequences: false)
            .map { sanitizeLine(String($0)) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
            // Line and paragraph separators break a line like LF.
            || scalar.value == 0x2028 || scalar.value == 0x2029
    }

    private static func cut(_ text: String) -> String {
        text.count > maxQuotedLength ? String(text.prefix(maxQuotedLength)) + "…" : text
    }
}
