import XCTest
@testable import PullPingCore

/// Every limit on automatic runs at its two levels: the app's default, and a rule's own number.
final class LimitsTests: SettingsCase {
    let account = Account(id: UUID(), login: me)

    func after(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    func rule(_ name: String = "Review", _ kinds: Set<EventKind> = [.comment], _ change: (inout Automation) -> Void = { _ in }) -> Automation {
        var a = Automation(name: name, kinds: kinds, workingDirectory: "/tmp", createdAt: t0)
        a.mode = .auto
        change(&a)
        return a
    }

    /// The rule as it comes back from a file with these defaults.
    func loaded(_ a: Automation, _ l: Limit? = nil, app: Int? = nil, own: Int? = nil) -> Automation {
        var file = AutomationFile(), a = a
        if let l { file.setLimit(l, app); a.setOwn(l, own) }
        file.automations = [a]
        store.mutate { $0 = file }
        return store.load().automations[0]
    }

    func pr(_ id: String = "PR_1", head: String = "a1", _ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: t0)
        (pr.repo, pr.number, pr.authorLogin, pr.roles, pr.headOID) = ("octo-org/widgets", 12, "alice", [.reviewRequested], head)
        change(&pr)
        return pr
    }

    func event(_ kind: EventKind = .comment, _ id: String = "e", pr: String = "PR_1", at: Date) -> PREvent {
        PREvent(id: id, prID: pr, kind: kind, actor: "alice", at: at, summary: "", url: nil, isOwn: false)
    }

    func record(_ a: Automation, at: Date, ok: Bool = true, pr: String = "PR_1", head: String = "a1") -> RunRecord {
        RunRecord(automationID: a.id, prID: pr, eventID: "r\(at.timeIntervalSince1970)", at: at, ok: ok, detail: "", head: head)
    }

    /// Built-in, a changed default, and an own number over that default: (the rule, the number that must count).
    func levels(_ a: Automation, _ l: Limit, app: Int, own: Int) -> [(a: Automation, n: Int, from: String)] {
        [(loaded(a), l.builtIn, "the default"), (loaded(a, l, app: app), app, "the default"), (loaded(a, l, app: app, own: own), own, "this rule")]
    }

    // MARK: Each limit

    func testRunsPerPullRequest() {
        for (a, n, from) in levels(rule(), .maxRunsPerPR, app: 4, own: 6) {
            func blocked(_ runs: Int) -> String? {
                AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e", runs: (0..<runs).map { record(a, at: after(Double($0))) }, now: after(6000))
            }
            XCTAssertNil(blocked(n - 1))
            XCTAssertEqual(blocked(n), "Already ran \(n) times on this pull request (Runs per pull request: \(from))")
        }
        XCTAssertEqual(Limit.maxRunsPerPR.builtIn, 10)
    }

    func testNoLimitAtEitherLevel() {
        for a in [loaded(rule(), .maxRunsPerPR, app: Limit.none), loaded(rule(), .maxRunsPerPR, app: 2, own: Limit.none)] {
            let runs = (0..<2000).map { record(a, at: after(Double($0))) }
            XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e", runs: runs, now: after(9000)))
            XCTAssertEqual(Limit.maxRunsPerPR.words(a.limit(.maxRunsPerPR)), "no limit")
        }
    }

    func testMinutesBetweenRuns() {
        for (a, n, _) in levels(rule(), .minutesBetweenRuns, app: 25, own: 2) {
            func plan(_ minutes: Double) -> (auto: Int, until: Date?) {
                let p = AutomationMatcher.plan(events: [event(at: after(minutes))], prs: ["PR_1": pr()], automations: [a], runs: [record(a, at: t0)], settingsEnabled: true,
                                               paused: false, accounts: [account], now: after(minutes))
                return (p.auto.count, p.queued.first?.until)
            }
            XCTAssertEqual(plan(Double(n) - 0.1).auto, 0)
            XCTAssertEqual(plan(Double(n) - 0.1).until, after(Double(n)))
            XCTAssertEqual(plan(Double(n)).auto, 1)
        }
    }

