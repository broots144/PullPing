import AppKit
import PullPingCore
import SwiftUI
import XCTest
@testable import PadinaDesignSystem
@testable import PullPing

extension Fixtures {
    /// Every state an item's agent can be in: PR_2 resumes a linked session, PR_9's run waits, PR_13 has a review in the background, the
    /// rest start one. Handle with Agent covers pull requests and issues, not discussions (its default).
    @MainActor static func agentStore(_ sample: Store? = nil, handler: Bool = true) -> Store {
        let store = sample ?? sampleStore()
        store.mutateAutomationFile { file in
            file.enabled = true
            file.findSessions = false  // never the real transcripts of the Mac the tests run on
            file.targets = [LaunchTarget(id: "terminal", name: "Terminal", launcher: .terminal)]
            (file.handler.enabled, file.handler.agent) = (handler, .claude)
            guard handler else { return }
            let prs = store.tracked.prs
            if let pr = prs["PR_2"] { file.setLink(SessionLink(pr: pr.ref, agent: .claude, sessionID: "11111111-2222-4333-8444-555555555555", cwd: "/tmp", setAt: Date(), source: "qa", by: "")) }
            if let pr = prs["PR_9"], let event = pr.events.last {
                var rule = Automation(name: "Re-review", kinds: [event.kind], workingDirectory: "/tmp")
                (rule.mode, rule.delayMinutes) = (.auto, 120)
                file.automations.append(rule)
                file.queuedRuns.append(QueuedRun(automationID: rule.id, event: event, delay: .init(since: Date(), rule: rule.name, item: pr.ref)))
            }
            if let pr = prs["PR_13"] {
                var run = RunRecord(automationID: Automation.handlerID, prID: pr.id, eventID: "manual:qa", at: Date(), ok: true, detail: "")
                (run.background, run.status) = (.review, .running)
                file.runs.append(run)
            }
        }
        return store
    }
}

/// The agent's button: on every card an agent can handle, closed and open, in each state; and a tooltip and a VoiceOver label on every
/// button of the open pop-up and the notifications.
@MainActor
final class AgentStepTests: XCTestCase {
    func test_theStepFollowsWhatTheMenuWouldDo() throws {
        let store = Fixtures.agentStore()
        func step(_ id: String) -> AgentStep? { store.agentStep(store.tracked.prs[id]!) }
        XCTAssertEqual(step("PR_3")?.title, "Handle with Agent")
        XCTAssertEqual(step("PR_3")?.short, "Handle")
        XCTAssertEqual(step("PR_3")?.help, "Start a new Claude session on this pull request, in Terminal")
        XCTAssertEqual(step("PR_2")?.title, "Resume Session")
        XCTAssertEqual(step("PR_2")?.help, "Resume the Claude session linked to this pull request, in Terminal")
        XCTAssertEqual(step("PR_9")?.state, .starts)
        XCTAssertTrue(step("PR_9")?.words?.hasPrefix("Starts ") ?? false, step("PR_9")?.words ?? "nil")
        XCTAssertEqual(step("PR_9")?.title, "Run Now")
        XCTAssertNotNil(step("PR_9")?.cancel)
        XCTAssertEqual(step("PR_13")?.state, .running)
        XCTAssertNil(step("PR_13")?.run, "it runs already")
        XCTAssertEqual(step("I_1")?.title, "Handle with Agent")
        XCTAssertNil(step("D_1"), "not for discussions until asked for")
        for pr in store.tracked.prs.values { XCTAssertEqual(store.agentStep(pr) != nil, store.agentMenuShown(for: pr), pr.id) }
        let off = Fixtures.agentStore(handler: false)
        XCTAssertTrue(off.tracked.prs.values.allSatisfy { off.agentStep($0) == nil }, "Handle with Agent off: everything as before")
    }

    /// A pull request that is only on the watch list: no button on its card or notification, its menu still starts one.
    func test_aListOnlyPullRequestOffersNothing() throws {
        let store = Fixtures.agentStore()
        var pr = try XCTUnwrap(store.tracked.prs["PR_3"])
        (pr.foundByList, pr.roles, pr.myReview) = (true, [], nil)
        XCTAssertTrue(pr.isListOnly)
        XCTAssertNil(store.agentStep(pr))
        XCTAssertNil(store.handler.handlerEvent(in: pr.events, on: pr))
        XCTAssertTrue(store.agentMenuShown(for: pr))
        pr.roles = [.reviewRequested]
        XCTAssertEqual(store.agentStep(pr)?.title, "Handle with Agent")
    }

