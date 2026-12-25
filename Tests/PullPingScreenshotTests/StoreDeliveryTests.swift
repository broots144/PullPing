import XCTest
@testable import PullPing
@testable import PullPingCore

/// Runs for a linked session, with a live folder in the sandbox and this test process as the "agent" that holds the session.
@MainActor
final class StoreDeliveryTests: StoreQACase {
    var live: URL { sandbox.appendingPathComponent("live") }
    var notices: [(title: String, text: String, actions: [PanelAction])] = []

    func linkedStore(_ configure: (inout AutomationFile) -> Void = { _ in }) -> (Store, Automation) {
        let r = rule("Re-review", target: "terminal", linked: true)
        let store = makeStore { $0.automations = [r]; configure(&$0) }
        store.mutateAutomationFile { $0.setLink(self.link(store)) }
        store.limitSink = { [weak self] in self?.notices.append(($0, $1, $2)) }
        return (store, r)
    }

    @discardableResult
    func open(connected: Bool, asking: Bool = false, conversation: String = "thread-1") throws -> LiveAgent {
        let me = try XCTUnwrap(LiveProcess(getpid()))
        let agent = LiveAgent(agent: "codex", pid: me.pid, started: me.started, conversation: conversation, name: "review of 12", cwd: work.path, asking: asking, updatedAt: Date())
        try Live.register(agent, in: live)
        if connected { try Live.write(Live.encoder.encode(me), to: Live.lock(me.pid, in: live)) }
        return agent
    }