    func testFailedStarts() {
        for (a, n, from) in levels(rule(), .failedStarts, app: 5, own: 1) {
            func plan(_ failures: Int, head: String = "a1") -> (auto: Int, failed: Int) {
                let p = AutomationMatcher.plan(events: [event(at: after(6000))], prs: ["PR_1": pr(head: head)], automations: [a],
                                               runs: (0..<failures).map { record(a, at: after(Double($0)), ok: false) }, settingsEnabled: true, paused: false, accounts: [account], now: after(6000))
                return (p.auto.count, p.failed.count)
            }
            XCTAssertTrue(plan(n - 1) == (1, 0))
            XCTAssertTrue(plan(n) == (0, 1))
            XCTAssertTrue(plan(n, head: "b2") == (1, 0), "a new commit gets new tries")
            XCTAssertEqual(AutomationMatcher.failureReason(a), "Failed \(n) \(n == 1 ? "time" : "times") on this pull request (Failed starts before it stops: \(from))")
        }
    }

    func testHoursWaiting() {
        for (a, n, _) in levels(rule(), .hoursWaiting, app: 48, own: 2) {
            let w = WaitingRun(automationID: a.id, event: event(at: t0), sessionID: "s", since: t0)
            func resume(_ minutes: Double) -> (start: Int, dropped: [String]) {
                let r = AutomationMatcher.resume(waiting: [w], prs: ["PR_1": pr()], automations: [a], runs: [], settingsEnabled: true, paused: false, accounts: [account], now: after(minutes))
                return (r.start.count, r.dropped.map(\.1))
            }
            XCTAssertEqual(resume(Double(n) * 60 - 1).start, 1)
            XCTAssertEqual(resume(Double(n) * 60).dropped, ["its session was not free for \(n) \(n == 1 ? "hour" : "hours")"])
        }
        // The event for an open session: the hours are saved with it; without them (0.17) a day.
        for (hours, expected) in [(nil, 24), (2, 2)] as [(Int?, Int)] {
            var r = PendingDelivery(ruleID: UUID(), ruleName: "R", prID: "PR_1", url: "https://github.com/o/r/pull/12", repo: "o/r", number: 12, eventID: "e", label: "", actor: "", head: "",
                                    conversation: "c", agent: .claude, cwd: "/", prompt: "", createdAt: t0, hours: hours)
            r.state = .waiting(since: t0)
            var list = [r]
            XCTAssertFalse(Delivery.follow(r, in: &list, facts: .init(), runID: "x", now: after(Double(expected) * 60 - 1))!.actions.contains(.giveUp))
            list = [r]
            XCTAssertTrue(Delivery.follow(r, in: &list, facts: .init(), runID: "x", now: after(Double(expected) * 60))!.actions.contains(.giveUp))
            XCTAssertEqual(Delivery.text(.gaveUp, for: r, canShow: true, home: "/").text, "Not delivered in \(expected) hours. PullPing stopped trying.")
        }
    }

    func testStackTimes() {
        let prs = [pr("s1") { ($0.headRef, $0.baseRef, $0.defaultBranch) = ("one", "main", "main") }, pr("s2") { ($0.headRef, $0.baseRef, $0.defaultBranch, $0.number) = ("two", "one", "main", 13) }]
        func starts(_ rules: [Automation], pushed: Double, since: Double, at now: Double) -> Bool {
            let held = zip(prs, [rules[0], rules.last!]).map { WaitingRun(automationID: $1.id, event: event(.newCommits, "p\($0.id)", pr: $0.id, at: after(pushed)), sessionID: "", since: after(since)) }
            return !Stacks.release(held: held, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: rules, runs: [], settingsEnabled: true, paused: false,
                                   accounts: [account], now: after(now), sessions: [], count: 3).start.isEmpty
        }
        for (a, n, _) in levels(rule("R", [.newCommits]), .stackQuietMinutes, app: 7, own: 1) {
            XCTAssertFalse(starts([a], pushed: 0, since: 0, at: Double(n) - 0.1))
            XCTAssertTrue(starts([a], pushed: 0, since: 0, at: Double(n)))
        }
        for (a, n, _) in levels(rule("R", [.newCommits]), .stackMaxMinutes, app: 60, own: 5) {
            XCTAssertFalse(starts([a], pushed: Double(n) - 1, since: 0, at: Double(n) - 0.1), "still busy")
            XCTAssertTrue(starts([a], pushed: Double(n) - 1, since: 0, at: Double(n)))
        }
        // Two rules on one stack: the longer time counts.
        let slow = rule("Slow", [.newCommits]) { $0.setOwn(.stackQuietMinutes, 9) }, quick = rule("Quick", [.newCommits]) { $0.setOwn(.stackQuietMinutes, 1) }
        XCTAssertFalse(starts([quick, slow], pushed: 0, since: 0, at: 8))
        XCTAssertTrue(starts([quick, slow], pushed: 0, since: 0, at: 9))
    }

