import AppKit
import XCTest
@testable import PadinaDesignSystem
@testable import PullPing
@testable import PullPingCore

/// A click on the agent's button: what the card says from then on, and that a second click starts nothing.
@MainActor
final class ClickedRunTests: StoreQACase {
    private var live: URL { sandbox.appendingPathComponent("live") }

    private func linked(autoFocus: OpenFocus = .keep, target: Launcher = .ghostex, focus: OpenFocus? = nil) -> Store {
        let store = makeStore(autoFocus: autoFocus, targets: [Self.target("t", target)], handler: true)
        store.mutateAutomationFile { file in
            file.handler.workingDirectory = self.work.path
            file.setLink(self.link(store, focus: focus))
        }
        return store
    }

    private func words(_ store: Store) -> String? { store.agentStep(pr(store))?.words }
    private func click(_ store: Store) { store.agentStep(pr(store))?.run?() }

    /// This test process holds the session.
    private func open(_ conversation: String = thread1) throws {
        let me = try XCTUnwrap(LiveProcess(getpid()))
        try Live.register(LiveAgent(agent: "codex", pid: me.pid, started: me.started, conversation: conversation, cwd: work.path, updatedAt: Date()), in: live)
        try Live.write(Live.encoder.encode(me), to: Live.lock(me.pid, in: live))
    }

