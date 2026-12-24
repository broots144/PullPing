import XCTest
@testable import PullPing
@testable import PullPingCore

/// The notice for an automatic run that its rule's runs per pull request stopped, and the head commit on run records.
@MainActor
final class LimitNoticeTests: StoreQACase {
    func report(_ store: Store, _ id: String) -> PollReport {
        let event = PREvent(id: id, prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        return PollReport(results: [:], events: [event], startedAt: Date(), finishedAt: Date(), offline: false)
    }

    func testTwoStoppedRunsGiveOneNoticeAndRunAnywayStartsOne() async {
        var a = rule("Review")
        a.maxRunsPerPR = 1
        let store = makeStore { file in
            file.automations = [a]
            file.runs = [RunRecord(automationID: a.id, prID: Self.prID, eventID: "old", at: Date(timeIntervalSinceNow: -3600), ok: true, detail: "")]
        }
        var notices: [(title: String, text: String, actions: [PanelAction])] = []
        store.limitSink = { notices.append(($0, $1, $2)) }
        store.mutate { $0.prs[Self.prID]?.headOID = "a1" }
        // A review offer panel of the event itself is not under test.
        store.settings.needStyles[.toReview] = .off
        await store.handle(report(store, "rr1"))
        await store.handle(report(store, "rr2"))
        XCTAssertEqual(notices.map(\.title), ["Review reached its limit"])
        XCTAssertTrue(notices[0].text.contains("already ran 1 time on this pull request"), notices[0].text)
        XCTAssertEqual(notices[0].actions.map(\.title), ["Run Anyway", "Open Settings"])
        XCTAssertEqual(captured.plans.count, 0)

        let plans = await capture(store) { notices[0].actions[0].run() }
        XCTAssertEqual(plans.count, 1)
        let run = store.automationStore.load().runs.last
        XCTAssertEqual(run?.eventID, "rr1")
        XCTAssertEqual(run?.head, "a1")
        assertNoFailures()
        await store.handle(report(store, "rr3"))
        XCTAssertEqual(notices.count, 1, "no second notice after Run Anyway")
    }

    /// A push minutes after a run: one Activity line that says until when it waits, then one run, once.
    func testARunHeldByTheCooldownSaysSoAndStartsOnce() async {
        let a = rule("Review"), ran = Date(timeIntervalSinceNow: -300)
        let store = makeStore { file in
            file.automations = [a]
            file.runs = [RunRecord(automationID: a.id, prID: Self.prID, eventID: "old", at: ran, ok: true, detail: "", head: "a1")]
        }
        store.mutate { $0.prs[Self.prID]?.headOID = "b2" }
        store.settings.needStyles[.toReview] = .off
        func lines() async -> [String] {
            store.activityLog.flush()
            try? await Task.sleep(for: .milliseconds(50))  // the log hands its entries back on the main queue
            return store.activity.compactMap(\.error).filter { $0.contains("waits until") || $0.contains("dropped") || $0.contains("not started") }
        }
        let nothing = PollReport(results: [:], events: [], startedAt: Date(), finishedAt: Date(), offline: false)
        await store.handle(report(store, "rr1"))
        await store.handle(report(store, "rr2"))
        await store.handle(nothing)
        let until = ran.addingTimeInterval(AutomationMatcher.cooldown).formatted(date: .omitted, time: .shortened)
        let line = "waits until \(until): this rule ran here less than 10 minutes ago"
        let held = await lines()
        XCTAssertEqual(held, [line, line], "one per event, none dropped")
        XCTAssertEqual(store.automationStore.load().queuedRuns.map(\.event.id), ["rr2"])
        XCTAssertEqual(captured.plans.count, 0)

        store.mutateAutomationFile { $0.runs[0].at = Date(timeIntervalSinceNow: -660) }
        let plans = await capture(store) { Task { await store.handle(nothing) } }
        XCTAssertEqual(plans.count, 1)
        await store.handle(nothing)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertTrue(store.automationStore.load().queuedRuns.isEmpty)
        let after = await lines()
        XCTAssertEqual(after.count, 2, "no dropped line for the one that started")
        assertNoFailures()
    }

    /// Every pull request fails for the same reason: a line for each, one notice.
    func testFailedStartsGiveOneNoticeForOneErrorAndRunAnywayStartsOne() async {
        let a = rule("Review")
        let store = makeStore { $0.automations = [a] }
        var other = pr(store)
        other = TrackedPR(id: "PR_other", accountID: other.accountID, firstTrackedAt: Date())
        (other.repo, other.number, other.headOID, other.roles) = (pr(store).repo, 999, "a1", pr(store).roles)
        store.mutate { $0.prs[Self.prID]?.headOID = "a1"; $0.prs[other.id] = other }
        store.mutateAutomationFile { file in
            file.runs = [Self.prID, other.id].flatMap { id in
                (1...3).map { RunRecord(automationID: a.id, prID: id, eventID: "f\($0)", at: Date(timeIntervalSinceNow: -3600), ok: false, detail: "Ghostex did not answer", head: "a1") }
            }
        }
        var notices: [(title: String, text: String, actions: [PanelAction])] = []
        store.limitSink = { notices.append(($0, $1, $2)) }
        store.settings.needStyles[.toReview] = .off
        let events = [Self.prID, other.id].map { PREvent(id: "rr", prID: $0, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false) }
        await store.handle(PollReport(results: [:], events: events, startedAt: Date(), finishedAt: Date(), offline: false))
        await store.handle(report(store, "rr2"))
        XCTAssertEqual(notices.map(\.title), ["Review can't start"])
        XCTAssertTrue(notices[0].text.contains("3 starts failed, the last with: Ghostex did not answer"), notices[0].text)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.activity.compactMap(\.error).filter { $0.hasPrefix("not started: 3 starts failed here") }.count, 3)
        XCTAssertEqual(captured.plans.count, 0)
        let plans = await capture(store) { notices[0].actions[0].run() }
        XCTAssertEqual(plans.count, 1)
        assertNoFailures()
    }

