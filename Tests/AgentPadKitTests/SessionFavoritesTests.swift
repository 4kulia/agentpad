import AppKit
import SwiftUI
import XCTest
@testable import AgentPadKit

@MainActor
final class SessionFavoritesTests: XCTestCase {
    private var root: URL!
    override func setUp() async throws { root = FileManager.default.temporaryDirectory.appendingPathComponent("favorites-\(UUID())") }
    override func tearDown() async throws { try? FileManager.default.removeItem(at: root) }

    private func record(_ id: String, agent: String = "codex", automatic: Bool = false) -> AgentSessionRecord {
        .init(agentId: agent, conversationId: id, title: "Session \(id)", cwd: URL(fileURLWithPath: "/tmp/project"),
              lastActivity: Date(timeIntervalSince1970: 1), automatic: automatic)
    }

    func testStarsPersistNewestFirstWithoutDuplicates() throws {
        let suite = "agentpad-favorites-\(UUID())", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let favorites = SessionFavorites(defaults: defaults)
        let a = SessionNameKey("claude-code", "a"), b = SessionNameKey("codex", "b"), folder = URL(fileURLWithPath: "/tmp/project")
        favorites.add(a, title: "A", folder: folder)
        favorites.add(b, title: "B", folder: folder)
        favorites.add(a, title: "A again", folder: folder)
        let reopened = SessionFavorites(defaults: defaults)
        XCTAssertEqual(reopened.items.map(\.title), ["B", "A"])
        XCTAssertEqual(reopened.items.last?.record.cwd.path, "/tmp/project")
        reopened.toggle(b, title: "B", folder: folder)
        XCTAssertEqual(SessionFavorites(defaults: defaults).items.map(\.key), [a])
        defaults.set(Data("broken".utf8), forKey: SessionFavorites.storageKey)
        XCTAssertTrue(SessionFavorites(defaults: defaults).items.isEmpty)
    }

