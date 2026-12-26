import XCTest
@testable import PullPingCore

final class DeliveryTests: QACase {
    typealias Action = Delivery.Action
    let t0 = Date(timeIntervalSince1970: 1_800_000_000)
    let rule = UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!

    func agent(_ conversation: String = "conv-1", pid: Int32 = 7, asking: Bool = false) -> LiveAgent {
        LiveAgent(agent: "claude", pid: pid, started: 100, conversation: conversation, cwd: "/w", asking: asking, updatedAt: t0)
    }
    func record(_ event: String = "e1", pr: String = "PR_1", conversation: String = "conv-1", agent: AgentKind = .claude, state: PendingDelivery.State? = nil) -> PendingDelivery {
        var r = PendingDelivery(ruleID: rule, ruleName: "Re-review", prID: pr, url: "https://github.com/o/r/pull/12", repo: "o/r", number: 12, eventID: event,
                                label: "New commits", actor: "ann", head: "0123456789abcdef", conversation: conversation, agent: agent, cwd: "/Users/me/code",
                                prompt: "PullPing (Re-review): do it", createdAt: t0)
        if let state { r.state = state }
        return r
    }
    var pushed: PendingDelivery.State { .pushed(pid: 7, started: 100, at: t0) }
    func facts(_ change: (inout Delivery.Facts) -> Void = { _ in }) -> Delivery.Facts {
        var f = Delivery.Facts()
        change(&f)
        return f
    }
    /// Pushed to a live, connected agent.
    func at(_ event: EventState, _ change: (inout Delivery.Facts) -> Void = { _ in }) -> Delivery.Facts {
        facts { ($0.agent, $0.receiver, $0.connected, $0.event) = (agent(), agent(), true, event); change(&$0) }
    }
    func taken(_ after: TimeInterval = 0) -> EventState { .taken(by: "listen", at: t0 + after) }
    func link(_ conversation: String) -> SessionLink {
        SessionLink(pr: PRRef(repo: "o/r", number: 12), agent: .claude, sessionID: conversation, cwd: "/new", setAt: t0, source: "cli", by: "")
    }
    func look(_ list: inout [PendingDelivery], _ i: Int, _ f: Delivery.Facts, after: TimeInterval, run: String = "run") -> [Action] {
        Delivery.follow(list[i], in: &list, facts: f, runID: run, now: t0 + after)!.actions
    }
    func look(_ list: inout [PendingDelivery], _ f: Delivery.Facts, after: TimeInterval) -> [Action] { look(&list, 0, f, after: after) }
    func look(_ r: PendingDelivery, _ f: Delivery.Facts, after: TimeInterval) -> [Action] {
        var list = [r]
        return look(&list, f, after: after)
    }
    /// Two looks at a conversation that runs nowhere: launched at `after` + 10.
    func launch(_ list: inout [PendingDelivery], after: TimeInterval = 0) {
        XCTAssertEqual(look(&list, facts(), after: after), [.wait(.secondLook, until: t0 + after + 10)])
        XCTAssertEqual(look(&list, facts(), after: after + 10).last, .resume(runID: "run"))
    }