    /// The push waits while the review's session works; the session gone and nothing posted, its rule runs again once.
    func testAPushDuringTheFirstReviewWaitsForItsSession() async {
        let review = rule("Review")
        var again = rule("Re-review", linked: true)
        (again.kinds, again.myReview) = ([.newCommits], .notApproved)
        let ran = Date(timeIntervalSinceNow: -1200)
        let store = makeStore { file in
            file.automations = [review, again]
            file.runs = [RunRecord(automationID: review.id, prID: Self.prID, eventID: "old", at: ran, ok: true, detail: "", head: "a1")]
        }
        store.mutateAutomationFile { $0.setLink(self.link(store)) }
        store.mutate { state in
            guard var p = state.prs[Self.prID] else { return }
            (p.headOID, p.myReview, p.roles, p.isDraft, p.state) = ("b2", nil, [.reviewRequested], false, .open)
            state.prs[Self.prID] = p
        }
        var state = SessionState.busy(.working)
        store.sessionStates = { ids in Dictionary(uniqueKeysWithValues: ids.map { ($0, state) }) }
        let push = PREvent(id: "head:b2", prID: Self.prID, kind: .newCommits, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        func poll(_ events: [PREvent] = []) async { await store.handle(PollReport(results: [:], events: events, startedAt: Date(), finishedAt: Date(), offline: false)) }
        await poll([push])
        await poll()
        XCTAssertEqual(store.automationStore.load().queuedRuns.map(\.event.id), ["head:b2"])
        XCTAssertNil(store.automationStore.load().queuedRuns.first?.idleSince)
        state = .closed
        await poll()
        XCTAssertNotNil(store.automationStore.load().queuedRuns.first?.idleSince)
        XCTAssertEqual(captured.plans.count, 0)
        store.mutateAutomationFile { $0.queuedRuns[0].idleSince = Date(timeIntervalSinceNow: -200) }
        let plans = await capture(store) { Task { await poll() } }
        XCTAssertEqual(plans.count, 1)
        await poll()
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(store.automationStore.load().runs.last?.automationID, review.id)
        XCTAssertTrue(store.automationStore.load().queuedRuns.isEmpty)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        let lines = store.activity.compactMap(\.error).filter { $0.contains("waits") || $0.contains("dropped") || $0.contains("not started") }
        XCTAssertEqual(lines, ["waits for the first review here to end, a day at most"])
        assertNoFailures()
    }

    /// A push nobody handled, 31 minutes ago: one line, one run, once.
    func testAMissedRunIsCaughtUpOnce() async {
        let a = rule("Review")
        let store = makeStore { $0.automations = [a] }
        store.mutate { state in
            state.prs = state.prs.filter { $0.key == Self.prID }
            guard var p = state.prs[Self.prID] else { return }
            (p.headOID, p.myReview, p.roles, p.isDraft, p.state, p.muted, p.hidden, p.snoozedUntil) = ("b2", nil, [.reviewRequested], false, .open, false, false, nil)
            state.prs[Self.prID] = p
        }
        let nothing = PollReport(results: [:], events: [], startedAt: Date(), finishedAt: Date(), offline: false)
        await store.handle(nothing)
        XCTAssertEqual(store.automationStore.load().heads?[Self.prID]?.done, true, "the first check starts nothing old")
        store.mutateAutomationFile { $0.heads?[Self.prID] = SeenHead(oid: "b2", since: Date(timeIntervalSinceNow: -1860), done: false) }
        let plans = await capture(store) { Task { await store.handle(nothing) } }
        XCTAssertEqual(plans.count, 1)
        await store.handle(nothing)
        XCTAssertEqual(captured.plans.count, 1)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.activity.compactMap(\.error).filter { $0.contains("missed earlier") }, ["missed earlier, starting now"])
        assertNoFailures()
    }