    func testFilterStateSavedBeforeFavoritesStillDecodes() throws {
        let old = #"{"period":"week","hideAutomatic":false,"grouping":"folder"}"#
        let state = try JSONDecoder().decode(AllSessionsFilterState.self, from: Data(old.utf8))
        XCTAssertEqual(state.period, .week); XCTAssertNil(state.favoritesOnly)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(state), as: UTF8.self).contains("favorites"))
    }

    func testAllSessionsShowsOnlyStarsIncludingAutomaticAndCleanedUpOnes() async throws {
        let records = [record("plain"), record("starred"), record("automatic", automatic: true)]
        let catalog = SessionCatalog { _ in .init(records: records, scanned: 3, total: 3, skipped: 0) }
        let favorites = SessionFavorites(), folder = URL(fileURLWithPath: "/tmp/project")
        for id in ["starred", "automatic", "deleted"] { favorites.add(.init("codex", id), title: "Kept \(id)", folder: folder) }
        let model = AllSessionsModel(state: TabState(route: .allSessions), catalog: catalog,
            names: SessionNames(url: root.appendingPathComponent("names.sqlite")), favorites: favorites)
        model.visibility = { .init(channelIds: []) }
        defer { model.stop() }
        await model.start()
        try await wait { !catalog.isScanning }
        model.filters.favoritesOnly = true
        try await wait { model.result.shown == 3 }
        XCTAssertEqual(Set(model.result.items.map(\.record.conversationId)), ["starred", "automatic", "deleted"])
        model.filters.favoritesOnly = nil
        try await wait { model.result.shown == 2 }
        XCTAssertEqual(Set(model.result.items.map(\.record.conversationId)), ["starred", "plain"])
    }

    func testOpeningAFavoriteResumesItOnceThenFocusesItsTab() async throws {
        let fixture = try ClaudeResumeFixture(), store = makeTestStore(claudeProjectsRoot: fixture.root)
        defer { store.terminate() }
        store.conversationVisibility = { .init(channelIds: []) }
        let monitor = AgentMonitor(); monitor.storesProvider = { [store] }
        var focused: [UUID] = [], errors: [String?] = []
        monitor.onActivate = { focused.append($0) }
        let favorite = FavoriteSession(key: .init("claude-code", fixture.id), title: "Kept",
                                       folder: FileManager.default.temporaryDirectory.path, addedAt: Date())
        let before = store.allSessions.count
        await AllSessionsActions.activate(favorite, store: store, monitor: monitor, report: { errors.append($0) })
        XCTAssertEqual(store.allSessions.count, before + 1)
        let tab = try XCTUnwrap(store.active?.activeSession)
        XCTAssertEqual(tab.resumedConversationId ?? tab.conversationId, fixture.id)
        XCTAssertEqual(SessionFavorites.key(of: tab), favorite.key)
        await AllSessionsActions.activate(favorite, store: store, monitor: monitor, report: { errors.append($0) })
        XCTAssertEqual(store.allSessions.count, before + 1)
        XCTAssertEqual(focused, [tab.id])
        XCTAssertTrue(errors.allSatisfy { $0 == nil })
    }

    func testOpeningACodexFavoriteStartsATab() async throws {
        let store = makeTestStore(); defer { store.terminate() }
        store.conversationVisibility = { .init(channelIds: []) }
        let id = UUID().uuidString.lowercased(), before = store.allSessions.count
        var error: String?
        let favorite = FavoriteSession(key: .init("codex", id), title: "Kept", folder: FileManager.default.temporaryDirectory.path, addedAt: Date())
        await AllSessionsActions.activate(favorite, store: store, monitor: AgentMonitor(), report: { error = $0 })
        XCTAssertNil(error)
        XCTAssertEqual(store.allSessions.count, before + 1)
        XCTAssertEqual(store.active?.activeSession?.resumedConversationId ?? store.active?.activeSession?.conversationId, id)
    }

    func testAFavoriteWhoseTranscriptIsGoneExplainsItselfAndStaysListed() async throws {
        let fixture = try ClaudeResumeFixture(), store = makeTestStore(claudeProjectsRoot: fixture.root)
        defer { store.terminate() }
        store.conversationVisibility = { .init(channelIds: []) }
        let favorite = FavoriteSession(key: .init("claude-code", UUID().uuidString.lowercased()), title: "Gone", folder: "/tmp", addedAt: Date())
        let before = store.allSessions.count
        var error: String?
        await AllSessionsActions.activate(favorite, store: store, monitor: AgentMonitor(), report: { error = $0 })
        XCTAssertNotNil(error); XCTAssertEqual(store.allSessions.count, before)
    }

    func testSidebarSectionListsFiltersAndCollapsesFavorites() async throws {
        _ = NSApplication.shared
        let enhancedUI = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previousEnhancedUI = NSApp.accessibilityAttributeValue(enhancedUI)
        NSApp.accessibilitySetValue(true, forAttribute: enhancedUI)
        let team = TeamServiceTestScope(), previousTheme = AgentPadSettingsModel.testModel
        let fixture = try FoldersUIFixture(); try await fixture.start()
        defer {
            fixture.close(); team.close(); AgentPadSettingsModel.testModel = previousTheme
            NSApp.accessibilitySetValue(previousEnhancedUI, forAttribute: enhancedUI)
        }
        let favorites = SessionFavorites.shared, saved = favorites.items
        defer {
            favorites.items.forEach { favorites.remove($0.key) }
            saved.reversed().forEach { favorites.add($0.key, title: $0.title, folder: URL(fileURLWithPath: $0.folder)) }
        }
        saved.forEach { favorites.remove($0.key) }
        let sidebar = fixture.sidebar
        XCTAssertFalse(sidebar.sidebarEntries(sidebar.snapshot).contains { $0.kind == .favorites })
        favorites.add(.init("codex", "one"), title: "Fix the import preview", folder: URL(fileURLWithPath: "/tmp/atelier"))
        favorites.add(.init("claude-code", "two"), title: "Align spacing in Settings", folder: URL(fileURLWithPath: "/tmp/agentpad"))
        XCTAssertEqual(sidebar.sidebarEntries(sidebar.snapshot).first?.kind, .favorites)
        XCTAssertFalse(fixture.folders.snapshot.catalog.order.contains("favorites"))
        for dark in [false, true] {
            AgentPadSettingsModel.testModel = AgentPadSettingsModel(read: { ["appearance": ["mode": dark ? "dark" : "light"]] },
                write: { _ in }, appliesRuntimeEffects: false)
            let host = FoldersUIHost(fixture.sidebar, dark: dark); defer { host.close() }
            try await host.settle()
            XCTAssertTrue(host.labels().contains { $0.contains("Align spacing in Settings, Claude Code, not running") }, "\(host.labels().prefix(30))")
            if let output = ProcessInfo.processInfo.environment["AGENTPAD_ATTENTION_CAPTURE"] {
                try FileManager.default.createDirectory(atPath: output, withIntermediateDirectories: true)
                try host.png(URL(fileURLWithPath: output).appendingPathComponent("favorites-sidebar-\(dark ? "dark" : "light").png"))
            }
        }
        fixture.store.chatNavigation.selection = .entry("favorites")
        sidebar.handle(.down, sidebar.snapshot)
        XCTAssertEqual(fixture.store.chatNavigation.selection, .entryItem(entry: "favorites", item: "claude-code:two"))
        fixture.store.chatNavigation.query = "import"
        XCTAssertEqual(sidebar.filteredFavorites.map(\.title), ["Fix the import preview"])
        fixture.store.chatNavigation.query = ""
        fixture.store.setEntryCollapsed("favorites", true)
        XCTAssertTrue(fixture.store.chatSidebarPreferences.collapsedEntries.contains("favorites"))
    }

    func testAllSessionsNativeSnapshot() async throws {
        guard let output = ProcessInfo.processInfo.environment["AGENTPAD_ATTENTION_CAPTURE"] else { throw XCTSkip("Native snapshots are opt-in") }
        let records = ["Align spacing in Settings", "Fix the import preview", "Review sidebar variants"].enumerated().map { index, title in
            AgentSessionRecord(agentId: index == 1 ? "codex" : "claude-code", conversationId: "s\(index)", title: title,
                cwd: URL(fileURLWithPath: "/Users/demo/atelier"), lastActivity: Date().addingTimeInterval(Double(-index * 1800)))
        }
        let catalog = SessionCatalog { _ in .init(records: records, scanned: 3, total: 3, skipped: 0) }
        let favorites = SessionFavorites()
        favorites.add(records[0].nameKey, title: records[0].title, folder: records[0].cwd)
        let appearance = AgentPadSettingsModel.shared.appearanceMode
        defer { AgentPadSettingsModel.shared.appearanceMode = appearance }
        for dark in [false, true] {
            AgentPadSettingsModel.shared.appearanceMode = dark ? .dark : .light
            for only in [false, true] {
                let model = AllSessionsModel(state: TabState(route: .allSessions), catalog: catalog,
                    names: SessionNames(url: root.appendingPathComponent("names.sqlite")), favorites: favorites)
                model.visibility = { .init(channelIds: []) }
                await model.start(); try await wait { !catalog.isScanning }
                model.filters.favoritesOnly = only ? true : nil
                try await wait { model.result.shown == (only ? 1 : 3) }
                model.select(model.result.items.first)
                try await AttentionSessionsSnapshotTests().capture(
                    AllSessionsTab(model: model, autoload: false, liveSnapshot: { [] }).frame(width: 1000, height: 480),
                    output: output, name: "favorites-all-\(only ? "only" : "list")-\(dark ? "dark" : "light")", dark: dark)
                model.stop()
            }
        }
    }

    private func wait(_ condition: @escaping @MainActor () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < end else { return XCTFail("Model did not settle") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
