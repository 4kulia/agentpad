import XCTest
@testable import AgentPadKit

/// Costs that only show up after the app has been left alone for hours.
@MainActor
final class IdleCostTests: XCTestCase {
    /// The coordinator refreshes once a second. Eight idle hours used to stack
    /// 28,800 live observations, all fired by the first change afterwards.
    func testIdleRefreshesDoNotStackObservations() async throws {
        let store = makeTestStore(), ledger = AttentionLedger()
        defer { store.terminate() }
        let tab = try XCTUnwrap(store.active?.activeSession)
        let pane = try XCTUnwrap(store.active?.activePane)
        for _ in 0..<26 {
            pane.tabs.append(Session(engine: TestEngine(), currentDirectory: tab.currentDirectory, agent: .claudeCode))
        }
        let event = AttentionEvent(source: "terminal", object: tab.id.uuidString, episode: tab.attentionEpisode,
                                   kind: .input, destination: .terminal(tab.id))
        ledger.upsert(event)
        let model = AttentionSidebarModel(ledger: ledger, storesProvider: { [store] })
        let before = Self.footprint()
        for _ in 0..<28_800 { model.updateProjection() }
        print("IDLE memory after 28800 refreshes: +\((Self.footprint() - before) / 1_048_576) MB")
        XCTAssertEqual(model.observationCount, 1)
        let start = ContinuousClock.now
        ledger.markAttentionViewed(event)
        let elapsed = ContinuousClock.now - start
        print("IDLE first change after 28800 refreshes: \(elapsed)")
        XCTAssertLessThan(elapsed, .milliseconds(250))
        for _ in 0..<20 where !model.items.isEmpty { await Task.yield() }
        XCTAssertTrue(model.items.isEmpty, "The surviving observation still publishes the change")
    }

    func testChangesAfterAnIdleStretchKeepBeingObserved() async throws {
        let store = makeTestStore(), ledger = AttentionLedger()
        defer { store.terminate() }
        let tab = try XCTUnwrap(store.active?.activeSession)
        let model = AttentionSidebarModel(ledger: ledger, storesProvider: { [store] })
        for round in 0..<5 {
            for _ in 0..<10 { model.updateProjection() }
            let event = AttentionEvent(source: "terminal", object: tab.id.uuidString, episode: "round-\(round)",
                                       kind: .program, destination: .terminal(tab.id))
            let builds = model.projectionBuildCount
            ledger.upsert(event)
            for _ in 0..<20 where model.projectionBuildCount == builds { await Task.yield() }
            XCTAssertGreaterThan(model.projectionBuildCount, builds, "round \(round)")
        }
        XCTAssertLessThanOrEqual(model.observationCount, 11)
    }

    func testDeliveryMarkersCoalesceAndFlush() throws {
        let suite = "agentpad-idle-\(UUID())", key = "AgentPad.notificationMetadata.v1"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = NotificationDeliveryStore(defaults: defaults, saveDelay: 60)
        for index in 0..<50 { store.update("event-\(index)") { $0.read = true } }
        XCTAssertNil(defaults.data(forKey: key), "Nothing is written inside the event itself")
        store.flush()
        XCTAssertEqual(NotificationDeliveryStore(defaults: defaults).markers.count, 50)
        store.update("event-1") { $0.hidden = true }
        store.flush()
        XCTAssertEqual(NotificationDeliveryStore(defaults: defaults).markers["event-1"]?.hidden, true)
    }

    private static func footprint() -> Int {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        _ = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return Int(info.phys_footprint)
    }
}