    // Routing table
    func testRoute() {
        func route(_ change: (inout Snapshot) -> Void) -> Route {
            var s = Snapshot(now: t0)
            change(&s)
            return Delivery.route(s)
        }
        XCTAssertEqual(route { $0.launchedAt = t0 - 20 }, .wait(.starting, until: t0 + 5), "row 1")
        XCTAssertEqual(route { ($0.launchedAt, $0.runningElsewhere) = (t0 - 88, true) }, .wait(.starting, until: t0 + 2), "row 1, up but not registered yet")
        XCTAssertEqual(route { ($0.agent, $0.connected) = (agent(), true) }, .push(to: agent(), connected: true), "row 2")
        XCTAssertEqual(route { ($0.agent, $0.launchedAt) = (agent(), t0 - 5) }, .push(to: agent(), connected: false), "row 3, also right after a resume")
        XCTAssertEqual(route { ($0.runningElsewhere, $0.notRunningSince) = (true, t0 - 60) }, .wait(.noConnection, until: t0 + 15), "row 4")
        XCTAssertEqual(route { _ in }, .wait(.secondLook, until: t0 + 10), "row 5, first look")
        XCTAssertEqual(route { $0.notRunningSince = t0 - 4 }, .wait(.secondLook, until: t0 + 6))
        XCTAssertEqual(route { $0.notRunningSince = t0 - 10 }, .resume, "row 5, second look")
        XCTAssertEqual(route { $0.notRunningSince = t0 - 3600 }, .wait(.secondLook, until: t0 + 10), "the first look is too old")
        XCTAssertEqual(route { ($0.agent, $0.tookOverAt) = (agent(), t0 - 60) }, .wait(.takeOver, until: t0 + 840))
        XCTAssertEqual(route { ($0.agent, $0.tookOverAt) = (agent(), t0 - 900) }, .push(to: agent(), connected: false))
    }

    // After a push
    func testTakenThenRead() {
        var list = [record()]
        XCTAssertEqual(look(&list, facts { ($0.agent, $0.connected) = (agent(), true) }, after: 0), [.push(agent())])
        XCTAssertEqual(list[0].state, pushed)
        XCTAssertEqual(look(&list, at(.inbox), after: 1), [])
        XCTAssertEqual(look(&list, at(taken(2)), after: 3), [.log("sent to its session")])
        XCTAssertEqual(look(&list, at(taken(2)), after: 4), [], "logged once")
        XCTAssertEqual(look(&list, at(.read), after: 9), [.log("read by its session"), .done(.read)])
        XCTAssertEqual(list, [])
    }

    func testNoReader() {
        var list = [record(state: pushed)]
        XCTAssertEqual(look(&list, at(.inbox) { $0.connected = false }, after: 5), [.wait(.noConnection, until: t0 + 60)], "no listener")
        XCTAssertEqual(look(&list, at(.inbox), after: 14), [])
        XCTAssertEqual(look(&list, at(.inbox), after: 15), [.wait(.noConnection, until: t0 + 60)], "connected, but nobody took it")
        XCTAssertEqual(look(&list, at(.inbox), after: 60), [.notice(.noConnection)])
        XCTAssertEqual(look(&list, at(.inbox), after: 90), [], "shown once")
        XCTAssertEqual(look(&list, at(taken(100)), after: 100), [.log("sent to its session"), .clearNotice], "the Stop hook handed it over")
    }

    func testQuestionOpen() {
        var list = [record(state: pushed)]
        let asking = at(taken()) { $0.receiver = agent(asking: true) }
        XCTAssertEqual(look(&list, asking, after: 1), [.log("sent to its session"), .notice(.question)])
        XCTAssertEqual(look(&list, asking, after: 4000), [], "never rung, never another notice, while it is open")
        XCTAssertEqual(look(&list, at(.read), after: 4001), [.clearNotice, .log("read by its session"), .done(.read)])
    }

    func testRingOnceThenNotPickedUp() {
        var list = [record(state: pushed)]
        XCTAssertEqual(look(&list, at(taken()), after: 299), [.log("sent to its session")])
        XCTAssertEqual(look(&list, at(taken()) { $0.busy = true }, after: 300), [], "it reads at its next step")
        XCTAssertEqual(look(&list, at(taken()), after: 300), [.ring(agent())])
        XCTAssertEqual(look(&list, at(.inbox), after: 301), [])
        XCTAssertEqual(look(&list, at(taken(301)), after: 600), [])
        XCTAssertEqual(look(&list, at(taken(301)), after: 601), [.notice(.notPickedUp)])
        XCTAssertEqual(look(&list, at(taken(301)), after: 5000), [], "no second ring")
        XCTAssertEqual(look(record(state: pushed), at(taken()) { $0.repeated = true }, after: 400), [.log("sent to its session")], "the Stop hook's repeat counts")
        XCTAssertEqual(look(record(state: pushed), at(taken()) { $0.repeated = true }, after: 600), [.log("sent to its session"), .notice(.notPickedUp)])
    }

