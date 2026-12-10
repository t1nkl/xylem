//
//  ClosedTabsAndGroupingTests.swift
//  XylemTests
//
//  Reopen Closed Tab (a closed tab is held, running, for a minute) and
//  Group Tabs by Status (the sidebar's sections).
//

import Testing
import Foundation

@MainActor
struct ClosedTabsAndGroupingTests {

    // MARK: - ClosedTabStack

    private let t0 = Date(timeIntervalSince1970: 1_000_000)

    @Test func popsTheNewestFirst() {
        var stack = ClosedTabStack<String>()
        _ = stack.push("a", index: 0, at: t0)
        _ = stack.push("b", index: 3, at: t0.addingTimeInterval(1))
        #expect(stack.pop(now: t0.addingTimeInterval(2))?.item == "b")
        #expect(stack.pop(now: t0.addingTimeInterval(2))?.item == "a")
        #expect(stack.pop(now: t0.addingTimeInterval(2)) == nil)
        #expect(stack.isEmpty)
    }

    @Test func aTabIsHeldForAMinuteOnly() {
        var stack = ClosedTabStack<String>()
        _ = stack.push("a", index: 0, at: t0)
        #expect(ClosedTabStack<String>.holdDuration == 60)
        #expect(stack.removeExpired(now: t0.addingTimeInterval(59)).isEmpty)
        #expect(stack.removeExpired(now: t0.addingTimeInterval(60)) == ["a"])
        #expect(stack.isEmpty)

        _ = stack.push("b", index: 0, at: t0)
        // Past its hold, pop gives nothing (and leaves it for the release).
        #expect(stack.pop(now: t0.addingTimeInterval(61)) == nil)
        #expect(!stack.isEmpty)
    }

    @Test func pastTheCapacityTheOldestIsLetGo() {
        var stack = ClosedTabStack<Int>()
        let capacity = ClosedTabStack<Int>.capacity
        var released: [Int] = []
        for n in 0..<(capacity + 2) { released += stack.push(n, index: 0, at: t0) }
        #expect(released == [0, 1])
        #expect(stack.entries.count == capacity)
        #expect(stack.entries.first?.item == 2)
    }

    @Test func tabsClosedTogetherComeBackInTheirOldPlaces() {
        // [A, B, K, C], keeping K: A, B and C close together.
        var stack = ClosedTabStack<String>()
        _ = stack.push(closedTogether: [(item: "A", index: 0), (item: "B", index: 1), (item: "C", index: 3)], at: t0)
        var list = ["K"]
        while let entry = stack.pop(now: t0) {
            list.insert(entry.item, at: min(entry.index, list.count))
        }
        #expect(list == ["A", "B", "K", "C"])
    }

    @Test func removeTakesOutTheMatchingEntry() {
        var stack = ClosedTabStack<String>()
        _ = stack.push("a", index: 0, at: t0)
        _ = stack.push("b", index: 1, at: t0)
        #expect(stack.remove(where: { $0 == "a" })?.item == "a")
        #expect(stack.entries.map(\.item) == ["b"])
        #expect(stack.remove(where: { $0 == "x" }) == nil)
    }

    // MARK: - TabStatusGroup

    @Test func groupRule() {
        typealias S = TabStatusGroup.Signals
        #expect(TabStatusGroup.of(S(needsAttention: true, state: .finished)) == .needsYou)
        #expect(TabStatusGroup.of(S(state: .needsInput(message: nil))) == .needsYou)
        // A finished tab once seen is idle, unless it is still kept (active since).
        #expect(TabStatusGroup.of(S(state: .finished)) == .idle)
        #expect(TabStatusGroup.of(S(keepsNeedsYou: true, state: .finished)) == .needsYou)
        #expect(TabStatusGroup.of(S(state: .failed(error: nil, message: nil))) == .idle)
        #expect(TabStatusGroup.of(S(state: .working, isBusy: true)) == .working)
        // No hooks: the transcript-mtime busy flag alone.
        #expect(TabStatusGroup.of(S(isBusy: true)) == .working)
        #expect(TabStatusGroup.of(S(state: .idle)) == .idle)
        #expect(TabStatusGroup.of(S(state: .notRunning)) == .idle)
        #expect(TabStatusGroup.of(S()) == .idle)
    }