    private func settle(_ store: Store, _ looks: Int = 1) async {
        for _ in 0..<looks {
            store.followDeliveries()
            for _ in 0..<250 where store.following { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    /// A pull request that is only on the watch list has no button, but the run I started from its menu ends on the card as any other.
    func test_myRunOnAListOnlyPullRequestEndsOnTheCard() async throws {
        let store = linked(), t = Date()
        store.mutate { ($0.prs[Self.prID]!.foundByList, $0.prs[Self.prID]!.roles, $0.prs[Self.prID]!.myReview) = (true, [], nil) }
        XCTAssertTrue(pr(store).isListOnly)
        XCTAssertNil(store.agentStep(pr(store)))
        store.runHandler(prID: Self.prID, mode: .resume, event: nil)
        XCTAssertEqual(words(store), "Starting…")
        await settle(store, 3)
        try open()
        await settle(store)
        await store.lookAtClicked(now: t.addingTimeInterval(25))
        try FileManager.default.removeItem(at: live)
        await store.lookAtClicked(now: t.addingTimeInterval(54))
        await store.lookAtClicked(now: t.addingTimeInterval(59))
        let step = try XCTUnwrap(store.agentStep(pr(store)))
        XCTAssertTrue(step.words?.hasPrefix("Agent finished") ?? false, step.words ?? "nil")
        XCTAssertEqual(step.title, "Resume Session")
    }

    func test_aClosedSessionStartsRunsAndEndsOnTheCardAndMoreClicksStartNothing() async throws {
        let store = linked(), t = Date()
        XCTAssertEqual(store.agentStep(pr(store))?.title, "Resume Session")
        click(store)
        XCTAssertEqual(words(store), "Starting…", "at once, not when the session is there")
        XCTAssertNil(store.agentStep(pr(store))?.run, "no button to click again")
        for mode in [Store.HandlerMode.resume, .handle, .new] { store.runHandler(prID: Self.prID, mode: mode, event: nil) }  // from a pop-up or a menu
        XCTAssertEqual(store.automationStore.load().deliveries.count, 1)
        await settle(store, 3)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(words(store), "Agent running")
        store.runHandler(prID: Self.prID, mode: .resume, event: nil)
        await settle(store, 2)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(captured.shown, [thread1], "a click while it runs shows it")

        await store.lookAtClicked(now: t.addingTimeInterval(20))
        XCTAssertEqual(words(store), "Agent running", "not there yet")
        try open()
        await settle(store)  // the resume is confirmed
        XCTAssertTrue(store.automationStore.load().deliveries.isEmpty)
        await store.lookAtClicked(now: t.addingTimeInterval(25))
        XCTAssertEqual(words(store), "Agent running")
        try FileManager.default.removeItem(at: live)
        let end = t.addingTimeInterval(54)
        await store.lookAtClicked(now: end)
        XCTAssertEqual(words(store), "Agent running", "one look may miss it")
        await store.lookAtClicked(now: end.addingTimeInterval(5))
        let step = try XCTUnwrap(store.agentStep(pr(store)))
        XCTAssertEqual(step.words, "Agent finished \(end.formatted(date: .omitted, time: .shortened))")
        XCTAssertEqual([step.title, step.short], ["Resume Session", "Resume"], "with Resume again beside it")
        XCTAssertNotNil(step.run)
        await store.lookAtClicked(now: end.addingTimeInterval(14 * 60))
        XCTAssertNotNil(words(store))
        await store.lookAtClicked(now: end.addingTimeInterval(16 * 60))
        XCTAssertNil(words(store), "for a while only")
        XCTAssertTrue(store.clickedRuns.isEmpty)
        assertNoFailures()
    }

    func test_aFailedStartAndAnUnseenSessionLeaveTheButton() async throws {
        let store = linked(target: .terminal), t = Date()
        store.launcher = { _ in ("no such app", "") }
        store.limitSink = { _, _, _ in }
        click(store)
        await settle(store, 4)
        XCTAssertTrue(store.clickedRuns.isEmpty, "the notice says why")
        XCTAssertNotNil(store.agentStep(pr(store))?.run)

        let other = linked(target: .terminal)
        click(other)
        await settle(other, 14)  // 11 seconds each
        XCTAssertTrue(other.automationStore.load().deliveries.isEmpty)
        await other.lookAtClicked(now: t.addingTimeInterval(60))
        XCTAssertEqual(words(other), "Agent running")
        await other.lookAtClicked(now: t.addingTimeInterval(200))
        XCTAssertNil(words(other), "never seen: say nothing")
    }

    func test_aNewSessionSaysTheSame() async {
        let store = makeStore(targets: [Self.target("t", .terminal)], handler: true) { $0.handler.workingDirectory = self.work.path }
        let plans = await capture(store) {
            store.runHandler(prID: Self.prID, mode: .handle, event: nil)
            XCTAssertEqual(words(store), "Starting…")
            store.runHandler(prID: Self.prID, mode: .handle, event: nil)
        }
        XCTAssertEqual(plans.count, 1)
        XCTAssertEqual(words(store), "Agent running")
    }

    /// "Buttons you click open and show": also a resumed session, with automatic runs and the session itself set to stay behind.
    func test_aClickedResumeOpensInFront() async {
        for (auto, own) in [(OpenFocus.keep, OpenFocus?.none), (.keep, .keep), (.show, .keep)] {
            let store = linked(autoFocus: auto, focus: own), before = captured.plans.count
            click(store)
            await settle(store, 3)
            XCTAssertEqual(captured.plans.dropFirst(before).map(\.focus), [.show], "\(auto) \(String(describing: own))")
        }
    }

    func test_onlyAClickSaysThatSomebodyWaits() async throws {
        let store = linked()
        click(store)
        await settle(store, 3)
        XCTAssertTrue(try XCTUnwrap(captured.plans.last).promptText.contains(Scenario.startedByHand), "a click")
        let auto = linked()
        var r = rule("Re-review", target: "t", linked: true)
        r.prompt = "x {session_life_note}"
        auto.mutateAutomationFile { $0.automations = [r] }
        let event = PREvent(id: "rr1", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        auto.startAutomatic([AutomationMatcher.Match(automation: r, pr: pr(auto), event: event)])
        await settle(auto, 3)
        XCTAssertEqual(captured.plans.last?.promptText.contains("x When a round on this"), true)
        XCTAssertNil(auto.clickedRuns[Self.prID], "a run that started by itself is no click")
    }

    func test_whatOneLookMeans() {
        let t = Date(timeIntervalSince1970: 1_000_000)
        var run = ClickedRun(name: "Handle with Agent", place: Self.target("t", .terminal), agent: .claude, session: "s", at: t)
        run.phase = .running
        XCTAssertTrue(run.look(.working, now: t + 10))
        XCTAssertTrue(run.look(.open, now: t + 20))
        XCTAssertEqual(run.phase, .running, "between two turns")
        XCTAssertTrue(run.look(.open, now: t + 30))
        XCTAssertEqual(run.phase, .idle(since: t + 20))
        XCTAssertEqual(run.ended, "Agent idle")
        XCTAssertFalse(run.goesOn, "a click sends it on")
        XCTAssertTrue(run.look(.working, now: t + 40))
        XCTAssertEqual(run.phase, .running)
        XCTAssertTrue(run.look(.unknown, now: t + 600), "one unclear look, long after the start")
        XCTAssertTrue(run.look(.working, now: t + 605))
        XCTAssertTrue(run.look(.unknown, now: t + 700))
        XCTAssertFalse(run.look(.unknown, now: t + 800), "nothing is known any more")
        XCTAssertTrue(run.look(.gone, now: t + 50))
        XCTAssertTrue(run.look(.gone, now: t + 55))
        XCTAssertEqual(run.phase, .finished(at: t + 50))
    }

    // MARK: What a click may still do meanwhile

    private func event(_ id: String) -> PREvent {
        PREvent(id: id, prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
    }

    func test_runNowOnTwoRulesStartsBoth() async {
        let store = makeStore(targets: [Self.target("t", .terminal)]), rules = [rule("One", target: "t"), rule("Two", target: "t")]
        store.mutateAutomationFile { file in
            file.automations = rules
            file.queuedRuns = rules.map { QueuedRun(automationID: $0.id, event: self.event("rr1"), delay: .init(since: Date(), rule: $0.name, item: self.pr(store).ref)) }
        }
        let plans = await capture(store, runs: 2) { for id in store.delayed(Self.prID).map(\.id) { store.runDelayed(id) } }
        XCTAssertEqual(plans.count, 2, "the second one was taken out of the list and never ran")
        XCTAssertEqual(Set(store.automationStore.load().runs.map(\.automationID)), Set(rules.map(\.id)))
        assertNoFailures()
    }

    func test_aClickCountsWhilePullPingIsPaused() async {
        let store = linked(), r = rule("Re-review", target: "t", linked: true)
        store.mutateAutomationFile { $0.automations = [r] }
        store.settings.pausedUntil = Date().addingTimeInterval(3600)
        store.startAutomatic([AutomationMatcher.Match(automation: r, pr: pr(store), event: event("rr1"))])
        await settle(store, 3)
        XCTAssertEqual(captured.plans.count, 0, "what started by itself waits")
        store.mutateAutomationFile { $0.deliveries = [] }
        store.run(r, prID: Self.prID, event: event("rr2"))
        await settle(store, 3)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(words(store), "Agent running")
    }

    /// The second click's run is the one the card shows; the first one's is still neither held (paused) nor dropped (muted).
    func test_aSecondClickLeavesTheFirstOnesRunAlone() async {
        for paused in [true, false] {
            let store = linked(), rules = [rule("One", target: "t", linked: true), rule("Two", target: "t", linked: true)]
            store.mutateAutomationFile { file in
                file.automations = rules
                file.queuedRuns = rules.map { QueuedRun(automationID: $0.id, event: self.event("rr1"), delay: .init(since: Date(), rule: $0.name, item: self.pr(store).ref)) }
            }
            if paused { store.settings.pausedUntil = Date().addingTimeInterval(3600) } else { store.setTracked { $0.prs[Self.prID]?.muted = true } }
            for id in store.delayed(Self.prID).map(\.id) { store.runDelayed(id) }
            await settle(store)
            let first = store.automationStore.load().deliveries
            XCTAssertEqual(first.map(\.ruleName).sorted(), ["One", "Two"], "paused \(paused)")
            XCTAssertTrue(first.allSatisfy { $0.notRunningSince != nil }, "both were looked at, paused \(paused)")
            XCTAssertEqual(store.clickedDeliveries, Set(first.map(\.key)))
            store.mutateAutomationFile { $0.deliveries = [] }
        }
        assertNoFailures()
    }

    func test_tryRunsAgainWhileTheFirstOneRuns() async throws {
        let store = makeStore(targets: [Self.target("t", .terminal)]), r = rule("One", target: "t")
        _ = await capture(store) { store.run(r, prID: Self.prID, event: nil, trying: true) }
        try await Task.sleep(for: .seconds(1.1))
        let again = await capture(store) { store.run(r, prID: Self.prID, event: nil, trying: true) }
        XCTAssertEqual(again.count, 1, "maybe with another prompt")
    }

    func test_startingNeverStays() async {
        let store = linked(), t = Date()
        store.clickedRuns[Self.prID] = ClickedRun(name: "x", place: Self.target("t", .terminal), agent: .codex, session: nil, at: t)
        store.launching.insert("x|\(Self.prID)|e")
        await store.lookAtClicked(now: t + 60)
        XCTAssertEqual(words(store), "Starting…")
        await store.lookAtClicked(now: t + 100)
        XCTAssertNotNil(store.agentStep(pr(store))?.run)
    }

    /// Codex does not say whether it works: a window left open must not hold the button.
    func test_anOpenCodexSessionGivesTheButtonBack() async throws {
        let store = linked(), t = Date()
        click(store)
        await settle(store, 3)
        try open()
        await settle(store)
        await store.lookAtClicked(now: t + 50)
        XCTAssertEqual(words(store), "Agent running")
        await store.lookAtClicked(now: t + 145)
        XCTAssertNil(words(store))
        XCTAssertNotNil(store.agentStep(pr(store))?.run)
    }

    func test_somethingNewGoesToTheRunningSessionAndAClosedOneIsResumed() async throws {
        let store = linked()
        func taken() -> Int { store.automationStore.load().runs.count }
        store.runHandler(prID: Self.prID, mode: .resume, event: event("c1"))
        await settle(store, 3)
        try open()
        await settle(store)
        await store.lookAtClicked()
        XCTAssertEqual(taken(), 1)
        store.runHandler(prID: Self.prID, mode: .resume, event: event("c1"))
        store.runHandler(prID: Self.prID, mode: .resume, event: nil)
        XCTAssertEqual(taken(), 1, "the same again")
        try FileManager.default.removeItem(at: live)
        try await Task.sleep(for: .seconds(1.1))  // a manual run's id has the second
        store.runHandler(prID: Self.prID, mode: .resume, event: nil)
        XCTAssertEqual(taken(), 2, "closed a moment ago")
        await settle(store, 3)
        XCTAssertEqual(words(store), "Agent running")
        try await Task.sleep(for: .seconds(1.1))
        store.runHandler(prID: Self.prID, mode: .resume, event: event("c2"))
        XCTAssertEqual(taken(), 3, "a new comment")
    }

    func test_itLooksForTheLinkedSessionsAgent() async {
        let store = linked()
        store.mutateAutomationFile { $0.handler.agent = .claude }
        click(store)
        XCTAssertEqual(store.clickedRuns[Self.prID]?.agent, .codex)
        await settle(store, 3)
        XCTAssertEqual(store.clickedRuns[Self.prID]?.agent, .codex)
    }

    // MARK: The panel

    /// 0.15.0: the panel came back empty. A tooltip that opened after it had closed brought its window on screen again.
    func test_aLateTooltipNeverBringsAClosedWindowBack() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        (window.alphaValue, window.ignoresMouseEvents) = (0, true)
        let floats = PDFloatPanels(), tip = floats.floats.tip
        window.orderBack(nil)
        floats.attach(window)
        window.orderOut(nil)
        tip("Late", CGRect(x: 1, y: 1, width: 5, height: 5))
        XCTAssertFalse(window.isVisible)
        XCTAssertEqual(window.childWindows?.count ?? 0, 0)
        floats.hideAll()
        window.close()
    }

    func test_theClosingPanelTakesNoMoreTooltips() {
        let status = StatusItem(), content = NSViewController(), window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        (window.alphaValue, window.ignoresMouseEvents) = (0, true)
        window.orderBack(nil)  // still on screen: it fades
        status.floats.attach(window)
        content.view = NSView()
        status.popover.contentViewController = content
        window.contentView = content.view
        XCTAssertTrue(content.view.window === window, "HARNESS")
        (status as NSPopoverDelegate).popoverWillClose?(Notification(name: NSPopover.willCloseNotification))
        status.floats.floats.tip("Late", CGRect(x: 1, y: 1, width: 5, height: 5))
        XCTAssertEqual(window.childWindows?.count ?? 0, 0)
        window.close()
    }
}
