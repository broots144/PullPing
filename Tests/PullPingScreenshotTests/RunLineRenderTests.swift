import XCTest
import SwiftUI
@testable import PullPing
@testable import PullPingCore

/// The run line in place of a pop-up's buttons: each style × starting, running, failed, and a group block with one row's run.
///   RENDER_STYLES=<dir> swift test --filter test_renderRunLines
extension ScreenshotRenderTests {
    func test_renderRunLines() throws {
        guard let flag = ProcessInfo.processInfo.environment["RENDER_STYLES"] else { throw XCTSkip("set RENDER_STYLES=<dir> to render") }
        let dir = URL(fileURLWithPath: flag == "1" ? FileManager.default.currentDirectoryPath + "/build/popup-styles" : flag)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        func shot(_ m: PanelModel, _ size: NSSize, _ dark: Bool, _ name: String) throws {
            let c = NotificationContent(model: m, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: true)
            let v = c.padding(16).background(Self.backdrop(dark))
            try render(v, size: size, dark: dark, to: dir.appendingPathComponent(name + ".png"))
        }
        let lines: [(String, RunLine)] = [
            ("starting", RunLine(phase: .starting, text: "Starting Handle with Agent (new session · Comments)…")),
            ("running", RunLine(phase: .running, text: "Agent running · Handle with Agent (new session · Comments) in Ghostex")),
            ("failed", RunLine(phase: .failed, text: "Ghostex isn't running · Couldn't start Handle with Agent (new session · Comments)")),
        ]
        let styles: [AlertStyle] = [.capsule, .island, .hairline]
        for style in styles {
            for (name, line) in lines {
                let m = PanelModel.sample(.comments)
                m.style = style
                m.actions = [PanelAction(id: Automation.handlerID, title: "Handle with Agent") {}]
                NotificationPanels.apply(line, to: m)
                let s = style.panelSize
                try shot(m, NSSize(width: s.width + 32, height: s.height + 32), false, "run-\(style.rawValue)-\(name)")
            }
        }
        let d = PanelModel.sampleDigest(3)
        d.style = .digest
        d.rows.forEach { $0.actions = [] }
        NotificationPanels.apply(lines[1].1, to: d.rows[1])
        NotificationPanels.apply(lines[2].1, to: d.rows[2])
        try shot(d, NSSize(width: AlertStyle.digest.panelSize.width + 32, height: AlertStyle.digest.panelSize.height + 32), true, "run-group")
    }
}

/// The group block with "Dismiss All" in the header and a ✕ on every row, closed and one row open, light and dark. Offscreen.
///   RENDER_STYLES=<dir> swift test --filter test_renderDismissControls
extension ScreenshotRenderTests {
    func test_renderDismissControls() throws {
        guard let flag = ProcessInfo.processInfo.environment["RENDER_STYLES"] else { throw XCTSkip("set RENDER_STYLES=<dir> to render") }
        let dir = URL(fileURLWithPath: flag == "1" ? FileManager.default.currentDirectoryPath + "/build/popup-styles" : flag)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (mode, dark) in [("light", false), ("dark", true)] {
            let m = PanelModel.sampleDigest(3)
            m.style = .digest
            m.block.expanded = m.rows[0].pr.id
            let c = NotificationContent(model: m, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: true)
            let s = AlertStyle.digest.panelSize
            try render(c.padding(16).background(Self.backdrop(dark)), size: NSSize(width: s.width + 32, height: s.height + 32), dark: dark,
                       to: dir.appendingPathComponent("dismiss-controls-\(mode).png"))
        }
    }
}