    /// A time longer than the hours a run may wait moves the drop back: the run starts, it is not lost.
    func testALongTimeNeverDropsTheRunItHolds() {
        let prs = [pr("s1") { ($0.headRef, $0.baseRef, $0.defaultBranch) = ("one", "main", "main") }, pr("s2") { ($0.headRef, $0.baseRef, $0.defaultBranch, $0.number) = ("two", "one", "main", 13) }]
        let a = rule("R", [.newCommits]) { $0.setOwn(.hoursWaiting, 1); $0.setOwn(.stackMaxMinutes, 1440); $0.setOwn(.minutesBetweenRuns, 2000) }
        let held = prs.map { WaitingRun(automationID: a.id, event: event(.newCommits, "p\($0.id)", pr: $0.id, at: after(1999)), sessionID: "", since: t0) }
        func release(_ minutes: Double) -> (start: Int, dropped: Int) {
            let r = Stacks.release(held: held, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: [a], runs: [record(a, at: t0, pr: "s1")], settingsEnabled: true,
                                   paused: false, accounts: [account], now: after(minutes), sessions: [], count: 3)
            return (r.start.count, r.dropped.count)
        }
        XCTAssertTrue(release(1990) == (0, 0))
        XCTAssertTrue(release(2003) == (1, 0))
        let slow = rule("R", [.reviewRequested]) { $0.myReview = .notReviewed; $0.setOwn(.hoursWaiting, 1); $0.setOwn(.firstReviewMinutes, 300) }
        let q = QueuedRun(automationID: slow.id, event: event(.newCommits, at: after(1)), firstReview: t0)
        guard case .wait = FirstReview.end(q, pr: pr(head: "b2"), automations: [slow], runs: [record(slow, at: t0)], now: after(200), me: me, sessions: []) else { return XCTFail("dropped") }
        guard case .run = FirstReview.end(q, pr: pr(head: "b2"), automations: [slow], runs: [record(slow, at: t0)], now: after(300), me: me, sessions: []) else { return XCTFail("not run") }
    }

    func testFirstReviewMinutes() {
        for (a, n, _) in levels(rule("R", [.reviewRequested]) { $0.myReview = .notReviewed }, .firstReviewMinutes, app: 90, own: 12) {
            let q = QueuedRun(automationID: a.id, event: event(.newCommits, at: after(1)), firstReview: t0)
            func ends(_ minutes: Double) -> Bool {
                if case .run = FirstReview.end(q, pr: pr(head: "b2"), automations: [a], runs: [record(a, at: t0)], now: after(minutes), me: me, sessions: []) { true } else { false }
            }
            XCTAssertFalse(ends(Double(n) - 0.1))
            XCTAssertTrue(ends(Double(n)))
        }
    }

    func testCatchUpMinutes() {
        let a = rule("R", [.reviewRequested])
        for n in [Limit.catchUpMinutes.builtIn, 5, 200] {
            func missed(_ minutes: Double) -> Int {
                var heads: [String: SeenHead]? = ["PR_1": SeenHead(oid: "a1", since: t0, done: false)]
                return CatchUp.missed(heads: &heads, prs: ["PR_1": pr()], automations: [a], runs: [], busy: [], events: [], accounts: [account], sessions: [], now: after(minutes), after: n).count
            }
            XCTAssertEqual(missed(Double(n) - 0.1), 0)
            XCTAssertEqual(missed(Double(n)), 1)
        }
    }

    func testRunsPerCheckTakesAnyNumber() {
        let a = rule(), prs = (1...9).map { pr("PR_\($0)") }
        for n in [1, 4, 7] {
            let p = AutomationMatcher.plan(events: prs.map { event(at: t0, pr: $0.id) }, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: [a], runs: [],
                                           settingsEnabled: true, paused: false, accounts: [account], now: t0, budget: n)
            XCTAssertEqual([p.auto.count, p.queued.count], [n, 9 - n])
        }
    }
    private func event(at: Date, pr: String) -> PREvent { event(.comment, "e", pr: pr, at: at) }

