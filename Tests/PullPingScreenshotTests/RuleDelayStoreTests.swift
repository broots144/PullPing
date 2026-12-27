import SwiftUI
import XCTest
@testable import PullPing
@testable import PullPingCore

/// "Wait before starting" in the app: what is saved, shown, started and logged.
@MainActor
final class RuleDelayStoreTests: StoreQACase {
    func waits(_ minutes: Int = 120) -> Automation {
        var a = rule("Review")
        a.delayMinutes = minutes
        return a
    }

    /// Only PR_1, asking for my review.
    func store(_ rules: [Automation]) -> Store {
        let store = makeStore { $0.automations = rules }
        store.settings.needStyles[.toReview] = .off
        store.mutate { state in
            state.prs = state.prs.filter { $0.key == Self.prID }
            guard var p = state.prs[Self.prID] else { return }
            (p.headOID, p.myReview, p.roles, p.isDraft, p.state, p.closedAt, p.muted, p.hidden, p.snoozedUntil) = ("a1", nil, [.reviewRequested], false, .open, nil, false, false, nil)
            state.prs[Self.prID] = p
        }
        return store
    }

    /// A check that read the account (`failed`: one that did not).
    func check(_ store: Store, _ ids: [String] = [], at: Date = Date(), failed: Bool = false) async {
        let started = Date()
        if !failed { store.mutate { $0.lastPollAt[self.pr(store).accountID] = Date() } }
        let events = ids.map { PREvent(id: $0, prID: Self.prID, kind: .reviewRequested, actor: "alice", at: at, summary: "", url: nil, isOwn: false) }
        await store.handle(PollReport(results: [:], events: events, startedAt: failed ? Date() : started, finishedAt: Date(), offline: failed))
    }

    func queue(_ store: Store) -> [QueuedRun] { store.automationStore.load().queuedRuns }

    /// Moves the clock's start back, as if the delay were over.
    func over(_ store: Store) { store.mutateAutomationFile { $0.queuedRuns[0].delay?.since = Date(timeIntervalSinceNow: -8 * 86_400) } }

    func lines(_ store: Store) async -> [String] {
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        return store.activity.compactMap(\.error).filter { !$0.contains("qa note") }
    }

    func testItWaitsIsShownAndStartsOnceOnAFreshCheck() async throws {
        let store = store([waits()])
        await check(store, ["rr1"])
        await check(store, ["rr2"])
        XCTAssertEqual(captured.plans.count, 0)
        XCTAssertEqual(queue(store).map(\.event.id), ["rr2"])
        let q = try XCTUnwrap(queue(store).first), at = RuleDelay.words(startsAt: RuleDelay.due(q, waits(), pr: nil), now: Date())
        let said = await lines(store)
        XCTAssertEqual(said, ["\(at): this rule waits 2 hours before it starts"], "once, not per event")
        let line = try XCTUnwrap(store.startsLine(Self.prID))
        XCTAssertEqual(line.line.text, "\(at) · Review")
        XCTAssertEqual(line.line.phase, .waiting)
        XCTAssertEqual(line.actions.map(\.title), ["Run Now", "Cancel"])
        XCTAssertTrue(store.automationStore.load().runs.isEmpty, "a waiting run is no run")

        over(store)
        XCTAssertTrue(store.wantsDelayPoll(now: Date(timeIntervalSinceNow: 1)) == false, "a check ran since")
        await check(store, failed: true)
        XCTAssertEqual(captured.plans.count, 0, "a failed check starts nothing")
        let plans = await capture(store) { Task { await self.check(store) } }
        XCTAssertEqual(plans.count, 1)
        await check(store)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(store.automationStore.load().runs.map(\.eventID), ["rr2"])
        XCTAssertTrue(queue(store).isEmpty)
        XCTAssertNil(store.startsLine(Self.prID))
        let after = await lines(store)
        XCTAssertEqual(after.count, 1, "no dropped line: \(after)")
        assertNoFailures()
    }

