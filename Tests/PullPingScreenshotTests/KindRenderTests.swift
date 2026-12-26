import AppKit
import PullPingCore
import SwiftUI
import XCTest
@testable import PullPing

/// Dev-only: pull requests, issues and discussions mixed, each for another reason, in the open pop-up, the window's rows and the
/// notifications. Skipped unless RENDER_KINDS=<dir>.
extension ScreenshotRenderTests {
    func test_renderKindsLight() throws { try renderKinds(dark: false) }
    func test_renderKindsDark() throws { try renderKinds(dark: true) }

    /// Twelve items that need me, three that don't.
    static func mixedStore() -> Store {
        let store = Fixtures.sampleStore(), now = Date()
        store.setTracked { state in
            state.prs = state.prs.filter { ["PR_3", "PR_9", "PR_2", "PR_10", "PR_1", "PR_15", "I_4", "I_1", "I_5", "I_6", "D_1", "D_2", "PR_11", "PR_12", "PR_8"].contains($0.key) }
            state.prs["PR_10"]!.ci = .failure
            state.prs["PR_10"]!.checks = [CheckSummary(name: "lint", state: .failure, url: nil)]
            state.prs["I_4"]!.lastReadAt = now.addingTimeInterval(-90_000)
            state.prs["D_2"]!.roles = [.mentioned]
            state.prs["D_2"]!.events.append(PREvent(id: "K1", prID: "D_2", kind: .mentioned, actor: "bob", at: now.addingTimeInterval(-1300), summary: "@dana would this fit the menu?",
                                                    url: nil, isOwn: false))
        }
        return store
    }

    private func renderKinds(dark: Bool) throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_KINDS"] else { throw XCTSkip("set RENDER_KINDS=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        func file(_ name: String) -> URL { URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png") }
        let suite = "PullPing.KindRenderTests-\(dark)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = Self.mixedStore()
        func panel(_ name: String, _ height: CGFloat, filter: Filter = .needsMe, expanded: [String] = [], _ store: Store) throws {
            defaults.set(filter.rawValue, forKey: DefaultsKey.panelFilter)
            try render(StatusPanelView(store: store, height: height, expanded: expanded).defaultAppStorage(defaults), size: NSSize(width: StatusPanelView.size.width, height: height),
                       dark: dark, to: file(name))
        }
        try panel("mixed", 1500, store)
        let waits = Self.mixedStore()  // An issue that waits for a reply, first in the list
        waits.setTracked { $0.prs = $0.prs.filter { ["I_6", "D_1", "PR_8"].contains($0.key) }; $0.prs["D_1"]!.lastReadAt = Date() }
        try panel("reply-closed", 520, waits)
        try panel("reply-open", 640, expanded: ["I_6"], waits)
        try panel("agents", 1100, Fixtures.agentStore())
        let many = Fixtures.agentStore()
        many.setTracked { state in for (id, pr) in Fixtures.longStore().tracked.prs where state.prs[id] == nil { state.prs[id] = pr } }
        try panel("agents-dense", 1100, many)
        let gone = Self.mixedStore()
        gone.setDismissed(["I_6"], true)
        try panel("undo", 640, gone)
        try panel("dismissed", 420, filter: .mutedHidden, gone)
        try panel("mixed-dense", 1500, Fixtures.longStore())
        store.selectedID = "D_1"
        try render(MainView(store: store), size: NSSize(width: 1100, height: 900), dark: dark, to: file("window"))
        func notice(_ name: String, _ model: PanelModel, _ style: AlertStyle, height: CGFloat = 290) throws {
            model.style = style
            let view = NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: true)
            try render(view.frame(height: height, alignment: .top).padding(.top, 20).background(Self.backdrop(dark)), size: NSSize(width: Theme.panelWidth + 48, height: height + 20),
                       dark: dark, to: file(name))
        }
        func model(_ id: String) -> PanelModel {
            let pr = store.tracked.prs[id]!
            return PanelModel(pr: pr, events: Array(pr.events.suffix(1)), alert: false, account: "@dana", actions: [
                PanelAction(id: Automation.handlerResumeActionID, title: "Resume Session", run: {}, quiet: {}), PanelAction(id: Automation.handlerID, title: "New Session", run: {}),
                PanelAction(id: Automation.handlerMenuActionID, title: "Handle with Agent", run: {}, menu: { NSMenu() })])
        }
        for id in ["PR_3", "I_5", "D_1"] { for style in AlertStyle.perCase { try notice("notice-\(id)-\(style.rawValue)", model(id), style) } }
        let group = PanelModel(pr: TrackedPR(id: NotificationPanels.digestID, accountID: UUID(), firstTrackedAt: Date()), events: [], alert: false, account: nil)
        group.rows = ["PR_3", "I_5", "D_1", "PR_2", "I_1", "D_2"].map(model)
        try notice("notice-group", group, .digest, height: 640)
    }
}