    func testBackgroundLine() {
        func run(_ i: Int, _ status: BackgroundStatus) -> RunRecord {
            var r = RunRecord.background(.review, pr: pr("P\(i)"), rule: nil, eventID: "e\(i)", runID: "run-000\(i)", at: after(Double(i)))
            r.status = status
            return r
        }
        let queued = (0..<5).map { run($0, .queued) }
        XCTAssertEqual(BackgroundQueue.next(queued, running: 1, atOnce: 4).count, 3)
        var on = BackgroundSettings()
        (on.enabled, on.dailyCap) = (true, 1000)
        XCTAssertNil(BackgroundQueue.admit(.review, pr: pr(), settings: on, waiting: 6, runs: queued, now: after(10), auto: false))
        XCTAssertEqual(BackgroundQueue.admit(.review, pr: pr(), settings: on, waiting: 5, runs: queued, now: after(10), auto: false), "5 background runs are already waiting")
        var runs = queued
        BackgroundQueue.recover(&runs, minutes: 30, now: after(31.5))
        XCTAssertEqual(runs.map(\.status), [.failed, .failed, .queued, .queued, .queued])
        XCTAssertEqual(runs[0].detail, "Not started within 30 minutes: PullPing was not running")
        for (a, n, _) in levels(rule(), .backgroundMinutes, app: 45, own: 7) { XCTAssertEqual(a.limit(.backgroundMinutes), n) }
    }

    // MARK: Hooks and Handle with Agent

    func testAHookStaysOneShotUnlessSet() throws {
        func cli(_ line: String...) -> (output: String, error: String, status: Int32) { AutomationCLI.run(line, store: store, env: ["PWD": dir.path, "HOME": dir.path], now: t0) }
        store.mutate { $0.setLimit(.maxRunsPerPR, 25); $0.setLimit(.hookDays, 3) }
        XCTAssertEqual(cli("hook", "add", "--pr", "octo-org/widgets#12", "--on", "comment", "--prompt", "x").status, 0)
        var hook = store.load().automations[0]
        XCTAssertEqual(hook.limit(.maxRunsPerPR), 1)
        XCTAssertEqual(hook.expiresAt, t0.addingTimeInterval(3 * 86_400))
        XCTAssertEqual(AutomationMatcher.limitReason(hook), "Already ran 1 time on this pull request (Runs per pull request: this hook)")
        XCTAssertEqual(cli("hook", "edit", hook.id.uuidString, "--repeat", "default", "--minutes-between-runs", "3").status, 0)
        hook = store.load().automations[0]
        XCTAssertEqual([hook.limit(.maxRunsPerPR), hook.limit(.minutesBetweenRuns)], [25, 3])
        XCTAssertTrue(cli("hook", "edit", hook.id.uuidString, "--background-minutes", "3").error.contains("for rules only"))
        // Without a limit it stays until it expires.
        XCTAssertEqual(cli("hook", "edit", hook.id.uuidString, "--repeat", "none").status, 0)
        store.mutate { file in
            file.runs = (0..<40).map { self.record(hook, at: self.after(Double($0))) }
            AutomationStore.prune(&file, now: t0.addingTimeInterval(86_400))
        }
        XCTAssertEqual(store.load().automations.count, 1)
    }

    func testAClickHasNoLimitUntilHandleWithAgentGetsOne() {
        func cli(_ line: String...) -> (output: String, error: String, status: Int32) { AutomationCLI.run(["handler"] + line, store: store, env: ["PWD": dir.path, "HOME": dir.path], now: t0) }
        store.mutate { $0.setLimit(.maxRunsPerPR, 2) }
        var h = store.load().handler
        XCTAssertEqual(h.maxRunsPerPR, 10, "what 0.17 stored and never counted")
        let runs = (0..<50).map { record(h, at: after(Double($0))) }
        XCTAssertNil(AutomationMatcher.blocked(h, prID: "PR_1", eventID: "manual:", runs: runs, now: after(100), manual: true))
        XCTAssertEqual(cli("set", "--repeat", "50", "--hours-waiting", "2").status, 0)
        h = store.load().handler
        XCTAssertEqual(AutomationMatcher.blocked(h, prID: "PR_1", eventID: "manual:", runs: runs, now: after(100), manual: true),
                       "Already ran 50 times on this pull request (Runs per pull request: Handle with Agent)")
        XCTAssertEqual([h.limit(.hoursWaiting), h.maxRunsPerPR ?? 0], [2, 10])
        XCTAssertEqual(cli("set", "--repeat", "none").status, 0)
        XCTAssertGreaterThanOrEqual(store.load().handler.limit(.maxRunsPerPR), Limit.none)
        XCTAssertEqual(cli("set", "--failed-starts", "2").status, 2, "a click has no such limit")
    }