    @Test func aTabThatNeededYouStaysThereWhileItIsOpen() {
        let fin = ClaudeTabState.finished
        let failed = ClaudeTabState.failed(error: "rate_limit", message: nil)
        let ask = ClaudeTabState.needsInput(message: nil)
        // Opened while marked: kept.
        #expect(TabStatusGroup.keepsNeedsYou(previous: false, hadAttention: true, from: fin, to: fin, isActive: true))
        // Finished or stopped while on screen: kept.
        #expect(TabStatusGroup.keepsNeedsYou(previous: false, hadAttention: false, from: .working, to: fin, isActive: true))
        #expect(TabStatusGroup.keepsNeedsYou(previous: false, hadAttention: false, from: .working, to: failed, isActive: true))
        // Kept while nothing changes.
        #expect(TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: fin, to: fin, isActive: true))
        #expect(TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: ask, to: ask, isActive: true))
        // A tab finished long ago and merely clicked: not moved into Needs You.
        #expect(!TabStatusGroup.keepsNeedsYou(previous: false, hadAttention: false, from: fin, to: fin, isActive: true))
        // Let go: another tab active, a new turn, Claude exits.
        #expect(!TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: fin, to: fin, isActive: false))
        #expect(!TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: fin, to: .working, isActive: true))
        #expect(!TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: fin, to: .notRunning, isActive: true))
        #expect(!TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: fin, to: .idle, isActive: true))
        #expect(!TabStatusGroup.keepsNeedsYou(previous: true, hadAttention: false, from: fin, to: nil, isActive: true))
    }

    @Test func sectionsKeepListOrderAndDropEmptyOnes() {
        let items: [(String, TabStatusGroup)] = [("a", .idle), ("b", .working), ("c", .needsYou),
                                                 ("d", .idle), ("e", .needsYou)]
        let sections = TabStatusGroup.sections(items) { $0.1 }
        #expect(sections.map(\.group) == [.needsYou, .working, .idle])
        #expect(sections.map { $0.items.map(\.0) } == [["c", "e"], ["b"], ["a", "d"]])
        let noWork = TabStatusGroup.sections([("a", TabStatusGroup.idle)]) { $0.1 }
        #expect(noWork.map(\.group) == [.idle])
    }

    @Test func aDragInsideASectionMovesTheTabInTheWholeList() {
        let list = ["a", "b", "c", "d", "e"]
        let idle = ["a", "c", "e"]   // b, d are in other sections
        // e dragged to the top of its section: before a.
        let up = TabStatusGroup.listMove(in: list, section: idle, offsets: [2], destination: 0)
        #expect(up?.offsets == [4] && up?.destination == 0)
        // a dragged to the end of its section: right after e.
        let down = TabStatusGroup.listMove(in: list, section: idle, offsets: [0], destination: 3)
        #expect(down?.offsets == [0] && down?.destination == 5)
        // a dragged between c and e: before e.
        let middle = TabStatusGroup.listMove(in: list, section: idle, offsets: [0], destination: 2)
        #expect(middle?.offsets == [0] && middle?.destination == 4)
        #expect(TabStatusGroup.listMove(in: list, section: idle, offsets: [5], destination: 0) == nil)
        #expect(TabStatusGroup.listMove(in: list, section: idle, offsets: [0], destination: 9) == nil)

        // Applied the way TabsViewModel.moveTabs applies List moves.
        func apply(_ move: (offsets: IndexSet, destination: Int)?) -> [String] {
            guard let move else { return list }
            let moved = move.offsets.map { list[$0] }
            var rest = list
            for index in move.offsets.sorted(by: >) { rest.remove(at: index) }
            rest.insert(contentsOf: moved, at: move.destination - move.offsets.filter { $0 < move.destination }.count)
            return rest
        }
        #expect(apply(up) == ["e", "a", "b", "c", "d"])
        #expect(apply(down) == ["b", "c", "d", "e", "a"])
        #expect(apply(middle) == ["b", "c", "d", "a", "e"])
    }