    func testTakenUnreadAndAgentEnded() {
        for receiver in [nil, agent("conv-2")] {  // closed; `/clear` in that window
            var list = [record(state: pushed)]
            let first = list[0].id
            XCTAssertEqual(look(&list, facts { ($0.event, $0.receiver) = (taken(), receiver) }, after: 5),
                           [.log("sent to its session"), .log("not read by its session, trying again"), .wait(.secondLook, until: t0 + 15)])
            XCTAssertEqual(list[0].id, first + "-2")
            XCTAssertEqual(look(&list, facts(), after: 15), [.resume(runID: "run")])
        }
    }

    func testUndeliveredAndAgentEndedOrMoved() {
        for receiver in [nil, agent("conv-2")] {
            var list = [record(state: pushed)]
            XCTAssertEqual(look(&list, facts { ($0.event, $0.receiver) = (.inbox, receiver) }, after: 5), [.withdraw(pid: 7)])
            XCTAssertEqual(list[0].attempt, 1, "not before the file is back")
            XCTAssertEqual(look(&list, facts { ($0.event, $0.receiver) = (.withdrawn, receiver) }, after: 5).last, .wait(.secondLook, until: t0 + 15))
            XCTAssertEqual(list[0].attempt, 2)
        }
        XCTAssertEqual(look(record(state: pushed), at(.inbox) { $0.link = link("conv-9") }, after: 5), [.withdraw(pid: 7)], "another session is linked now")
    }

    func testPushThatWasNeverWritten() {
        XCTAssertEqual(look(record(state: pushed), at(.unknown), after: 4), [])
        XCTAssertEqual(look(record(state: pushed), at(.unknown), after: 5), [.push(agent())])
    }

    // Resume
    func testResumeConfirmed() {
        for up in [facts { $0.agent = agent(pid: 8) }, facts { $0.runningElsewhere = true }, facts { $0.exit = (0, 3) }, facts { $0.exit = (1, 20) }] {
            var list = [record()]
            launch(&list)
            XCTAssertEqual(look(&list, facts(), after: 12), [.wait(.starting, until: t0 + 17)])
            XCTAssertEqual(look(&list, up, after: 14), [.log("resumed"), .done(.resumed)])
            XCTAssertEqual(list, [])
        }
    }

    func testResumeFails() {
        let cases: [(Delivery.Facts, TimeInterval, Delivery.Failure)] = [
            (facts { $0.launchError = "no such app" }, 11, .command("no such app")), (facts { $0.exit = (1, 2) }, 13, .endedAtOnce(code: 1)),
            (facts { $0.pluginKnown = true }, 100, .noSign)]
        for (f, after, why) in cases {
            var list = [record()]
            launch(&list)
            XCTAssertEqual(look(&list, f, after: after), [.failed(why), .notice(.notResumed)])
            for later in [120.0, 140, 9000] { XCTAssertEqual(look(&list, facts(), after: later), [], "no other start by itself") }
            if why == .noSign {
                var late = list
                XCTAssertEqual(look(&late, facts { $0.agent = agent() }, after: 9001), [.clearNotice, .log("resumed, late"), .done(.resumed)], "its window still holds the agent")
            }
            XCTAssertEqual(look(&list, facts { ($0.agent, $0.exit) = (agent(), (129, 95)) }, after: 9001), [.push(agent())], "the user opened it")
        }
    }

    func testNoSignProvesNothingWithoutThePlugin() {
        for (kind, known) in [(AgentKind.claude, false), (.codex, true)] {
            var list = [record(agent: kind)]
            launch(&list)
            XCTAssertEqual(look(&list, facts { $0.pluginKnown = known }, after: 99), [.wait(.starting, until: t0 + 100)])
            XCTAssertEqual(look(&list, facts { $0.pluginKnown = known }, after: 100), [.log("started, not confirmed"), .done(.unconfirmed)])
        }
    }