    /// News on a pull request that is only on the watch list stays in the lists; one I have a part in, a watched discussion and a due reminder light the dot.
    func test_aListOnlyPullRequestDoesNotLightTheMenuBarDot() throws {
        let store = Fixtures.agentStore()
        var pr = try XCTUnwrap(store.tracked.prs["PR_3"])
        func news(_ kind: EventKind) -> PREvent {
            PREvent(id: "x-\(kind)", prID: "PR_3", kind: kind, actor: "carol", at: store.now.addingTimeInterval(-60), summary: "", url: pr.url, isOwn: false)
        }
        func count(_ kind: EventKind = .comment, _ change: (inout TrackedPR) -> Void = { _ in }) -> (dot: Int, lists: Int) {
            (pr.foundByList, pr.roles, pr.myReview, pr.isDiscussion, pr.lastReadAt) = (true, [], nil, false, nil)
            pr.events = [news(kind)]
            change(&pr)
            store.mutate { $0.prs = ["PR_3": pr] }
            return (store.newCount, store.signals(.all).values.reduce(0) { $0 + $1.new })
        }
        XCTAssertTrue(count() == (0, 1))
        XCTAssertTrue(count(.pullOpened) == (0, 1))
        XCTAssertTrue(count { $0.roles = [.commenter] } == (1, 1))
        XCTAssertTrue(count { $0.isDiscussion = true } == (1, 1))
        XCTAssertTrue(count(.reminder) == (1, 1))
    }

    /// The pill says it already, as for a new issue.
    func test_aNewPullRequestIsSaidOnce() throws {
        var pr = try XCTUnwrap(Fixtures.agentStore().tracked.prs["PR_3"])
        pr.events = [PREvent(id: "opened:PR_3", prID: "PR_3", kind: .pullOpened, actor: "carol", at: Date(), summary: "", url: pr.url, isOwn: false)]
        XCTAssertNil(pr.news([Chip(text: "New pull request by @carol", symbol: "", tint: .blue)]))
        XCTAssertNotNil(pr.news([]))
    }

    func test_shorterStatus() {
        XCTAssertEqual(TrackedPR.shorter("Re-review requested by @carol"), ["Re-review requested", "Re-review"])
        XCTAssertEqual(TrackedPR.shorter("New issue by @dave"), ["New issue"])
        XCTAssertEqual(TrackedPR.shorter("CI failed: test (macos-14)"), ["CI failed"])
        XCTAssertEqual(TrackedPR.shorter("Requested from team docs-team"), ["Team docs-team", "Team"])
        XCTAssertEqual(TrackedPR.shorter("Conflicts with base"), [])
    }

