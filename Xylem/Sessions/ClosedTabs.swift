//
//  ClosedTabs.swift
//  Xylem
//
//  Reopen Closed Tab (⇧⌘T): a closed tab is held for `holdDuration`
//  before its programs are ended. Until then it is only out of the list -
//  its shell, claude (a running turn too) and scrollback go on - so
//  reopening brings back exactly what was closed. Newest last; at most
//  `capacity`.
//

import Foundation

nonisolated struct ClosedTabStack<Item> {
    /// How long a closed tab can be reopened.
    static var holdDuration: TimeInterval { 60 }
    /// Most held at once; past it the oldest is let go at once.
    static var capacity: Int { 20 }

    struct Entry {
        let item: Item
        /// Where the tab was in the list.
        let index: Int
        /// On the caller's clock (monotonic in the app).
        let closedAt: Date
    }

    private(set) var entries: [Entry] = []

    var isEmpty: Bool { entries.isEmpty }

    /// Holds `item`; returns what no longer fits (to be let go now).
    mutating func push(_ item: Item, index: Int, at time: Date) -> [Item] {
        entries.append(Entry(item: item, index: index, closedAt: time))
        guard entries.count > Self.capacity else { return [] }
        let overflow = entries.prefix(entries.count - Self.capacity).map(\.item)
        entries.removeFirst(entries.count - Self.capacity)
        return overflow
    }

    /// Several tabs closed at once (Close Other Tabs), pushed so that
    /// reopening them one by one puts each back at its old place: the one
    /// nearest the start of the list comes back first.
    mutating func push(closedTogether items: [(item: Item, index: Int)], at time: Date) -> [Item] {
        var overflow: [Item] = []
        for entry in items.sorted(by: { $0.index > $1.index }) {
            overflow += push(entry.item, index: entry.index, at: time)
        }
        return overflow
    }

    /// The newest tab still within its hold.
    mutating func pop(now: Date) -> Entry? {
        guard let last = entries.last, !Self.hasExpired(last, now: now) else { return nil }
        return entries.removeLast()
    }

    /// Takes out the entry `matches` picks (a held tab reopened because its
    /// folder or session was asked for again).
    mutating func remove(where matches: (Item) -> Bool) -> Entry? {
        guard let index = entries.lastIndex(where: { matches($0.item) }) else { return nil }
        return entries.remove(at: index)
    }

    /// Takes out every entry whose hold has passed.
    mutating func removeExpired(now: Date) -> [Item] {
        let expired = entries.filter { Self.hasExpired($0, now: now) }.map(\.item)
        entries.removeAll { Self.hasExpired($0, now: now) }
        return expired
    }

    static func hasExpired(_ entry: Entry, now: Date) -> Bool {
        now.timeIntervalSince(entry.closedAt) >= holdDuration
    }
}