    func testAReviewDoneMeanwhileIsNotStartedAndSaysWhyOnce() async {
        let store = store([waits()])
        await check(store, ["rr1"])
        store.mutate { state in
            state.prs[Self.prID]?.roles = [.reviewer]
            state.prs[Self.prID]?.myReview = MyReview(state: "APPROVED", commitOID: "a1", submittedAt: Date(timeIntervalSinceNow: 1))
        }
        XCTAssertEqual(store.startsLine(Self.prID)?.line.text, "Won't start: you reviewed it meanwhile · Review")
        over(store)
        await check(store)
        XCTAssertEqual(captured.plans.count, 0)
        XCTAssertTrue(queue(store).isEmpty)
        let said = await lines(store)
        XCTAssertEqual(said.dropFirst(), ["not started: you reviewed it meanwhile"])
    }

    func testRunNowStartsOneRunAlsoWhenItIsDue() async {
        let store = store([waits()])
        await check(store, ["rr1"])
        let id = queue(store)[0].delay!.id
        over(store)
        let plans = await capture(store) {
            store.runDelayed(id)
            store.runDelayed(id)
            Task { await self.check(store) }
        }
        XCTAssertEqual(plans.count, 1)
        await check(store)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(store.automationStore.load().runs.map(\.eventID), ["rr1"])
        assertNoFailures()
    }

    /// Looking for open sessions takes some milliseconds, as with real ones: else the check may be over before a test steps in between.
    func slowLookup() throws {
        let agents = sandbox.appendingPathComponent("live/agents")
        try FileManager.default.createDirectory(at: agents, withIntermediateDirectories: true)
        for i in 0..<2000 { try Data("{}".utf8).write(to: agents.appendingPathComponent("\(900_000 + i).json")) }
    }