    // MARK: Command line

    func testEveryLimitHasASettingAndAnOption() throws {
        func cli(_ line: [String]) -> (output: String, error: String, status: Int32) { AutomationCLI.run(line, store: store, env: ["PWD": dir.path, "HOME": dir.path], now: t0) }
        XCTAssertTrue(cli(["rule", "add", "--name", "R", "--on", "comment"]).output.hasSuffix("ask, 10 runs (the default) per pull request."))
        let id = store.load().automations[0].id.uuidString
        for l in Limit.allCases {
            for n in [l.range.lowerBound, l.range.upperBound] {
                XCTAssertEqual(run("set", "limits.\(l.rawValue)", "\(n)").status, 0)
                XCTAssertEqual(store.load().automations[0].limit(l), n, "\(l): a rule follows the default")
            }
            for n in [l.range.lowerBound - 1, l.range.upperBound + 1] { XCTAssertEqual(run("set", "limits.\(l.rawValue)", "\(n)").status, 1, "\(l) \(n)") }
            XCTAssertEqual(run("reset", "limits.\(l.rawValue)").status, 0)
            guard !l.isShared else { continue }
            let own = l.range.lowerBound + 1
            XCTAssertEqual(cli(["rule", "edit", id, "--\(l.option)", "\(own)"]).status, 0)
            XCTAssertEqual(store.load().automations[0].own(l), own)
            XCTAssertTrue(cli(["rule", "show", id]).output.contains("\(l.rawValue)  "))
            XCTAssertTrue(AutomationCLI.ruleHelp.contains("--\(l.option) "), l.option)
            for bad in ["0", "\(l.range.upperBound + 1)", "x", "1.5"] { XCTAssertEqual(cli(["rule", "edit", id, "--\(l.option)", bad]).status, 2, "\(l) \(bad)") }
            XCTAssertEqual(cli(["rule", "edit", id, "--\(l.option)", "default"]).status, 0)
            XCTAssertNil(store.load().automations[0].own(l))
        }
        XCTAssertNil(store.load().limits)
        XCTAssertNil(store.load().automations[0].limits)
        XCTAssertEqual(run("set", "limits.maxRunsPerPR", "none").status, 0)
        XCTAssertEqual(run("get", "limits.maxRunsPerPR").output, "none")
        XCTAssertTrue(cli(["rule", "show", id]).output.contains("no limit (default)"))
        XCTAssertEqual(cli(["rule", "edit", id, "--repeat", "7"]).status, 0)
        XCTAssertTrue(cli(["rule", "list"]).output.contains("  7/pr  "))
        XCTAssertEqual(run("set", "limits.minutesBetweenRuns", "none").status, 1)
    }