    /// The agent's button leads a notification, closed too; Open stands beside it. Without an agent Open leads.
    func test_notificationLeadsWithTheAgent() throws {
        let store = Fixtures.agentStore()
        func content(_ id: String, _ actions: [PanelAction]) -> PDNotice {
            let pr = store.tracked.prs[id]!
            return NotificationContent(model: PanelModel(pr: pr, events: Array(pr.events.suffix(1)), alert: true, account: "@dana", actions: actions),
                                       onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
        }
        let pr = store.tracked.prs["PR_2"]!
        let linked = content("PR_2", store.handlerActions(pr, event: nil, scenario: nil))
        XCTAssertEqual([linked.primary?.title, linked.primary?.short], ["Resume Session", "Resume"])
        XCTAssertEqual(linked.primary?.prominent, true)
        XCTAssertEqual(linked.primary?.tip, "Resume the Claude session linked to this pull request, in Terminal")
        XCTAssertEqual(linked.actions.filter(\.prominent).count, 0, "one filled button")
        XCTAssertTrue(linked.actions.contains { $0.title == "Open" })
        let plain = content("PR_2", [])
        XCTAssertEqual([plain.primary?.title, plain.primary?.short], ["Open", nil])
        XCTAssertFalse(plain.actions.contains { $0.title == "Open" })
        for action in [linked.primary].compactMap({ $0 }) + linked.actions + plain.actions { XCTAssertFalse(action.tip.isEmpty, action.title) }
    }

    // MARK: On screen (offscreen windows)

    private func host(_ store: Store, expanded: [String] = [], height: CGFloat = 1500) -> NSView {
        let suite = "PullPing.AgentStepTests", defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
        return window(StatusPanelView(store: store, height: height, expanded: expanded).defaultAppStorage(defaults), CGSize(width: StatusPanelView.size.width, height: height))
    }

    private func window(_ view: some View, _ size: CGSize) -> NSView {
        let host = NSHostingView(rootView: view)
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        return host
    }

    /// What VoiceOver gets: a role, words, a hint (the tooltip) and actions.
    private struct Element { let role: String, label: String, help: String, actions: [String] }

    /// SwiftUI builds its accessibility tree only for a client; this is how one asks. `lists`: also a List's cells, which its table hides offscreen.
    private func elements(_ view: NSView, lists: Bool = false) -> [Element] {
        let ask = NSSelectorFromString("accessibilitySetValue:forAttribute:")
        if NSApplication.shared.responds(to: ask) { NSApplication.shared.perform(ask, with: true as NSNumber, with: "AXEnhancedUserInterface") }
        _ = view.accessibilityHitTest(NSPoint(x: 100, y: 100))
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        var out: [Element] = []
        func walk(_ any: Any, _ depth: Int) {
            guard depth < 60, let object = any as? NSObject else { return }
            func value(_ name: String) -> Any? {
                let get = NSSelectorFromString(name)
                return object.responds(to: get) ? object.perform(get)?.takeUnretainedValue() : nil
            }
            func text(_ names: String...) -> String { names.lazy.compactMap { value($0) as? String }.first { !$0.isEmpty } ?? "" }
            out.append(Element(role: text("accessibilityRole"), label: text("accessibilityLabel", "accessibilityTitle", "accessibilityValue"), help: text("accessibilityHelp"),
                               actions: (value("accessibilityCustomActions") as? [NSAccessibilityCustomAction] ?? []).map(\.name)))
            for child in value("accessibilityChildren") as? [Any] ?? [] { walk(child, depth + 1) }
        }
        walk(view, 0)
        func rows(_ view: NSView) { for v in view.subviews { if v.superview is NSTableCellView || String(describing: type(of: v)).contains("Hosting") { walk(v, 1) }; rows(v) } }
        if lists { rows(view) }
        return out
    }

    /// Closed cards: each says its agent's state or has its button (as a VoiceOver action too), and only the items an agent can handle.
    func test_everyClosedCardShowsItsAgent() {
        let store = Fixtures.agentStore(), found = elements(host(store))
        for pr in store.prs(.all, .needsMe) {
            guard let card = found.first(where: { $0.role == "AXButton" && $0.label.contains("\(pr.title), ") }) else { XCTFail("no card for \(pr.title)"); continue }
            let agent = store.agentStep(pr), buttons = ["Handle with Agent", "Resume Session", "Run Now"]
            XCTAssertEqual(card.actions.filter(buttons.contains), agent?.run == nil ? [] : [agent!.title], pr.title)
            if let state = agent?.words { XCTAssertTrue(card.label.contains(state), "\(pr.title): \(card.label)") }
        }
        let off = elements(host(Fixtures.agentStore(handler: false)))
        XCTAssertFalse(off.contains { $0.actions.contains("Handle with Agent") || $0.label == "Handle with Agent" })
    }

    /// An open card: the agent's button is the first in its row, then Open; its state first where it has one. Every button of the pop-up,
    /// its header, filters and footer, has words for VoiceOver and a tooltip (its hint).
    func test_openCardsAndEveryButtonSaysWhatItDoes() {
        let first: [(String, [String])] = [("PR_3", ["Handle with Agent", "More agent choices", "Open"]), ("PR_2", ["Resume Session", "More agent choices", "Open"]),
                                           ("PR_9", ["Run Now", "Cancel", "More agent choices", "Open"]), ("PR_13", ["Open", "More agent choices"]), ("D_1", ["Open", "Mark as Read"])]
        for (id, wanted) in first {
            let store = Fixtures.agentStore(), title = store.tracked.prs[id]!.title
            let found = elements(host(store, expanded: [id]))
            let buttons = found.drop { !($0.role == "AXStaticText" && $0.label == title) }.filter { $0.role.hasSuffix("Button") && $0.label != "Dismiss" }
            XCTAssertTrue(found.contains { $0.label == "Dismiss" && $0.help.contains("until someone else") }, "\(id): says when it comes back")
            XCTAssertEqual(buttons.prefix(wanted.count).map(\.label), wanted, id)
            if let state = store.agentStep(store.tracked.prs[id]!)?.line { XCTAssertTrue(found.contains { $0.label == state }, "\(id): \(state)") }
            sayWhatTheyDo(found, "open pop-up, \(id) open")
        }
        let failed = Fixtures.agentStore()
        failed.statuses[Fixtures.work.id] = .badToken
        sayWhatTheyDo(elements(host(failed)), "a failed account")
        sayWhatTheyDo(elements(host(Store(state: StateStore(url: nil), accounts: [], settings: AppSettings(), persist: false))), "no accounts")
    }

    private func sayWhatTheyDo(_ found: [Element], _ place: String, line: UInt = #line) {
        let buttons = found.filter { $0.role.hasSuffix("Button") && $0.actions.isEmpty && !($0.label.isEmpty && $0.help.isEmpty) }  // a card has its actions; a scroll bar's parts have nothing; an AppKit menu button keeps its words to itself here
        XCTAssertGreaterThan(buttons.count, 2, place, line: line)
        for button in buttons { XCTAssertFalse(button.label.isEmpty && button.role != "AXMenuButton" || button.help.isEmpty, "\(place): \(button)", line: line) }
    }

    /// Every button a pop-up can have at once: a linked session, a rule's offer with a long name, a long login.
    private func crowded(_ offer: String? = nil) -> PanelModel {
        let store = Fixtures.agentStore()
        let pr = store.tracked.prs[offer == nil ? "PR_2" : "PR_1"]!
        store.mutateAutomationFile { $0.setLink(SessionLink(pr: pr.ref, agent: .claude, sessionID: "11111111-2222-4333-8444-555555555555", cwd: "/tmp", setAt: Date(), source: "qa", by: "")) }
        let run = offer.map { [PanelAction(id: UUID(), title: $0, run: {}, quiet: {})] } ?? []
        let model = PanelModel(pr: pr, events: Array(pr.events.suffix(1)), alert: false, account: "@aleksandra-wisniewska-kowalczyk", actions: run + store.handlerActions(pr, event: nil, scenario: nil))
        return model
    }

    /// The agent's button is never cut: first the ones the chevron's menu has too go, then the rest takes a second line.
    func test_crowdedRowsKeepTheAgentWhole() {
        typealias L = PDNoticeLayout
        func row(_ model: PanelModel) -> PDNotice {
            NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
        }
        let linked = row(crowded())
        XCTAssertEqual(linked.actions.filter(\.inMenu).map(\.title), ["Resume Session Without Showing", "New Session"])
        XCTAssertLessThanOrEqual(L.width(L.rowButtons(linked)), L.textWidth)
        XCTAssertEqual(L.rowButtons(linked).first?.title, "Resume Session")
        XCTAssertTrue(L.rowButtons(linked).contains { $0.title == "More agent options" }, "the menu has what went")
        XCTAssertEqual(L.buttons(linked), 26, "one line")
        let offer = row(crowded("Run Review every payment change"))
        XCTAssertEqual(L.rowButtons(offer).first?.title, "Run Review every payment change")
        XCTAssertEqual(L.buttons(offer), 58, "two lines")
        XCTAssertLessThan(L.width([L.rowButtons(offer)[0]]), L.textWidth, "whole on the first")
        XCTAssertEqual(L.titleLines(linked), 2, "the title wraps beside the chevron and the ✕")
        XCTAssertEqual(L.cut(linked.title!, shown: 1, width: L.titleWidth), linked.title, "a cut title says itself in a tooltip")
        XCTAssertNil(L.cut("Short", shown: 1, width: L.titleWidth))
    }

    /// What the checks and reviews say, where the item is open.
    func test_checksInWords() {
        let store = Fixtures.agentStore()
        func checks(_ id: String) -> [String] {
            let pr = store.tracked.prs[id]!
            return NotificationContent(model: PanelModel(pr: pr, events: Array(pr.events.suffix(1)), alert: false, account: nil), onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content.pills.map(\.text)
        }
        XCTAssertEqual(checks("PR_2"), ["1 of 2 checks failed"])
        XCTAssertEqual(checks("PR_1"), [], "ready to merge: its sentence says both")
        XCTAssertEqual(checks("PR_10"), ["Checks passed"])
        XCTAssertEqual(checks("PR_3"), ["Checks running"])
        XCTAssertEqual(checks("I_1"), [], "an issue has none")
    }

    /// The main window's detail: each button of an item with a linked session, a waiting run or a background run.
    func test_mainWindowButtonsSayWhatTheyDo() {
        let store = Fixtures.agentStore()
        for id in ["PR_2", "PR_9", "PR_13"] {
            sayWhatTheyDo(elements(window(PRDetailView(store: store, pr: store.tracked.prs[id]!), CGSize(width: 520, height: 1100)), lists: true), "main window, \(id)")
        }
    }

    /// The notifications, each style, closed and open: the agent's button is there, and every button has words and a tooltip.
    func test_notificationsShowTheAgentClosedToo() {
        let store = Fixtures.agentStore()
        func buttons(_ model: PanelModel, open: Bool, height: CGFloat = 330) -> [Element] {
            let view = NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: open)
            let found = elements(window(view, CGSize(width: Theme.panelWidth + 48, height: height)))
            sayWhatTheyDo(found, "\(model.style), open: \(open)")
            return found.filter { $0.role.hasSuffix("Button") }
        }
        for style in AlertStyle.perCase {
            for open in [false, true] {
                let pr = store.tracked.prs["PR_2"]!
                let model = PanelModel(pr: pr, events: Array(pr.events.suffix(1)), alert: true, account: "@dana", actions: store.handlerActions(pr, event: nil, scenario: nil))
                model.style = style
                XCTAssertTrue(buttons(model, open: open).contains { $0.label == "Resume Session" }, "\(style), open: \(open)")
            }
        }
        let group = PanelModel.sampleDigest(3)
        group.style = .digest
        for row in group.rows { (row.actions, row.alert) = (store.handlerActions(store.tracked.prs["PR_3"]!, event: nil, scenario: nil), false) }
        XCTAssertEqual(buttons(group, open: false, height: 900).filter { $0.label == "Handle with Agent" }.count, 3, "every row, closed or open")
    }

    // MARK: Pictures

    /// RENDER_AGENT=<dir>: the open pop-up with an agent on every card, short and long lists, an open card, and the notifications.
    func test_renderAgent() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_AGENT"] else { throw XCTSkip("set RENDER_AGENT=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let renderer = ScreenshotRenderTests(), long = Fixtures.agentStore(Fixtures.longStore())
        for dark in [false, true] {
            func file(_ name: String) -> URL { URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(dark ? "dark" : "light").png") }
            func panel(_ name: String, _ store: Store, filter: Filter = .needsMe, expanded: [String] = [], height: CGFloat = StatusPanelView.size.height) throws {
                let suite = "PullPing.AgentStepTests-\(dark)", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
                defer { defaults.removePersistentDomain(forName: suite) }
                defaults.set(filter.rawValue, forKey: DefaultsKey.panelFilter)
                _ = try renderer.render(StatusPanelView(store: store, height: height, expanded: expanded).defaultAppStorage(defaults),
                                        size: NSSize(width: StatusPanelView.size.width, height: height), dark: dark, to: file(name))
            }
            try panel("list", Fixtures.agentStore(), height: 1380)
            try panel("open", Fixtures.agentStore(), expanded: ["PR_2"], height: 1000)
            try panel("open-waits", Fixtures.agentStore(), expanded: ["PR_9"], height: 900)
            try panel("open-runs", Fixtures.agentStore(), expanded: ["PR_13"], height: 900)
            try panel("mine", Fixtures.agentStore(), filter: .myPRs)
            try panel("long", long, height: 900)
            try panel("off", Fixtures.agentStore(handler: false))
            let store = Fixtures.agentStore()
            func notice(_ name: String, _ model: PanelModel, _ style: AlertStyle, open: Bool = true, height: CGFloat = 300) throws {
                model.style = style
                let view = NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: open)
                _ = try renderer.render(view.frame(height: height, alignment: .top).padding(.top, 20).background(ScreenshotRenderTests.backdrop(dark)),
                                        size: NSSize(width: Theme.panelWidth + 48, height: height + 20), dark: dark, to: file(name))
            }
            func model(_ id: String, agent: Bool = true) -> PanelModel {
                let pr = store.tracked.prs[id]!
                return PanelModel(pr: pr, events: Array(pr.events.suffix(1)), alert: true, account: "@dana", actions: agent ? store.handlerActions(pr, event: nil, scenario: nil) : [])
            }
            for style in AlertStyle.perCase { try notice("n-\(style.rawValue)", model("PR_2"), style) }
            for style in AlertStyle.perCase {
                try notice("n-crowded-\(style.rawValue)", crowded(), style)
                try notice("n-crowded-offer-\(style.rawValue)", crowded("Run Review every payment change"), style, height: 330)
            }
            let full = PanelModel.sampleDigest(2)
            full.style = .digest
            full.rows = [crowded(), crowded("Run Review every payment change")]
            full.block.always = true
            full.block.room = full.block.height(NotificationContent(model: full, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content.rows)
            try notice("n-crowded-group", full, .digest, height: full.block.room + 24)
            try notice("n-new", model("PR_3"), .island)
            try notice("n-capsule-closed", model("PR_3"), .capsule, open: false, height: 130)
            try notice("n-issue", model("I_1", agent: false), .island)
            let group = PanelModel.sampleDigest(5)
            group.style = .digest
            for row in group.rows where row.actions.isEmpty { row.actions = store.handlerActions(store.tracked.prs["PR_3"]!, event: nil, scenario: nil) }
            group.block.room = group.block.height(NotificationContent(model: group, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content.rows)
            try notice("n-group", group, .digest, height: group.block.room + 24)
        }
    }
}