    // MARK: - Tracker: Needs You kept while open; a held tab's memory

    private func write(_ json: String, tab: UUID, in dir: URL, at time: Date) throws {
        let url = ClaudeHookBridge.eventFile(forTab: tab, in: dir)
        try Data(json.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: time], ofItemAtPath: url.path)
    }

    @Test func trackerKeepsAnOpenedTabInNeedsYouUntilTheUserLeaves() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xylem-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let factory = TerminalSessionFactory(autoStartClaude: { false })
        let a = TerminalTab(id: UUID(), title: "a", state: .session(factory.makeSession(tabID: UUID(), title: "a", directory: "/tmp")))
        let b = TerminalTab(id: UUID(), title: "b", state: .session(factory.makeSession(tabID: UUID(), title: "b", directory: "/tmp")))
        defer { a.session?.close(); b.session?.close() }
        a.session?.start(); b.session?.start()
        a.claudeSessionID = "A"
        let tracker = ClaudeTabStateTracker(eventsDirectory: dir, notifier: FakeNotifier(), hooksInstalled: true,
                                            rememberVersion: { _ in }, accountConfigFile: { nil })
        let start = Date()
        try write(#"{"hook_event_name":"Stop","session_id":"A"}"#, tab: a.id, in: dir, at: start.addingTimeInterval(1))
        // Finished while b is on screen: marked.
        await tracker.refresh(tabs: [a, b], activeTabID: b.id, appIsActive: true, now: start.addingTimeInterval(3))
        #expect(a.needsAttention)
        #expect(TabStatusGroup.of(a.statusGroupSignals) == .needsYou)
        // Opened: the mark goes, the row stays in Needs You.
        tracker.markSeen(a)
        #expect(!a.needsAttention && a.keepsNeedsYou)
        await tracker.refresh(tabs: [a, b], activeTabID: a.id, appIsActive: true, now: start.addingTimeInterval(4))
        #expect(TabStatusGroup.of(a.statusGroupSignals) == .needsYou)
        // Another app in front: still the active tab, still kept.
        await tracker.refresh(tabs: [a, b], activeTabID: a.id, appIsActive: false, now: start.addingTimeInterval(5))
        #expect(a.keepsNeedsYou)
        // The user moves on: idle.
        await tracker.refresh(tabs: [a, b], activeTabID: b.id, appIsActive: true, now: start.addingTimeInterval(6))
        #expect(TabStatusGroup.of(a.statusGroupSignals) == .idle)
        // Clicked again later: no jump back into Needs You.
        await tracker.refresh(tabs: [a, b], activeTabID: a.id, appIsActive: true, now: start.addingTimeInterval(7))
        #expect(TabStatusGroup.of(a.statusGroupSignals) == .idle)
    }

    @Test func aHeldTabIsNotAnnouncedAgainWhenReopened() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xylem-events-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let factory = TerminalSessionFactory(autoStartClaude: { false })
        let a = TerminalTab(id: UUID(), title: "a", state: .session(factory.makeSession(tabID: UUID(), title: "a", directory: "/tmp")))
        let b = TerminalTab(id: UUID(), title: "b", state: .session(factory.makeSession(tabID: UUID(), title: "b", directory: "/tmp")))
        defer { a.session?.close(); b.session?.close() }
        a.session?.start(); b.session?.start()
        a.claudeSessionID = "A"
        let notifier = FakeNotifier()
        let tracker = ClaudeTabStateTracker(eventsDirectory: dir, notifier: notifier, hooksInstalled: true,
                                            rememberVersion: { _ in }, accountConfigFile: { nil })
        let start = Date()
        try write(#"{"hook_event_name":"Stop","session_id":"A"}"#, tab: a.id, in: dir, at: start.addingTimeInterval(1))
        for t in [3.0, 6, 7] {
            await tracker.refresh(tabs: [a, b], activeTabID: b.id, appIsActive: true, now: start.addingTimeInterval(t))
        }
        #expect(notifier.announced.count == 1)
        // Closed (held) for a while, then reopened in the background.
        for t in [8.0, 20, 40] {
            await tracker.refresh(tabs: [b], heldTabIDs: [a.id], activeTabID: b.id, appIsActive: true,
                                  now: start.addingTimeInterval(t))
        }
        for t in [41.0, 44, 46] {
            await tracker.refresh(tabs: [a, b], activeTabID: b.id, appIsActive: true, now: start.addingTimeInterval(t))
        }
        #expect(notifier.announced.count == 1)
        #expect(FileManager.default.fileExists(atPath: ClaudeHookBridge.eventFile(forTab: a.id, in: dir).path))
    }

    // MARK: - TabsViewModel: close, hold, reopen

    final class StubStore: TabsStateStoring {
        var seed: PersistedTabsState?
        func load() -> PersistedTabsState? { seed }
        var saved: [PersistedTabsState] = []
        func save(_ state: PersistedTabsState) { saved.append(state) }
    }

    private static let shellOnly = TerminalSessionFactory(autoStartClaude: { false })

    private func model(_ count: Int) -> TabsViewModel {
        let store = StubStore()
        store.seed = PersistedTabsState(
            tabs: (0..<count).map { PersistedTab(id: UUID(), title: "t\($0)", workingDirectory: "/tmp") },
            activeTabID: nil
        )
        return TabsViewModel(store: store, sessionFactory: Self.shellOnly)
    }

    private func closeAll(_ vm: TabsViewModel) {
        for tab in vm.hostedTabs { tab.session?.close() }
    }

    @Test func aClosedTabKeepsRunningAndComesBackAsItWas() throws {
        let vm = model(3)
        defer { closeAll(vm) }
        let closed = vm.tabs[1]
        vm.select(closed.id)
        let session = try #require(closed.session)
        #expect(session.isStarted)

        vm.closeTab(closed.id)
        #expect(vm.tabs.map(\.id) == [vm.tabs[0].id, vm.tabs[1].id])
        #expect(!vm.tabs.contains { $0.id == closed.id })
        #expect(!session.isClosed)                 // still running, held
        #expect(closed.session === session)
        #expect(vm.hostedTabs.contains { $0.id == closed.id })
        #expect(!vm.closedTabs.isEmpty)

        #expect(vm.reopenClosedTab())
        #expect(vm.tabs[1] === closed)             // its old place
        #expect(vm.activeTabID == closed.id)
        #expect(closed.session === session && !session.isClosed)
        #expect(vm.closedTabs.isEmpty)
        #expect(!vm.reopenClosedTab())
    }

    @Test func aHeldTabIsLetGoAfterItsMinute() throws {
        let vm = model(2)
        defer { closeAll(vm) }
        var clock = Date()
        vm.now = { clock }
        let closed = vm.tabs[1]
        let session = try #require(closed.session)
        vm.closeTab(closed.id)
        clock = clock.addingTimeInterval(61)
        #expect(!vm.reopenClosedTab())             // too late: released instead
        #expect(session.isClosed)
        #expect(closed.session == nil)
        #expect(vm.closedTabs.isEmpty)
        #expect(!vm.hostedTabs.contains { $0.id == closed.id })
    }

    @Test func closeOtherTabsThenReopeningRestoresTheList() {
        let vm = model(4)
        defer { closeAll(vm) }
        let order = vm.tabs.map(\.id)
        vm.closeOtherTabs(keeping: order[2])
        #expect(vm.tabs.map(\.id) == [order[2]])
        while vm.reopenClosedTab() {}
        #expect(vm.tabs.map(\.id) == order)
    }

    @Test func aPickerIsNotHeld() {
        let vm = model(1)
        defer { closeAll(vm) }
        let picker = vm.appendPickerTab()
        vm.closeTab(picker.id)
        #expect(vm.closedTabs.isEmpty)
        #expect(!vm.hostedTabs.contains { $0.id == picker.id })
    }

    @Test func aHeldTabsSessionStaysBoundAndIsReopenedWhenAskedForAgain() {
        let vm = model(2)
        defer { closeAll(vm) }
        let closed = vm.tabs[1]
        closed.claudeSessionID = "held-session"
        vm.closeTab(closed.id)
        // Its claude still writes to the session: nothing else may take it.
        #expect(vm.boundSessionIDs().contains("held-session"))
        let session = ClaudeSession(id: "held-session", projectID: "-tmp", projectPath: "/tmp", title: "x",
                                    lastModified: Date(), fileURL: URL(fileURLWithPath: "/dev/null"))
        let resumed = vm.resumeSession(session)
        #expect(resumed === closed)
        #expect(vm.tabs.contains { $0 === closed })
        #expect(vm.tabs.count == 2)
        #expect(vm.closedTabs.isEmpty)
    }

    @Test func openingAHeldTabsFolderBringsTheTabBack() {
        let vm = model(1)
        defer { closeAll(vm) }
        let other = vm.openDirectory("/usr")
        vm.closeTab(other.id)
        #expect(vm.tabs.count == 1)
        let reopened = vm.openDirectory("/usr")
        #expect(reopened === other)
        #expect(vm.tabs.count == 2)
        #expect(vm.activeTabID == other.id)
    }

    @Test func aTabClosedWhileItsStartWaitsStartsOnlyWhenReopened() async throws {
        var factory = TerminalSessionFactory(autoStartClaude: { true }, claudeBinaryPath: { "/usr/bin/true" },
                                             continueLastSession: { true })
        factory.hookSettingsPath = { nil }
        factory.sessionExists = { _, _ in true }
        factory.isSessionOpenElsewhere = { _ in false }
        let store = StubStore()
        store.seed = PersistedTabsState(
            tabs: [PersistedTab(id: UUID(), title: "a", workingDirectory: "/tmp", claudeSessionID: "s-a"),
                   PersistedTab(id: UUID(), title: "b", workingDirectory: "/tmp", claudeSessionID: "s-b")],
            activeTabID: nil
        )
        let vm = TabsViewModel(store: store, sessionFactory: factory)
        defer { closeAll(vm) }
        let tab = vm.tabs[0]
        let session = try #require(tab.session)
        let pending = try #require(vm.pendingStarts[tab.id])
        vm.closeTab(tab.id)
        await pending.value
        #expect(!session.isStarted)            // closed: no claude for a closed tab
        #expect(vm.reopenClosedTab())
        await vm.pendingStarts[tab.id]?.value
        #expect(session.isStarted)             // shown again: starts
    }

    @Test func aStepInTheTopBarStaysInsideTheTabsGroup() {
        let vm = model(4)
        defer { closeAll(vm) }
        let ids = vm.tabs.map(\.id)
        vm.tabs[1].isBusy = true                // [idle, working, idle, idle]
        // The first idle tab one step right: past the next idle tab, over the working one.
        #expect(vm.moveTabWithinStatusGroup(ids[0], by: 1))
        #expect(vm.tabs.map(\.id) == [ids[1], ids[2], ids[0], ids[3]])
        #expect(vm.moveTabWithinStatusGroup(ids[0], by: -1))
        #expect(vm.tabs.map(\.id) == [ids[1], ids[0], ids[2], ids[3]])
        // Edges of the group: nothing moves.
        #expect(!vm.moveTabWithinStatusGroup(ids[1], by: 1))   // the only working tab
        #expect(!vm.moveTabWithinStatusGroup(ids[0], by: -1))  // first idle tab
        #expect(!vm.moveTabWithinStatusGroup(ids[3], by: 1))
    }

    @Test func pickingAHeldTabsFolderOnTheNewTabScreenBringsItBack() {
        let vm = model(1)
        defer { closeAll(vm) }
        let held = vm.openDirectory("/usr")
        vm.closeTab(held.id)
        let picker = vm.appendPickerTab()
        vm.configure(picker.id, withDirectory: "/usr")
        #expect(vm.tabs.count == 2)
        #expect(vm.tabs[1] === held)           // in the picker's place
        #expect(vm.activeTabID == held.id)
        #expect(!vm.tabs.contains { $0 === picker })
        #expect(vm.closedTabs.isEmpty)
    }

    @Test func aHeldTabIsLetGoEvenIfTheClockStepsBack() async throws {
        let vm = model(2)
        defer { closeAll(vm) }
        var clock = Date()
        vm.now = { clock }
        let closed = vm.tabs[1]
        let session = try #require(closed.session)
        vm.closeTab(closed.id)
        clock = clock.addingTimeInterval(-3600)    // clock set back an hour
        try await Task.sleep(for: .seconds(1.5))
        #expect(!session.isClosed)
        clock = clock.addingTimeInterval(3600 + 61)
        try await Task.sleep(for: .seconds(1.5))   // the next check lets it go
        #expect(session.isClosed)
    }

    @Test func leavingATabLetsItsNeedsYouPlaceGoAtOnce() {
        let vm = model(2)
        defer { closeAll(vm) }
        vm.select(vm.tabs[0].id)
        vm.tabs[0].keepsNeedsYou = true
        vm.select(vm.tabs[1].id)
        #expect(!vm.tabs[0].keepsNeedsYou)
    }

    @Test func numberKeysAndNextWaitingFollowTheGroupedOrder() {
        let vm = model(3)
        defer { closeAll(vm) }
        let ids = vm.tabs.map(\.id)
        vm.tabs[2].needsAttention = true
        #expect(vm.displayedTabs(groupedByStatus: false).map(\.id) == ids)
        #expect(vm.displayedTabs(groupedByStatus: true).map(\.id) == [ids[2], ids[0], ids[1]])
    }

    @Test func openingAHeldFolderFromAPickerTabTakesThePickersPlace() {
        let vm = model(1)
        defer { closeAll(vm) }
        let held = vm.openDirectory("/usr")
        vm.closeTab(held.id)
        _ = vm.appendPickerTab()
        let opened = vm.openDirectory("/usr")
        #expect(opened === held)
        #expect(vm.tabs.count == 2)
        #expect(!vm.tabs.contains { if case .picker = $0.state { return true } else { return false } })
    }

    @Test func aHeldTabBroughtBackOnTheNewTabScreenIsSaved() {
        let store = StubStore()
        store.seed = PersistedTabsState(
            tabs: [PersistedTab(id: UUID(), title: "t0", workingDirectory: "/tmp")], activeTabID: nil)
        let vm = TabsViewModel(store: store, sessionFactory: Self.shellOnly)
        defer { closeAll(vm) }
        let held = vm.openDirectory("/usr")
        vm.closeTab(held.id)
        let picker = vm.appendPickerTab()
        vm.flushPersistence()
        #expect(store.saved.last?.tabs.map(\.id) == [vm.tabs[0].id, picker.id])
        vm.configure(picker.id, withDirectory: "/usr")
        vm.flushPersistence()
        // Saved as shown: the held tab in the picker's place, no picker.
        #expect(store.saved.last?.tabs.map(\.id) == [vm.tabs[0].id, held.id])
        #expect(store.saved.last?.activeTabID == held.id)
    }

    @Test func aDragStepsWithinTheGroupsItStartedWith() {
        let vm = model(3)
        defer { closeAll(vm) }
        let ids = vm.tabs.map(\.id)
        let frozen = Dictionary(uniqueKeysWithValues: ids.map { ($0, TabStatusGroup.idle) })
        vm.tabs[1].isBusy = true               // changed group mid-drag
        // Still one group as the drag began: the step crosses tab 1.
        #expect(vm.moveTabWithinStatusGroup(ids[0], by: 1, groups: frozen))
        #expect(vm.tabs.map(\.id) == [ids[1], ids[0], ids[2]])
        // Live groups: tab 1 is Working now, so tab 0 steps past tab 2 instead.
        #expect(vm.moveTabWithinStatusGroup(ids[0], by: 1))
        #expect(vm.tabs.map(\.id) == [ids[1], ids[2], ids[0]])
    }
}