    /// `pullping run now|cancel` took it from the file after this check read it: the app must not start it too.
    func testARunTakenByAnotherProcessDuringTheCheckDoesNotStart() async throws {
        let store = store([waits()])
        try slowLookup()
        // Due, and still waiting with another event on this check.
        for due in [true, false] {
            await check(store, ["rr1-\(due)"])
            if due { over(store) }
            let id = queue(store)[0].delay!.id
            let more = PREvent(id: "rr2-\(due)", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
            store.mutate { $0.lastPollAt[self.pr(store).accountID] = Date() }
            // The check reads the file, then asks which sessions are open: the other process comes in between.
            let task = Task { await store.handle(PollReport(results: [:], events: due ? [] : [more], startedAt: .distantPast, finishedAt: Date(), offline: false)) }
            await Task.yield()
            XCTAssertNotNil(store.automationStore.mutate { RuleDelay.take(id, from: &$0) }, "HARNESS: the check was over already")
            await task.value
            XCTAssertTrue(store.launching.isEmpty, "a launch is under way")
            XCTAssertEqual(captured.plans.count, 0)
            XCTAssertTrue(queue(store).isEmpty, "not written back")
        }
        let said = await lines(store)
        XCTAssertFalse(said.contains { $0.contains("dropped") }, "\(said)")
    }

    /// Cancel in the app while the check waits for the open sessions, on the poll that looks for missed starts: it stays cancelled.
    func testACancelDuringTheCheckIsNotCaughtUp() async throws {
        let store = store([waits()])
        try slowLookup()
        await check(store, ["rr1"])
        over(store)
        let id = queue(store)[0].delay!.id
        store.mutate { $0.lastPollAt[self.pr(store).accountID] = Date() }
        store.automationStore.mutate { $0.heads = [Self.prID: SeenHead(oid: "a1", since: .distantPast, done: false)] }
        let task = Task { await store.handle(PollReport(results: [:], events: [], startedAt: .distantPast, finishedAt: Date(), offline: false)) }
        await Task.yield()
        XCTAssertFalse(queue(store).isEmpty, "HARNESS: the check was over already")
        store.cancelDelayed(id)
        await task.value
        await check(store)
        XCTAssertTrue(queue(store).isEmpty)
        XCTAssertTrue(store.launching.isEmpty)
        XCTAssertEqual(captured.plans.count, 0)
    }

    func testRunNowIgnoresTheCooldownAndKeepsARefusedRun() async {
        var a = waits()
        a.maxRunsPerPR = 1
        let store = store([a])
        await check(store, ["rr1"])
        let id = queue(store)[0].delay!.id
        store.mutateAutomationFile { $0.runs = [RunRecord(automationID: a.id, prID: Self.prID, eventID: "old", at: Date(timeIntervalSinceNow: -60), ok: true, detail: "")] }
        store.runDelayed(id)
        XCTAssertEqual(failures, ["Review didn't run: Already ran 1 time on this pull request (Runs per pull request: this rule)"])
        XCTAssertEqual(queue(store).count, 1)
        store.mutateAutomationFile { $0.automations[0].maxRunsPerPR = 3 }
        let plans = await capture(store) { store.runDelayed(id) }
        XCTAssertEqual(plans.count, 1, "a minute after the last one")
    }

    func testCancelAndARuleTurnedOffOrRemoved() async {
        let a = waits(), store = store([a])
        await check(store)  // the first check marks every commit as seen
        await check(store, ["rr1"])
        store.cancelDelayed(queue(store)[0].delay!.id)
        XCTAssertTrue(queue(store).isEmpty)
        XCTAssertEqual(store.automationStore.load().heads?[Self.prID]?.done, true)
        await check(store, ["rr2"])
        XCTAssertEqual(queue(store).count, 1, "a new event waits again")
        store.setEnabled(a.id, false)
        XCTAssertTrue(queue(store).isEmpty)
        store.setEnabled(a.id, true)
        await check(store, ["rr3"])
        store.removeAutomation(a.id)
        XCTAssertTrue(queue(store).isEmpty)
        let said = await lines(store).filter { !$0.hasPrefix("Starts") }
        XCTAssertEqual(said, ["cancelled before it started", "not started: its rule was turned off while it waited", "not started: its rule was removed while it waited"])
        XCTAssertEqual(store.activity.last?.automation, "Review", "the rule's name outlives it")
        XCTAssertEqual(captured.plans.count, 0)
    }

    func testOneCheckIsAskedForPerDueRun() async {
        let store = store([waits(1)])
        await check(store, ["rr1"])
        let due = RuleDelay.due(queue(store)[0], waits(1), pr: nil)
        XCTAssertFalse(store.wantsDelayPoll(now: due.addingTimeInterval(-1)))
        XCTAssertTrue(store.wantsDelayPoll(now: due.addingTimeInterval(1)))
        XCTAssertFalse(store.wantsDelayPoll(now: due.addingTimeInterval(31)), "that check failed: no storm")
        store.setAutomationsEnabled(false)
        store.askedDelays = []
        XCTAssertFalse(store.wantsDelayPoll(now: due.addingTimeInterval(61)))
        XCTAssertEqual(store.startsLine(Self.prID)?.line.text, "Waits: Run Automations is off · Review")
    }

    /// The pop-up keeps its buttons; the line comes above them.
    func testThePopupsLine() async throws {
        let store = store([waits()])
        await check(store, ["rr1"])
        let m = PanelModel(pr: pr(store), events: queue(store).map(\.event), alert: false, account: nil)
        m.starts = store.startsLine(Self.prID)
        let c = NotificationContent(model: m, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
        XCTAssertEqual(c.progress?.phase, .waiting)
        XCTAssertEqual(c.progressActions.map(\.title), ["Run Now", "Cancel"])
        XCTAssertNotNil(c.primary)
        XCTAssertFalse(NotificationPanels.staysUp(m), "it hides like any banner")
        c.progressActions[1].run?()
        XCTAssertTrue(queue(store).isEmpty)
        // A run that starts takes the line's place.
        NotificationPanels.apply(RunLine(phase: .starting, text: "Starting Review…"), to: m)
        let started = NotificationContent(model: m, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
        XCTAssertEqual(started.progress?.phase, .starting)
    }
}

/// The waiting line in every shape and in a group block, light and dark. Offscreen.
///   RENDER_STYLES=<dir> swift test --filter test_renderWaitingLines
extension ScreenshotRenderTests {
    func test_renderWaitingLines() throws {
        guard let flag = ProcessInfo.processInfo.environment["RENDER_STYLES"] else { throw XCTSkip("set RENDER_STYLES=<dir> to render") }
        let dir = URL(fileURLWithPath: flag == "1" ? FileManager.default.currentDirectoryPath + "/build/popup-styles" : flag)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let starts: (String) -> (line: RunLine, actions: [PanelAction]) = {
            (RunLine(phase: .waiting, text: $0), [PanelAction(id: UUID(), title: "Run Now", run: {}, symbol: "play.fill"), PanelAction(id: UUID(), title: "Cancel", run: {})])
        }
        func shot(_ m: PanelModel, _ style: AlertStyle, _ dark: Bool, _ name: String) throws {
            m.style = style
            let c = NotificationContent(model: m, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: true)
            let s = style.panelSize
            try render(c.padding(16).background(Self.backdrop(dark)), size: NSSize(width: s.width + 32, height: s.height + 32), dark: dark, to: dir.appendingPathComponent(name + ".png"))
        }
        for (mode, dark) in [("light", false), ("dark", true)] {
            for style in [AlertStyle.capsule, .island, .hairline] {
                let m = PanelModel.sample(.comments)
                m.actions = [PanelAction(id: Automation.handlerID, title: "Handle with Agent") {}]
                m.starts = starts("Starts at 14:30 · Review new pull requests")
                try shot(m, style, dark, "delay-\(style.rawValue)-\(mode)")
            }
            let d = PanelModel.sampleDigest(3)
            d.rows.forEach { $0.actions = [] }
            d.rows[1].starts = starts("Starts Dec 26, 09:15 · Review the pull requests of the whole team (+1 more)")
            d.block.expanded = d.rows[1].pr.id
            try shot(d, .digest, dark, "delay-group-\(mode)")
        }
        // The rule editor, automatic and asking, and the pull request's page.
        let store = Fixtures.sampleStore(), pr = store.tracked.prs["PR_1"]!
        var rule = Automation(name: "Review new pull requests", kinds: [.reviewRequested], workingDirectory: Automation.defaultDirectory)
        (rule.mode, rule.delayMinutes) = (.auto, 120)
        var ask = rule
        ask.mode = .ask
        try render(SettingsLook.editor(store: store, rule: rule), size: NSSize(width: 560, height: 1000), dark: false, to: dir.appendingPathComponent("delay-editor-auto.png"))
        try render(SettingsLook.editor(store: store, rule: ask), size: NSSize(width: 560, height: 1000), dark: true, to: dir.appendingPathComponent("delay-editor-ask-dark.png"))
        store.mutateAutomationFile { file in
            file.automations = [rule]
            file.queuedRuns = [QueuedRun(automationID: rule.id, event: pr.events[0], delay: .init(since: Date(), rule: rule.name, item: pr.ref))]
        }
        try render(PRDetailView(store: store, pr: pr), size: NSSize(width: 520, height: 700), dark: false, to: dir.appendingPathComponent("delay-detail.png"))
        let m = PanelModel.sample(.review)
        m.starts = starts("Won't start: the pull request is muted · Review")
        try shot(m, .hairline, false, "delay-hairline-held-light")
        // The fullest card: a title of two lines, a long quote, more updates.
        let long = PanelModel.sample(.comments)
        long.pr.title = "Add rate limits to the export endpoint and move the counters of every tenant to the shared cache"
        long.events[long.events.count - 1].excerpt = String(repeating: "One nit on the error message, and a question about the limits. ", count: 6)
        long.events.insert(PREvent(id: "ci", prID: long.pr.id, kind: .ciPassed, actor: "CI", at: Date(timeIntervalSinceNow: -60), summary: "", url: nil, isOwn: false), at: 0)
        long.starts = starts("Starts Dec 26, 09:15 · Review the pull requests of the whole team (+1 more)")
        for style in [AlertStyle.capsule, .hairline] { try shot(long, style, true, "delay-\(style.rawValue)-long-dark") }
    }
}
