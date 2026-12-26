import XCTest
@testable import PullPing
@testable import PullPingCore

/// A found earlier session on the buttons: one that worked on the item is resumed, one that only mentions it is a second choice,
/// by its name; and a click does what its label says.
@MainActor
final class EarlierSessionTests: StoreQACase {
    private func store(_ tier: String?) -> Store {
        let store = makeStore(targets: [Self.target("t", .ghostex)], handler: true)
        store.mutateAutomationFile { $0.handler.workingDirectory = self.work.path }
        let found = tier.map {
            SessionCandidate(agent: .codex, sessionID: thread1, transcript: "/x.jsonl", launchDir: work.path, workDir: work.path, title: "Menu-bar look",
                             branch: "", tier: $0, modifiedAt: Date().addingTimeInterval(-7200), mayBeOpen: false)
        }
        store.found[Self.prID] = (found, 1, Date())
        return store
    }

    func test_aMentionIsASecondChoiceByItsName() throws {
        let store = store("mention"), item = pr(store)
        let step = try XCTUnwrap(store.agentStep(item))
        XCTAssertEqual([step.title, step.short], ["New Session", "New"])
        let actions = store.handlerActions(item, event: nil, scenario: nil)
        XCTAssertEqual(actions.prefix(2).map(\.title), ["New Session", "Resume “Menu-bar look”"])
        XCTAssertTrue(actions[1].help?.contains("only mentions") ?? false)
        let items = try XCTUnwrap(store.handlerSections(item).first?.items.map(\.title))
        XCTAssertEqual(items.first, "New Session")
        XCTAssertTrue(items[1].hasPrefix("Resume “Menu-bar look” (\(thread1.prefix(4))…, "), items[1])
    }

    func test_oneThatWorkedOnItIsResumed() throws {
        let store = store("worked"), item = pr(store)
        XCTAssertEqual(store.agentStep(item)?.title, "Resume Earlier")
        XCTAssertEqual(store.handlerActions(item, event: nil, scenario: nil).prefix(2).map(\.title), ["Resume Earlier", "New Session"])
    }

    /// Every New Session button and menu item, whatever was found: a new session, no link to the old one, and no word in its prompt
    /// that sends it back there.
    func test_aClickOnNewSessionStartsOne() async throws {
        for tier in ["pr-link", "worked", "mention"] {
            let clicks: [(Store) -> Void] = [
                { s in s.handlerActions(self.pr(s), event: nil, scenario: nil).first { $0.title == "New Session" }?.run() },
                { s in s.perform(.new(target: "t"), prID: Self.prID, event: nil) },
            ] + (tier == "mention" ? [{ s in s.agentStep(self.pr(s))?.run?() }] : [])
            for click in clicks {
                let store = store(tier)
                let plans = await capture(store) { click(store) }
                let plan = try XCTUnwrap(plans.first, tier)
                XCTAssertEqual(plans.count, 1)
                XCTAssertFalse(plan.promptText.contains("session find") || plan.promptText.contains("session resume"), plan.promptText)
                XCTAssertFalse("\(plan)".contains(thread1), tier)
                XCTAssertNotEqual(store.link(for: pr(store))?.sessionID, thread1)
                XCTAssertTrue(store.automationStore.load().deliveries.isEmpty)
            }
        }
        assertNoFailures()
    }

    /// Activity said "(new session) → resumed" for a click on Resume.
    func test_activityNamesTheResumedSession() async throws {
        let store = store("worked")
        store.agentStep(pr(store))?.run?()
        for look in 0..<4 {
            if look == 3 {  // reopened: this test process holds the session
                let me = try XCTUnwrap(LiveProcess(getpid())), live = sandbox.appendingPathComponent("live")
                try Live.register(LiveAgent(agent: "codex", pid: me.pid, started: me.started, conversation: thread1, cwd: work.path, updatedAt: Date()), in: live)
                try Live.write(Live.encoder.encode(me), to: Live.lock(me.pid, in: live))
            }
            store.followDeliveries()
            for _ in 0..<250 where store.following { try? await Task.sleep(for: .milliseconds(10)) }
        }
        try? await Task.sleep(for: .milliseconds(100))
        let lines = store.activity.filter { $0.prID == Self.prID && $0.kind == .handler }.compactMap(\.automation)
        XCTAssertGreaterThan(lines.count, 1)
        XCTAssertFalse(lines.contains { $0.contains("new session") }, "\(lines)")
    }
}