    func event(_ id: String) -> PREvent {
        PREvent(id: id, prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
    }

    func settle(_ store: Store, looks: Int = 1) async {
        for _ in 0..<looks {
            store.followDeliveries()
            for _ in 0..<250 where store.following { try? await Task.sleep(for: .milliseconds(10)) }
        }
    }

    func start(_ store: Store, _ r: Automation, _ id: String) async {
        store.startAutomatic([AutomationMatcher.Match(automation: r, pr: pr(store), event: event(id))])
        for _ in 0..<250 where store.following { try? await Task.sleep(for: .milliseconds(10)) }
    }

    func lines(_ store: Store) async -> [String] {
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        return store.activity.compactMap(\.error)
    }

    func inbox() -> [LiveEvent] { Live.inbox(of: getpid(), in: live) }

    func testAConnectedSessionGetsTheEventAndNothingStarts() async throws {
        let (store, r) = linkedStore()
        let agent = try open(connected: true)
        await start(store, r, "rr1")
        await settle(store)
        let pushed = inbox()
        XCTAssertEqual(pushed.count, 1, "once")
        let one = try XCTUnwrap(pushed.first)
        XCTAssertTrue(one.line.hasPrefix("PullPing (Re-review): "), one.line)
        XCTAssertTrue(one.line.contains("pullping live show \(one.id)"))
        XCTAssertTrue(one.prompt.contains(pr(store).url.absoluteString))
        _ = Live.take(one, by: "listener", for: agent, now: Date(), in: live)
        await settle(store)
        try Live.markRead(one.id, in: live)
        await settle(store)
        XCTAssertTrue(store.automationStore.load().deliveries.isEmpty)
        XCTAssertEqual(captured.plans.count, 0)
        XCTAssertEqual(store.automationStore.load().runs.filter(\.ok).count, 1)
        let log = await lines(store)
        XCTAssertEqual(log.filter { $0.contains("its session") }, ["sent to its session", "read by its session"])
        XCTAssertEqual(notices.count, 0)
        assertNoFailures()
    }

    func testAQuestionShowsANoticeAtOnce() async throws {
        let (store, r) = linkedStore()
        let agent = try open(connected: true, asking: true)
        await start(store, r, "rr1")
        _ = Live.take(try XCTUnwrap(inbox().first), by: "listener", for: agent, now: Date(), in: live)
        await settle(store, looks: 2)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].text.contains("has a question open for you"), notices[0].text)
    }

    func testAnOpenSessionWithoutAConnectionIsNeverResumed() async throws {
        let (store, r) = linkedStore()
        try open(connected: false)
        await start(store, r, "rr1")
        await settle(store, looks: 8)
        XCTAssertEqual(captured.plans.count, 0)
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].title.contains("#12") || notices[0].title.contains("#"), notices[0].title)
        XCTAssertTrue(notices[0].text.contains("id thread-1") && notices[0].text.contains("no live connection") && notices[0].text.contains("process \(getpid())"), notices[0].text)
        XCTAssertEqual(notices[0].actions.map(\.title), ["Retry", "Copy Resume Command", "Handle with Another Session"], "Terminal can't show a window")
        // The listener comes back: the same event, not another one.
        try open(connected: true)
        await settle(store)
        XCTAssertEqual(inbox().count, 1)
        // It closes instead: taken back, then resumed after the second look.
        unlink(Live.registry(getpid(), in: live).path)
        await settle(store, looks: 4)
        XCTAssertTrue(inbox().isEmpty)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(captured.plans.first?.cwd, work.path)
        assertNoFailures()
    }

    func testTwoEventsStartOneResumeAndTheSecondIsPushedWhenItIsUp() async throws {
        let (store, r) = linkedStore()
        await start(store, r, "rr1")
        store.mutateAutomationFile { $0.runs = [] }  // no cooldown here: only the router is under test
        await start(store, r, "rr2")
        await settle(store, looks: 3)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertTrue(captured.plans[0].script.contains("resume 'thread-1'"))
        try open(connected: true)
        await settle(store, looks: 2)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(inbox().count, 1)
        XCTAssertEqual(store.automationStore.load().deliveries.map(\.eventID), ["rr2"])
    }

    func testAFailedResumeSaysWhyAndRetryStartsOneMore() async throws {
        let (store, r) = linkedStore()
        let log = captured
        store.launcher = { plan in log.plans.append(plan); return (log.plans.count == 1 ? "no such app" : nil, "") }
        await start(store, r, "rr1")
        await settle(store, looks: 6)
        XCTAssertEqual(captured.plans.count, 1, "no second try by itself")
        XCTAssertEqual(store.automationStore.load().runs.map(\.ok), [false], "a failed start of the rule")
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].text.contains("the terminal command failed: no such app"), notices[0].text)
        XCTAssertEqual(notices[0].actions.map(\.title), ["Retry", "Resume Session", "Copy Resume Command", "Handle with Another Session"])
        notices[0].actions[0].run()
        for _ in 0..<100 where captured.plans.count < 2 { await settle(store); try? await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(captured.plans.count, 2)
        XCTAssertEqual(captured.plans[1].promptText, captured.plans[0].promptText)
    }

    func testAnotherSessionTakesOverWithTheSamePromptAndMovesTheLinkItself() async throws {
        let (store, r) = linkedStore()
        try open(connected: false)
        await start(store, r, "rr1")
        await settle(store, looks: 8)
        try XCTUnwrap(notices.first?.actions.last).run()
        for _ in 0..<100 where captured.plans.isEmpty { try? await Task.sleep(for: .milliseconds(20)) }
        let plan = try XCTUnwrap(captured.plans.first)
        XCTAssertFalse(plan.script.contains("resume 'thread-1'"))
        XCTAssertTrue(plan.promptText.contains("thread-1") && plan.promptText.contains("no live connection") && plan.promptText.contains("pullping live retry"), plan.promptText)
        XCTAssertFalse(plan.promptText.contains("{lost_"))
        XCTAssertTrue(plan.promptText.contains("PullPing automation \"Re-review\""), "the rule's own prompt")
        await settle(store, looks: 2)
        let p = pr(store)
        XCTAssertEqual(store.automationStore.load().link(for: p.repo, number: p.number)?.sessionID, "thread-1")
        XCTAssertTrue(inbox().isEmpty, "the old session no longer gets it")
        store.mutateAutomationFile { $0.setLink(self.link(store, session: "thread-2")) }
        await settle(store)
        XCTAssertTrue(store.automationStore.load().deliveries.isEmpty)
        XCTAssertEqual(captured.plans.count, 1)
    }

    func testATakeOverThatDoesNotStartGivesTheEventBack() async throws {
        let (store, r) = linkedStore()
        try open(connected: false)
        await start(store, r, "rr1")
        await settle(store, looks: 8)
        let log = captured
        store.launcher = { plan in log.plans.append(plan); return ("no such app", "") }
        store.failureSink = { _, _ in }
        try XCTUnwrap(notices.first?.actions.last).run()
        for _ in 0..<100 where captured.plans.isEmpty || store.following { try? await Task.sleep(for: .milliseconds(20)) }
        await settle(store, looks: 3)
        XCTAssertNil(store.automationStore.load().deliveries.first?.tookOverAt)
        XCTAssertEqual(inbox().count, 1, "it waits for the old session again")
    }

    /// The new session's `live retry`: a session that was told and never reads (a usage limit) is not "delivered".
    func testRetryBelievesOnlyAReader() async throws {
        let (store, r) = linkedStore()
        let agent = try open(connected: true)
        await start(store, r, "rr1")
        let told = try XCTUnwrap(inbox().first)
        _ = Live.take(told, by: "listener", for: agent, now: Date(), in: live)
        store.mutateAutomationFile { $0.deliveries[0].tookOverAt = Date() }
        let desk = DeliveryDesk(store: store.automationStore, env: store.liveEnvironment), waiting = store.automationStore.load().deliveries[0]
        let answer = await desk.reach(waiting, retry: true, confirm: true, runsDir: work, home: work.path, installed: { _ in true }, readLimit: 1) { _ in "no launch expected" }
        guard case .unreachable = answer else { return XCTFail("\(answer)") }
        XCTAssertTrue(desk.takeOver(waiting, since: Date()))
        let late = try LiveCLI.run(["show", told.id, "--any"], store: store.automationStore, env: store.liveEnvironment, now: Date())
        XCTAssertTrue(late.output.contains("another session handles this event now"), late.output)
        XCTAssertNotNil(store.automationStore.load().deliveries.first?.tookOverAt)
    }

    func testAHeadsUpGoesToTheConnectedSessionOnly() async throws {
        let (store, r) = linkedStore()
        let match = AutomationMatcher.Match(automation: r, pr: pr(store), event: event("push"))
        store.sendHeadsUps([match], agents: [try open(connected: false)])
        XCTAssertTrue(inbox().isEmpty)
        store.sendHeadsUps([match], agents: [try open(connected: true)])
        XCTAssertEqual(inbox().map(\.prompt), [""])
        XCTAssertTrue(inbox()[0].line.contains("while your first review is not posted yet"))
        let log = await lines(store)
        XCTAssertEqual(log.count, 2)
    }

    func testALinkTakesItsSessionsName() async throws {
        let (store, _) = linkedStore()
        try open(connected: true)
        store.lookAtSessions()
        for _ in 0..<100 where store.automationFile.sessions.first?.name == nil { try? await Task.sleep(for: .milliseconds(10)) }
        XCTAssertEqual(store.automationStore.load().sessions.first?.name, "review of 12")
    }

    func testARuleTurnedOffDeliversNothingMore() async throws {
        let (store, r) = linkedStore()
        await start(store, r, "rr1")
        store.mutateAutomationFile { $0.automations[0].enabled = false }
        await settle(store, looks: 3)
        XCTAssertEqual(captured.plans.count, 0)
        XCTAssertTrue(store.automationStore.load().deliveries.isEmpty)
    }
}