    /// Only the event that is in the late window's prompt came with it.
    func testALateWindowCarriesItsOwnEventOnly() {
        var list = [record("e1"), record("e2")]
        launch(&list)
        XCTAssertEqual(look(&list, facts { $0.pluginKnown = true }, after: 100), [.failed(.noSign), .notice(.notResumed)])
        XCTAssertEqual(look(&list, 1, facts(), after: 101), [.notice(.notResumed)])
        let up = facts { $0.agent = agent() }
        XCTAssertEqual(look(&list, 1, up, after: 130), [.push(agent())])
        XCTAssertEqual(look(&list, 0, up, after: 131), [.clearNotice, .log("resumed, late"), .done(.resumed)])
        // One that came later opens no second window while the first may still come up.
        var later = [record("e3")]
        XCTAssertEqual(look(&later, facts { $0.launchOpen = true }, after: 200), [.notice(.notResumed)])
        // Retry neither: its process is there.
        var one = [record("e1")]
        launch(&one)
        _ = look(&one, facts { $0.pluginKnown = true }, after: 100)
        XCTAssertEqual(Delivery.retry(one[0], in: &one, facts: facts { $0.runningElsewhere = true }, runID: "r", now: t0 + 110)?.actions, [.notice(.notResumed)])
        XCTAssertEqual(look(&one, up, after: 120).last, .done(.resumed))
    }

    func testRetry() {
        var list = [record()]
        (list[0].failure, list[0].notice, list[0].notRunningSince) = (.noSign, .notResumed, t0)
        XCTAssertEqual(Delivery.retry(list[0], in: &list, facts: facts(), runID: "again", now: t0 + 30)?.actions, [.resume(runID: "again")])
        list = [record(state: pushed)]
        XCTAssertEqual(Delivery.retry(list[0], in: &list, facts: at(taken()), runID: "r", now: t0 + 30)?.actions, [.ring(agent())], "delivered: rings at once")
        XCTAssertEqual(list[0].id, record().id, "no second try while the agent runs")
        XCTAssertEqual(Delivery.retry(list[0], in: &list, facts: at(taken()), runID: "r", now: t0 + 40)?.actions, [.log("sent to its session")], "once")
        XCTAssertNil(Delivery.retry(record(), in: &list, facts: facts(), runID: "r", now: t0))
    }

