import AppKit
import GhosttyKit
import IOSurface
import XCTest
@testable import AgentPadKit

/// A hidden terminal must give its GPU buffers back and draw again when shown.
@MainActor
final class TerminalRendererReleaseTests: XCTestCase {
    func testHiddenTerminalReleasesItsBuffersAndDrawsAgainWhenShown() async throws {
        let terminal = try ClipboardTerminal(extraConfig: "")
        let view = terminal.view
        view.rendererReleaseDelay = 0.05
        terminal.feed("before hiding\r\n")
        view.renderNowIfNeeded()
        try await until("the first frame") { Self.contents(view) != nil }
        let before = Self.graphicsMemory()

        view.isHidden = true
        XCTAssertFalse(view.rendererReleased, "Flipping between tabs keeps the buffers")
        try await until("the release") { view.rendererReleased && Self.contents(view) == nil }
        try await Task.sleep(for: .milliseconds(200))
        print("MEM graphics while shown \(before / 1024) KB, hidden \(Self.graphicsMemory() / 1024) KB")
        XCTAssertLessThan(Self.graphicsMemory(), before)

        // Output keeps arriving while hidden.
        terminal.feed("while hidden\r\n")
        let start = ContinuousClock.now
        view.isHidden = false
        view.renderNowIfNeeded()
        // Longer than a couple of display frames would be seen as a blink.
        while Self.contents(view) == nil, ContinuousClock.now - start < .seconds(2) { try await Task.sleep(for: .microseconds(200)) }
        let delay = ContinuousClock.now - start
        print("MEM frame after showing: \(delay)")
        XCTAssertLessThan(delay, .milliseconds(100))
        XCTAssertFalse(view.rendererReleased)
        XCTAssertTrue(Self.text(terminal.surface).contains("while hidden"))
        await terminal.close()
    }

    func testRapidFlipsAlwaysEndWithAFrame() async throws {
        let terminal = try ClipboardTerminal(extraConfig: "")
        let view = terminal.view
        view.rendererReleaseDelay = 0
        for index in 0..<60 {
            view.isHidden = true
            // Land the reveal at every phase of the release.
            try await Task.sleep(for: .microseconds(200 * (index % 20)))
            view.isHidden = false
            view.renderNowIfNeeded()
        }
        view.isHidden = true
        try await until("the last release") { view.rendererReleased }
        view.isHidden = false
        view.renderNowIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        view.renderNowIfNeeded()
        try await until("a frame after the flips") { Self.contents(view) != nil }
        await terminal.close()
    }

    private func until(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !condition() {
            guard ContinuousClock.now < deadline else { return XCTFail("Timed out waiting for \(what)") }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    private static func contents(_ view: NSView) -> Any? {
        func find(_ layer: CALayer?) -> Any? {
            guard let layer else { return nil }
            if let value = layer.contents, CFGetTypeID(value as CFTypeRef) == IOSurfaceGetTypeID() { return value }
            for child in layer.sublayers ?? [] { if let value = find(child) { return value } }
            return nil
        }
        return find(view.layer)
    }
    private static func text(_ surface: ghostty_surface_t) -> String {
        var value = ghostty_text_s()
        var selection = ghostty_selection_s()
        selection.top_left = .init(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0)
        selection.bottom_right = .init(tag: GHOSTTY_POINT_SCREEN, coord: GHOSTTY_POINT_COORD_BOTTOM_RIGHT, x: 0, y: 0)
        guard ghostty_surface_read_text(surface, selection, &value) else { return "" }
        defer { ghostty_surface_free_text(surface, &value) }
        return value.text.map { String(cString: $0) } ?? ""
    }
    private static func graphicsMemory() -> Int {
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