    func testExportAndImportCarryBothLevels() throws {
        let own = rule("Own") { ($0.maxRunsPerPR, $0.limits) = (Limit.none, ["failedStarts": 8]) }, plain = rule("Plain")
        store.mutate { $0.automations = [own, plain]; $0.setLimit(.maxRunsPerPR, Limit.none); $0.setLimit(.stackQuietMinutes, 6); $0.handler.setOwn(.maxRunsPerPR, 4) }
        let before = store.load(), text = run("export").output
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        let settings = try XCTUnwrap(object["settings"] as? [String: Any]), rules = try XCTUnwrap(object["rules"] as? [[String: Any]])
        XCTAssertEqual(settings["limits.maxRunsPerPR"] as? String, "none")
        XCTAssertEqual(settings["limits.stackQuietMinutes"] as? Int, 6)
        XCTAssertEqual(settings["handler.limits.maxRunsPerPR"] as? Int, 4)
        XCTAssertEqual(rules[0]["maxRunsPerPR"] as? String, "none")
        XCTAssertEqual(rules[0]["limits"] as? [String: Int], ["failedStarts": 8])
        XCTAssertTrue(rules[1]["maxRunsPerPR"] is NSNull && rules[1]["limits"] is NSNull && rules[1]["defaults"] == nil)
        store.mutate { $0 = AutomationFile() }
        let file = dir.appendingPathComponent("all.json")
        try text.write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(run("import", file.path).status, 0)
        let now = store.load()
        XCTAssertEqual(now.limits, before.limits)
        XCTAssertEqual(now.handler.limits, before.handler.limits)
        XCTAssertEqual(now.automations.map(\.maxRunsPerPR), [Limit.none, nil])
        XCTAssertEqual(now.automations.map(\.limits), [["failedStarts": 8], nil])
        XCTAssertEqual(run("import", file.path).output, "no changes")
        for (bad, why) in [(#"{"failedStarts":0}"#, "failed-starts must be 1 to 100 or default"), (#"{"nope":3}"#, "limits: no limit nope"), (#"{"hookDays":3}"#, "limits: no limit hookDays")] {
            try #"{"format":"pullping-settings","version":1,"rules":[{"id":"\#(own.id)","limits":\#(bad)}]}"#.write(to: file, atomically: true, encoding: .utf8)
            let result = run("import", file.path)
            XCTAssertEqual(result.status, 1)
            XCTAssertTrue(result.error.contains(why), result.error)
        }
    }

    // MARK: Files

    /// 0.17's reader for the two properties this touches.
    private struct Old: Decodable {
        struct Rule: Decodable {
            var maxRunsPerPR = 3
            enum CodingKeys: CodingKey { case maxRunsPerPR }
            init(from decoder: Decoder) throws {
                maxRunsPerPR = (try? decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(Int.self, forKey: .maxRunsPerPR)) ?? 3
            }
        }
        var automations: [Rule], handler: Rule
    }

    func testAnOlderFileKeepsItsNumbersAndIsNotRewritten() throws {
        // As 0.17 writes it: every rule has its number, nothing else.
        var file = AutomationFile()
        file.handler.kinds = [.comment]  // sets of one: a set is written in no fixed order
        (file.handler.appliesTo, file.version) = ([.issues], 4)
        file.automations = [rule { ($0.maxRunsPerPR, $0.appliesTo) = (3, [.issues]) }, rule { ($0.maxRunsPerPR, $0.appliesTo) = (30, [.issues]) }, rule("Hook") { ($0.maxRunsPerPR, $0.appliesTo, $0.pr) = (1, [.issues], PRRef(repo: "o/r", number: 1)) }]
        let url = try XCTUnwrap(store.url), data = try AutomationStore.encoder.encode(file)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("\"limits\"") || text.contains("\"defaults\""), "nothing new in a file without own numbers")
        try data.write(to: url)
        let now = store.load()
        XCTAssertEqual(now.automations.map { $0.limit(.maxRunsPerPR) }, [3, 30, 1])
        XCTAssertEqual(now.automations.map { $0.source(.maxRunsPerPR) }, ["this rule", "this rule", "this hook"])
        store.mutate { $0.setLimit(.maxRunsPerPR, 99) }
        XCTAssertEqual(store.load().automations, file.automations, "a new default leaves a rule's own number alone")
        store.mutate { $0.setLimit(.maxRunsPerPR, nil) }
        XCTAssertEqual(try Data(contentsOf: url), data)
    }

    func testVersion017ReadsANewFile() throws {
        store.mutate { $0.automations = [self.rule(), self.rule { $0.maxRunsPerPR = 12 }, self.rule { ($0.maxRunsPerPR, $0.limits) = (Limit.none, ["hoursWaiting": 2]) }]; $0.setLimit(.failedStarts, 9) }
        let old = try JSONDecoder().decode(Old.self, from: Data(contentsOf: XCTUnwrap(store.url)))
        XCTAssertEqual(old.automations.map(\.maxRunsPerPR), [3, 12, 1_000_000])
        XCTAssertEqual(old.handler.maxRunsPerPR, 10)
    }

    func testAHandWrittenNumberOutOfRangeIsTheNearest() {
        let a = loaded(rule { $0.limits = ["minutesBetweenRuns": 0, "future": 5] }, nil)
        XCTAssertEqual(a.limit(.minutesBetweenRuns), 1)
        XCTAssertFalse(a.fits(.minutesBetweenRuns))
        XCTAssertEqual(a.limits?["future"], 5, "a newer version's limit stays")
    }

    func testTheNoticeComesAgainWhenTheDefaultChanges() {
        store.mutate { $0.automations = [self.rule()] }
        XCTAssertTrue(store.mutate { $0.noteLimit($0.automations[0], prID: "PR_1") })
        XCTAssertFalse(store.mutate { $0.noteLimit($0.automations[0], prID: "PR_1") })
        store.mutate { $0.setLimit(.maxRunsPerPR, 20) }
        XCTAssertTrue(store.mutate { $0.noteLimit($0.automations[0], prID: "PR_1") })
    }
}