    /// An agent at a start-up notice, or between two processes of a wrapper, has no session file and no registration yet.
    func testAProcessStartedForTheConversationCountsAsOpen() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let env = ["HOME": home.path, "PULLPING_LIVE_DIR": home.appendingPathComponent("live").path], id = UUID().uuidString.lowercased()
        XCTAssertFalse(DeliveryDesk.running(id, agent: .claude, env: env, now: Date()))
        func start(_ arguments: [String]) throws -> Process {
            let p = Process()
            // Not /bin/sh: it starts bash in its place, and for a moment its arguments can't be read.
            (p.executableURL, p.arguments, p.standardInput) = (URL(fileURLWithPath: "/bin/bash"), arguments, Pipe())
            try p.run()
            return p
        }
        let quoting = try start(["-c", "sleep 20 # \(id)"])
        defer { quoting.terminate() }
        XCTAssertFalse(DeliveryDesk.running(id, agent: .claude, env: env, now: Date()), "a command that only quotes the id")
        // `read` is built in: a forked child would carry the same arguments until it runs its own program.
        let agent = try start(["-c", "read line", "claude", "--resume", id])
        defer { agent.terminate() }
        XCTAssertTrue(DeliveryDesk.running(id, agent: .claude, env: env, now: Date()))
        XCTAssertTrue(DeliveryDesk.running(id, agent: .codex, env: env, now: Date()))
        // After `/clear` that process holds another conversation.
        let live = Live.directory(env: env), me = try XCTUnwrap(LiveProcess(agent.processIdentifier))
        try Live.register(LiveAgent(agent: "claude", pid: me.pid, started: me.started, conversation: "other", cwd: "/", updatedAt: Date()), in: live)
        XCTAssertFalse(DeliveryDesk.running(id, agent: .claude, env: env, now: Date()))
    }

    // Another session
    func testTakeOver() {
        var list = [record("e1"), record("e2"), record("e3", pr: "PR_2")]
        list[0].tookOverAt = t0
        let old = facts { ($0.agent, $0.link) = (agent(), link("conv-1")) }
        XCTAssertEqual(look(&list, 0, old, after: 60), [.wait(.takeOver, until: t0 + 900)])
        XCTAssertEqual(look(&list, 1, old, after: 60), [.wait(.takeOver, until: t0 + 900)], "later events wait")
        XCTAssertEqual(look(&list, 2, facts { $0.agent = agent() }, after: 60), [.push(agent())], "another pull request does not")
        let moved = facts { ($0.agent, $0.link) = (agent(), link("conv-9")) }
        XCTAssertEqual(look(&list, 1, moved, after: 70), [.log("another session is linked now"), .wait(.secondLook, until: t0 + 70)])
        XCTAssertEqual([list[1].conversation, list[1].cwd], ["conv-9", "/new"])
        XCTAssertEqual(look(&list, 0, moved, after: 70), [.log("another session took over"), .done(.tookOver)])

        var late = record()
        late.tookOverAt = t0
        XCTAssertEqual(look(late, old, after: 900), [.log("the new session did not link itself in 15 minutes"), .done(.tookOver)])
        late.state = pushed
        XCTAssertEqual(look(late, at(.inbox), after: 5), [.withdraw(pid: 7)], "the old session must not get it too")
        list = [late]
        XCTAssertEqual(Delivery.retry(late, in: &list, facts: at(.withdrawn), runID: "r", now: t0 + 9)?.actions.last, .push(agent()), "live retry")
    }

    // Once only
    func testAnEventIsDeliveredOnce() {
        var list: [PendingDelivery] = []
        XCTAssertTrue(Delivery.add(record(), to: &list))
        XCTAssertFalse(Delivery.add(record(), to: &list))
        list[0].attempt = 2
        XCTAssertFalse(Delivery.add(record(), to: &list), "also during a second try")
        XCTAssertTrue(Delivery.add(record("e2"), to: &list))
        list = [record()]
        let open = facts { ($0.agent, $0.connected) = (agent(), true) }
        XCTAssertEqual(look(&list, open, after: 0), [.push(agent())])
        XCTAssertNil(Delivery.follow(record(), in: &list, facts: open, runID: "r", now: t0), "a second process that looked before the push")
        XCTAssertEqual(list[0].state, pushed)
    }

    func test_N02_anOpenConversationIsNeverResumedAndAClosedOneOnlyAfterASecondLook() {
        var seen: [String] = []
        for open in [facts { $0.agent = agent() }, facts { ($0.agent, $0.connected) = (agent(asking: true), true) }, facts { $0.runningElsewhere = true }] {
            for after in stride(from: 0.0, to: 86_400, by: 600) {
                var r = record()
                r.notRunningSince = t0 + after - 30
                XCTAssertFalse(look(r, open, after: after).contains(.resume(runID: "run")))
            }
        }
        // Open without a registration: it waits.
        XCTAssertEqual(look(record(), facts { $0.runningElsewhere = true }, after: 0), [.wait(.noConnection, until: t0 + 15)])
        // Gone: looked at twice, 10 seconds apart.
        var list = [record("e1"), record("e2", pr: "PR_2")]
        for after in [0.0, 9, 10] {
            let actions = look(&list, 0, facts(), after: after)
            seen.append("e1 at +\(Int(after)) s: \(actions)")
            XCTAssertEqual(actions.contains(.resume(runID: "run")), after == 10, "at +\(after) s")
        }
        // A second event of the same conversation starts no second resume.
        list[1].notRunningSince = t0
        let second = look(&list, 1, facts(), after: 11, run: "other")
        seen.append("e2 at +11 s: \(second)")
        XCTAssertFalse(second.contains(.resume(runID: "other")))
        evidence("then-looks.txt", seen.joined(separator: "\n"))
    }

    func testOneResumeAtATime() {
        var list = [record("e1"), record("e2", pr: "PR_2")]
        launch(&list)
        list[1].notRunningSince = t0
        XCTAssertEqual(look(&list, 1, facts(), after: 11), [.wait(.starting, until: t0 + 16)], "another event of the conversation")
        XCTAssertNil(Delivery.follow(record(), in: &list, facts: facts(), runID: "other", now: t0 + 11), "the same event in another process")
        XCTAssertEqual(look(&list, 0, facts(), after: 11, run: "other"), [.wait(.starting, until: t0 + 16)], "also when it looks again")
        XCTAssertEqual(look(&list, 0, facts { $0.exit = (1, 2) }, after: 13).first, .failed(.endedAtOnce(code: 1)))
        XCTAssertEqual(look(&list, 1, facts(), after: 30), [.notice(.notResumed)], "it would fail the same way")
        list = [record("e1"), record("e2")]
        launch(&list)
        list[1].notRunningSince = t0
        XCTAssertEqual(look(&list, 0, facts { $0.agent = agent() }, after: 12).last, .done(.resumed))
        XCTAssertNil(list[0].notRunningSince, "a look from before the resume starts no second copy")
        XCTAssertEqual(look(&list, 0, facts { $0.agent = agent() }, after: 13), [.push(agent())], "then the next one goes to the resumed session")
    }

    func testAWaitingEventIsNeverDroppedWithoutGivingUp() {
        var list = [record()]
        for after in stride(from: 0.0, to: 86_400, by: 30) {
            _ = look(&list, facts { $0.runningElsewhere = true }, after: after)
            XCTAssertEqual(list.count, 1)
        }
        XCTAssertEqual(look(&list, facts { $0.runningElsewhere = true }, after: 86_400),
                       [.notice(.gaveUp), .log("not delivered, PullPing stopped trying"), .giveUp])
        XCTAssertEqual(list, [])
        list = [record(state: pushed)]
        XCTAssertEqual(look(&list, at(.inbox), after: 86_400), [.withdraw(pid: 7)], "first out of the inbox")
        XCTAssertEqual(look(&list, at(.withdrawn), after: 86_401).last, .giveUp)
        XCTAssertEqual(look(record(state: pushed), at(taken()), after: 86_400).last, .giveUp, "delivered, never read")
    }

    func testSecondTryOnlyWhenUnreadAndGone() {
        for f in [at(.inbox), at(taken()), at(.unknown), at(taken()) { $0.repeated = true }, at(taken()) { $0.receiver = agent(asking: true) }] {
            var list = [record(state: pushed)]
            for after in stride(from: 0.0, to: 80_000, by: 100) { _ = look(&list, f, after: after) }
            XCTAssertEqual(list.map(\.attempt), [1])
        }
        XCTAssertEqual(look(record(state: pushed), facts { $0.event = .read }, after: 5).last, .done(.read), "read, then closed")
        var last = record(state: pushed)
        last.attempt = 9
        XCTAssertEqual(look(last, facts { $0.event = .withdrawn }, after: 5).last, .giveUp)
    }

    // State table (section 6): the first action for each state, twice where a second look decides
    func test_N01_everyRowOfTheRoutingTableAndOfTheAfterPushTablePicksOneAction() {
        let connected: (LiveAgent) -> Delivery.Facts = { a in self.facts { ($0.agent, $0.connected) = (a, true) } }
        let push: [Action] = [.push(agent())]
        XCTAssertEqual(look(record(), connected(agent()), after: 0), push, "open and idle; interrupted; compacted; half-typed text")
        XCTAssertEqual(look(record(), facts { ($0.agent, $0.connected, $0.busy) = (agent(), true, true) }, after: 0), push, "working")
        XCTAssertEqual(look(record(), connected(agent(asking: true)), after: 0), [.push(agent(asking: true))], "question open")
        XCTAssertEqual(look(record(), facts { $0.agent = agent() }, after: 0), push, "listener died, or no monitors")
        XCTAssertEqual(look(record(), facts { $0.runningElsewhere = true }, after: 0), [.wait(.noConnection, until: t0 + 15)], "without the plugin; Codex, open")
        XCTAssertEqual(look(record(), facts { $0.runningElsewhere = true }, after: 60).first, .notice(.noConnection))
        var list = [record()]
        launch(&list)  // closed, slept; `/clear` in its window
        list = [record()]
        XCTAssertEqual(look(&list, facts(), after: 0), [.wait(.secondLook, until: t0 + 10)], "restarting, or moving to another account")
        XCTAssertEqual(look(&list, connected(agent(pid: 8)), after: 10), [.push(agent(pid: 8))])
        list = [record("e1"), record("e2", pr: "PR_2")]
        XCTAssertEqual([look(&list, 0, connected(agent()), after: 0), look(&list, 1, connected(agent()), after: 0)], [push, push], "several pull requests")

        // After a push: one row per action.
        let sent: Action = .log("sent to its session"), rows: [(String, Delivery.Facts, TimeInterval, [Action])] = [
            ("wait: no listener", at(.inbox) { $0.connected = false }, 5, [.wait(.noConnection, until: t0 + 60)]),
            ("ring once more: told, unread, idle 5 minutes", at(taken()), 300, [sent, .ring(agent())]),
            ("take back: another session is linked", at(.inbox) { $0.link = link("conv-9") }, 5, [.withdraw(pid: 7)]),
            ("take back: 24 hours, still in the inbox", at(.inbox), 86_400, [.withdraw(pid: 7)]),
        ]
        var seen: [String] = []
        for (name, f, after, want) in rows {
            let got = look(record(state: pushed), f, after: after)
            XCTAssertEqual(got, want, name)
            seen.append("\(name): \(got)")
        }
        XCTAssertEqual(look(record(state: pushed), at(taken()), after: 86_400).last, .giveUp, "give up")
        // The event id is stable; a second try has another one.
        list = [record(state: pushed)]
        let id = list[0].id
        XCTAssertEqual(record().id, id)
        _ = look(&list, facts { $0.event = .withdrawn }, after: 5)
        XCTAssertEqual(list.first?.id, id + "-2")
        evidence("then-after-push.txt", (seen + ["ids: \(id), then \(list.first?.id ?? "-")"]).joined(separator: "\n"))
    }

    // Saved
    func testAStateComparesEqualAfterASave() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: url) }
        var list = [record()]
        let now = t0 + 0.7
        XCTAssertNotNil(Delivery.follow(list[0], in: &list, facts: facts { $0.agent = agent() }, runID: "r", now: now))
        try AutomationStore.encoder.encode(list).write(to: url)
        XCTAssertEqual(try StateStore.decoder.decode([PendingDelivery].self, from: Data(contentsOf: url)), list)
    }

    func testSavedAndReadBack() throws {
        struct File: Codable, Equatable { @KeepsUnknown var deliveries: [PendingDelivery] = [] }
        var full = record(state: pushed)
        (full.failure, full.notice, full.tookOverAt, full.repeated, full.target) = (.endedAtOnce(code: 2), .question, t0, true, "terminal")
        let file = File(deliveries: [record(), full, record(state: .launched(runID: "r", at: t0))])
        let data = try JSONEncoder().encode(file)
        XCTAssertEqual(try JSONDecoder().decode(File.self, from: data), file)
        let newer = String(decoding: data, as: UTF8.self).replacingOccurrences(of: "\"launched\"", with: "\"teleported\"")
        let read = try JSONDecoder().decode(File.self, from: Data(newer.utf8))
        XCTAssertEqual(read.deliveries, [record(), full], "a state from a newer build is set aside")
        XCTAssertTrue(String(decoding: try JSONEncoder().encode(read), as: UTF8.self).contains("teleported"), "and written back")
    }

    // Texts
    func testEventID() {
        let id = Delivery.eventID(rule: rule, pr: "PR_1", event: "e1", attempt: 1)
        XCTAssertNotNil(id.wholeMatch(of: #/pp-[0-9a-f]{12}/#))
        XCTAssertEqual(id, Delivery.eventID(rule: rule, pr: "PR_1", event: "e1", attempt: 1))
        XCTAssertEqual(Delivery.eventID(rule: rule, pr: "PR_1", event: "e1", attempt: 2), id + "-2")
        XCTAssertEqual(Delivery.eventID(rule: rule, pr: "PR_1", event: "e1", attempt: 12), id + "-9")
        XCTAssertNotEqual(Delivery.eventID(rule: rule, pr: "a|b", event: "c", attempt: 1), Delivery.eventID(rule: rule, pr: "a", event: "b|c", attempt: 1))
    }

    func testLines() {
        let r = record()
        XCTAssertEqual(r.liveEvent.line, "PullPing (Re-review): New commits by @ann on https://github.com/o/r/pull/12 (o/r #12), newest commit 0123456789ab. "
            + "Run `pullping live show \(r.id)` now and follow what it prints.")
        XCTAssertEqual(Delivery.headsUp(label: "New commits", actor: "ann", url: r.url, head: r.head), "PullPing: New commits by @ann on https://github.com/o/r/pull/12 "
            + "while your first review is not posted yet. Newest commit 0123456789ab. No new instructions: take it into account and review the newest commit.")
        let long = Delivery.line(rule: "a\nb\u{1B}[2J" + String(repeating: "x", count: 900), label: "New\ncommits", actor: "ann\r\n", url: r.url + String(repeating: "y", count: 900),
                                 repo: "o/r", number: 12, head: "", id: "pp-0123456789ab-2")
        XCTAssertTrue(long.hasPrefix("PullPing (a b"))
        XCTAssertTrue(long.hasSuffix(". Run `pullping live show pp-0123456789ab-2` now and follow what it prints."))
        XCTAssertLessThanOrEqual(long.count, 600)
        XCTAssertFalse(long.unicodeScalars.contains { $0.value < 0x20 })
    }

    func testNoticeTexts() {
        var r = record()
        (r.name, r.failure) = ("Review 12", .endedAtOnce(code: 1))
        func text(_ n: Delivery.Notice, canShow: Bool = true) -> Delivery.NoticeText { Delivery.text(n, for: r, place: "process 7 on ttys004", canShow: canShow, home: "/Users/me") }
        XCTAssertEqual(text(.question), .init(title: "o/r #12: New commits by @ann", session: "Session \"Review 12\" · ~/code · id conv-1 · process 7 on ttys004",
                                              text: "Delivered. That session has a question open for you; it reads this right after you answer.", buttons: [.showSession, .dismiss]))
        XCTAssertEqual(text(.noConnection).buttons, [.retry, .showSession, .copyResumeCommand, .anotherSession])
        XCTAssertEqual(text(.noConnection, canShow: false).buttons, [.retry, .copyResumeCommand, .anotherSession])
        XCTAssertTrue(text(.noConnection).text.hasPrefix("Could not reach it: the session is open but has no live connection"))
        XCTAssertEqual(text(.notResumed).text, "Could not reach it and could not resume it: the agent ended at once (exit code 1): "
            + "the conversation may no longer exist on this Mac, or the agent is signed out or at a limit.")
        XCTAssertEqual(text(.notResumed).buttons, [.retry, .resumeSession, .copyResumeCommand, .anotherSession])
        XCTAssertEqual(text(.notPickedUp).buttons, [.retry, .showSession, .anotherSession])
        XCTAssertEqual(text(.gaveUp).buttons, [.resumeSession, .copyResumeCommand, .anotherSession, .dismiss])
        (r.name, r.cwd) = (nil, "/Users/melanie/code")
        XCTAssertEqual(Delivery.text(.gaveUp, for: r, canShow: false, home: "/Users/me").session, "Session · /Users/melanie/code · id conv-1")
    }
}