    // MARK: Close the session when done

    /// Only what an automatic run opened is watched: a rule that says so, or a hand-off whatever its rule says; never a click.
    func testWhichRunsAreClosed() async throws {
        // Resuming a Claude link needs its transcript; a throwaway config dir holds one.
        let config = sandbox.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: config.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
        try Data().write(to: config.appendingPathComponent("projects/p/thread-1.jsonl"))
        let before = getenv("CLAUDE_CONFIG_DIR").map { String(cString: $0) }
        setenv("CLAUDE_CONFIG_DIR", config.path, 1)
        defer { if let before { setenv("CLAUDE_CONFIG_DIR", before, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") } }
        for (label, auto, close, handOff, watched) in [("automatic, on", true, true, false, true), ("automatic, off", true, false, false, false), ("a click", false, true, false, false),
                                                       ("a hand-off, off", true, false, true, true), ("a hand-off, on", true, true, true, true)] {
            var a = rule("Review", linked: handOff)
            (a.agent, a.closesWhenDone) = (.claude, close)
            var old = SessionLink(pr: PRRef(repo: "x/y", number: 1), agent: .claude, sessionID: "thread-1", cwd: "/tmp", setAt: Date(), source: "qa", by: "")
            let store = makeStore { $0.automations = [a] }
            (old.pr, old.cwd) = (PRRef(repo: pr(store).repo, number: pr(store).number), work.path)
            if handOff { store.mutateAutomationFile { $0.setLink(old) } }
            let log = captured
            store.launcher = { plan in log.plans.append(plan); return (nil, Self.note, "S1:P1:G1") }
            let plans = await capture(store) { store.run(a, prID: Self.prID, event: report(store, "rr").events[0], auto: auto, handOff: handOff ? Peer(name: "old") : nil) }
            let opened = store.automationStore.load().openedSessions
            XCTAssertEqual(opened.map(\.ref), watched ? ["S1:P1:G1"] : [], label)
            XCTAssertEqual(opened.map(\.handOff), watched ? [handOff && !close] : [], label)
            XCTAssertEqual(plans.first?.script.contains("exit 0"), watched, label)
            XCTAssertEqual(plans.first?.promptText.contains("close this session yourself"), auto && close, label)
            XCTAssertEqual(plans.first?.promptText.contains("PullPing: nobody is watching this session."), auto && close, label)
            if handOff { XCTAssertTrue(plans.first?.promptText.contains("close this session: the last command of your turn is `ghostex kill") == true, label) }
        }
        assertNoFailures()
    }

    func testClosedSessionsLeaveTheListAndAStuckOneGivesOneNotice() async {
        let a = rule("Review")
        let store = makeStore { file in
            file.automations = [a]
            file.openedSessions = ["done", "asks", "typed", "gone", "busy", "dead"].map { OpenedSession(ref: $0, automationID: a.id, prID: Self.prID, at: Date(), handOff: false) }
        }
        var notices: [(title: String, text: String, actions: [PanelAction])] = []
        store.limitSink = { notices.append(($0, $1, $2)) }
        var asked: [String] = []
        store.sessionCloser = { opened, _ in
            asked = opened.map(\.ref)
            return opened.map { o in
                switch o.ref {
                case "done": .close
                case "asks": .asks("permission prompt")
                case "typed": .leave("you wrote in it")
                case "gone": .gone
                case "dead": o.noAgentSince == nil ? .wait(SessionClose.noAgent) : .stopped
                default: .wait("its agent is working")
                }
            }
        }
        await store.closeSessions()
        XCTAssertEqual(store.automationStore.load().openedSessions.map(\.ref), ["asks", "busy", "dead"])
        XCTAssertNotNil(store.automationStore.load().openedSessions.last?.noAgentSince)
        await store.closeSessions()
        await store.closeSessions()
        XCTAssertEqual(asked, ["asks", "busy", "dead"])
        XCTAssertEqual(notices.map(\.title), ["Review waits for you", "Review stopped"], "one each")
        XCTAssertTrue(notices[0].text.contains("its session waits on you (permission prompt) and stays open"), notices[0].text)
        XCTAssertEqual(notices[0].actions.map(\.title), ["Go to Session"])
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        let lines = store.activity.compactMap(\.error).filter { $0.contains("session") || $0.contains("agent") }
        XCTAssertTrue(lines.contains("session closed: its agent was done") && lines.contains("session left open: you wrote in it"), "\(lines)")
        store.sessionCloser = { _, _ in nil }
        await store.closeSessions()
        XCTAssertEqual(store.automationStore.load().openedSessions.count, 3, "Ghostex gave no answer")
    }

    /// The real look with a fake `ghostex`, a registry entry and a transcript: closes one, and not the one with a draft.
    func testTheLookClosesOnlyTheFinishedOne() throws {
        let home = sandbox.appendingPathComponent("home"), sessions = home.appendingPathComponent(".claude/sessions")
        try FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
        let start = Date(timeIntervalSinceNow: -3600), stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        let transcript = sandbox.appendingPathComponent("t.jsonl")
        try Data(#"{"type":"user","timestamp":"\#(start.addingTimeInterval(5).formatted(stamp))","origin":{"kind":"human"},"message":{"content":"go"}}"#.utf8).write(to: transcript)
        try Data(#"{"pid":\#(getpid()),"sessionId":"a1","status":"idle","statusUpdatedAt":\#((Date().timeIntervalSince1970 - 900) * 1000)}"#.utf8).write(to: sessions.appendingPathComponent("1.json"))
        let rows = #"{"ok":true,"sessions":[{"globalRef":"S1:P1:G1","agentSessionId":"a1","agentSessionPath":"\#(transcript.path)","lifecycleState":"running","pendingQuestionCount":0,"lastActiveAt":"\#(Date(timeIntervalSinceNow: -900).formatted(stamp))"}]}"#
        let line = String(repeating: "─", count: 40), opened = [OpenedSession(ref: "S1:P1:G1", automationID: UUID(), prID: "P", at: start, handOff: false)]
        for (box, closes) in [("", true), ("half typed", false)] {
            var calls: [[String]] = []
            let verdicts = AgentLauncher.closeFinished(opened, linked: [:], environment: ["HOME": home.path], runner: { arguments, _, _, _ in
                let args = Array(arguments.dropFirst(3))
                calls.append(args)
                let out = args.first == "sessions" ? rows : args.first == "read-text" ? "\(line)\n❯ \(box)\n\(line)\n  footer" : #"{"ok":true,"status":"closed"}"#
                return AgentLauncher.Run(status: 0, stdout: Data(out.utf8))
            }, now: Date())
            XCTAssertEqual(verdicts, [closes ? .close : .wait("text is in its input box")])
            XCTAssertEqual(calls.filter { $0.first == "agents" }, closes ? [["agents", "close", "S1:P1:G1"]] : [])
        }
    }

    func testAStackRunRecordsEachPullRequestsHead() async {
        let a = rule("Review")
        let store = makeStore { $0.automations = [a] }
        var other = TrackedPR(id: "PR_other", accountID: pr(store).accountID, firstTrackedAt: Date())
        (other.repo, other.number, other.headOID) = (pr(store).repo, 999, "b2")
        store.mutate { $0.prs[Self.prID]?.headOID = "a1"; $0.prs[other.id] = other }
        let event = report(store, "rr1").events[0]
        _ = await capture(store, runs: 2) {
            store.run(a, prID: Self.prID, event: event, auto: true, also: [AutomationMatcher.Match(automation: a, pr: other, event: event)])
        }
        XCTAssertEqual(store.automationStore.load().runs.suffix(2).map(\.head), ["a1", "b2"])
        // Both pull requests count as reviewed at their head: the next reminder is a day away.
        for id in [Self.prID, other.id] {
            var pr = store.tracked.prs[id]!
            (pr.roles, pr.events, pr.isDraft, pr.state, pr.muted, pr.snoozedUntil) = ([.reviewRequested], [], false, .open, false, nil)
            let file = store.automationStore.load(), now = Date()
            let next = Reminders.nextReminder(pr: pr, settings: AppSettings(), now: now, automations: file.automations, runs: file.runs)
            XCTAssertGreaterThan(next ?? now, now.addingTimeInterval(23 * 3600), id)
        }
    }
}
