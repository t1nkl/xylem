//
//  TabStatusGroup.swift
//  Xylem
//
//  Group Tabs by Status: the tabs in three groups - tabs that wait for the
//  user, tabs where Claude works, the rest - each in the list's own order
//  (sidebar sections, the top bar's order). Empty groups are left out.
//  Groups are derived from the one tab order, so a tab whose status
//  changes goes back to its own place.
//

import Foundation

nonisolated enum TabStatusGroup: CaseIterable, Hashable, Sendable {
    /// Finished, asks for permission or stopped on an error, and not seen
    /// yet; or the active tab that was in that state when the user opened
    /// it (`keepsNeedsYou`: its row doesn't move the moment it is opened).
    case needsYou
    case working
    case idle

    var title: String {
        switch self {
        case .needsYou: return "Needs You"
        case .working: return "Working"
        case .idle: return "Idle"
        }
    }

    /// The facts the rule reads off a tab.
    struct Signals: Equatable, Sendable {
        var needsAttention = false
        var keepsNeedsYou = false
        var state: ClaudeTabState?
        var isBusy = false
    }

    static func of(_ signals: Signals) -> TabStatusGroup {
        if signals.needsAttention || signals.keepsNeedsYou { return .needsYou }
        // Asked, looked at, not answered yet: still the user's move.
        if case .needsInput = signals.state { return .needsYou }
        return signals.isBusy ? .working : .idle
    }

    /// `TerminalTab.keepsNeedsYou` after a state tick: the active tab that
    /// needed the user - its mark was just cleared by being seen, or Claude
    /// finished or stopped while it was on screen - stays in Needs You
    /// while it is active and its turn stays over. Leaving the tab, a new
    /// turn or Claude exiting lets go.
    static func keepsNeedsYou(previous: Bool, hadAttention: Bool, from old: ClaudeTabState?,
                              to new: ClaudeTabState?, isActive: Bool) -> Bool {
        guard isActive else { return false }
        switch new {
        case .finished, .failed:
            return previous || hadAttention || old != new
        case .needsInput:
            return previous || hadAttention
        default:
            return false
        }
    }

    /// `items` grouped in section order, each section in list order;
    /// sections without items are left out.
    static func sections<Item>(_ items: [Item], group: (Item) -> TabStatusGroup) -> [(group: TabStatusGroup, items: [Item])] {
        let keyed = items.map { (item: $0, group: group($0)) }
        return allCases.compactMap { section in
            let members = keyed.filter { $0.group == section }.map(\.item)
            return members.isEmpty ? nil : (section, members)
        }
    }

    /// A drag inside one section (`List.onMove` offsets within it) as the
    /// same move in the whole list: the dragged tabs land just before the
    /// section's tab at `destination`, or right after its last one. nil
    /// when the offsets don't fit the section.
    static func listMove<ID: Equatable>(in list: [ID], section: [ID], offsets: IndexSet,
                                        destination: Int) -> (offsets: IndexSet, destination: Int)? {
        guard !offsets.isEmpty, offsets.allSatisfy(section.indices.contains),
              (0...section.count).contains(destination)
        else { return nil }
        var mapped = IndexSet()
        for offset in offsets {
            guard let index = list.firstIndex(of: section[offset]) else { return nil }
            mapped.insert(index)
        }
        let target: Int
        if destination < section.count {
            guard let index = list.firstIndex(of: section[destination]) else { return nil }
            target = index
        } else {
            guard let last = section.last, let index = list.firstIndex(of: last) else { return nil }
            target = index + 1
        }
        return (mapped, target)
    }
}

extension TerminalTab {
    var statusGroupSignals: TabStatusGroup.Signals {
        TabStatusGroup.Signals(needsAttention: needsAttention, keepsNeedsYou: keepsNeedsYou,
                               state: claudeState, isBusy: isBusy)
    }
}
