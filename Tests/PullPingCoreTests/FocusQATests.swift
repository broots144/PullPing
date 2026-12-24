import XCTest
@testable import PullPingCore

/// QA scenarios B3 (focus resolution, launch plans, CLI wording): Open & Show / Open Without Showing. Every path is in the sandbox.
final class FocusQATests: QACase {
    let sidA = "1a2b3c4d-0000-4000-8000-000000000001"
    let sidB = "2b3c4d5e-0000-4000-8000-000000000002"
    let ref = PRRef(repo: "octo-org/widgets", number: 12)
    var work: URL { sandbox.appendingPathComponent("work") }
    var env: [String: String] { ["PWD": sandbox.path, "HOME": sandbox.path] }
    var decoder: JSONDecoder { let d = JSONDecoder(); d.dateDecodingStrategy = .iso8601; return d }

    func makeStore() -> AutomationStore {
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        return AutomationStore(url: sandbox.appendingPathComponent("automations.json"))
    }

    var tracked: TrackedState {
        var state = TrackedState()
        for (id, number) in [("PR_12", 12), ("PR_3", 3)] {
            var pr = TrackedPR(id: id, accountID: UUID(), firstTrackedAt: t0)
            pr.repo = "octo-org/widgets"
            pr.number = number
            pr.title = "Add widget cache"
            pr.url = URL(string: "https://github.com/octo-org/widgets/pull/\(number)")!
            state.prs[id] = pr
        }
        return state
    }

    func link(_ session: String, agent: AgentKind = .codex, number: Int = 12, focus: OpenFocus? = nil) -> SessionLink {
        var l = SessionLink(pr: PRRef(repo: "octo-org/widgets", number: number), agent: agent, sessionID: session, cwd: work.path, setAt: t0, source: "qa", by: "")
        l.focus = focus
        return l
    }

    func rule(_ name: String = "R", focus: OpenFocus? = nil, session: String? = nil) -> Automation {
        var a = Automation(name: name, kinds: [.comment], workingDirectory: work.path, createdAt: t0)
        a.mode = .auto
        a.launcher = .ghostex
        a.agent = .codex
        a.focus = focus
        a.sessionID = session
        return a
    }

    func shortID(_ a: Automation) -> String { String(a.id.uuidString.lowercased().prefix(8)) }

    func cli(_ store: AutomationStore, _ args: [String]) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(args, store: store, env: env, now: t0, state: { self.tracked })
    }

    // MARK: R

    func test_R01_upgradedFileWithNoFocusOpensAutomaticRunsWithoutShowing() throws {
        var file = AutomationFile()
        file.enabled = true
        var rules: [Automation] = (1...5).map { rule("rule \($0)", session: $0 <= 2 ? sidA : nil) }
        for i in rules.indices { rules[i].target = "ghostex" }
        file.automations = rules
        file.handler.enabled = false
        file.targets = [LaunchTarget(id: "ghostex", name: "Ghostex", launcher: .ghostex, reuseRunning: true)]
        for (i, s) in [sidA, sidB, "3c4d5e6f-0000-4000-8000-000000000003"].enumerated() { file.sessions.append(link(s, number: 10 + i)) }
        // Shape it like a pre-change install: drop every focus key the new build writes.
        var root = try XCTUnwrap(JSONSerialization.jsonObject(with: AutomationStore.encoder.encode(file)) as? [String: Any])
        root["autoFocus"] = nil
        root["automations"] = (root["automations"] as? [[String: Any]])?.map { var r = $0; r["focus"] = nil; return r }
        root["sessions"] = (root["sessions"] as? [[String: Any]])?.map { var r = $0; r["focus"] = nil; return r }
        let old = try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
        evidence("given-old-file.json", String(decoding: old, as: UTF8.self))
        let loaded = try decoder.decode(AutomationFile.self, from: old)
        let resolved = loaded.automations.map { loaded.focus(for: $0, repo: ref.repo, number: 99) }
        evidence("then-keep-file.txt", "autoFocus=\(loaded.autoFocus.rawValue) rules=\(loaded.automations.count) links=\(loaded.sessions.count)\nresolved=\(resolved.map(\.rawValue))")
        XCTAssertEqual(loaded.automations.count, 5)
        XCTAssertEqual(loaded.sessions.count, 3)
        XCTAssertEqual(loaded.autoFocus, .keep)
        XCTAssertTrue(loaded.automations.allSatisfy { $0.focus == nil })
        XCTAssertTrue(loaded.sessions.allSatisfy { $0.focus == nil })
        XCTAssertEqual(resolved, Array(repeating: .keep, count: 5))
        let back = try decoder.decode(AutomationFile.self, from: AutomationStore.encoder.encode(loaded))
        XCTAssertEqual(back.automations.count, 5)
        XCTAssertEqual(back.sessions.count, 3)
        XCTAssertEqual(back.autoFocus, .keep)
        XCTAssertTrue(back.automations.allSatisfy { $0.focus == nil } && back.sessions.allSatisfy { $0.focus == nil })
        root["autoFocus"] = "show"
        let shown = try decoder.decode(AutomationFile.self, from: JSONSerialization.data(withJSONObject: root))
        let shownResolved = shown.automations.map { shown.focus(for: $0, repo: ref.repo, number: 99) }
        evidence("then-show-file.txt", "autoFocus=\(shown.autoFocus.rawValue) resolved=\(shownResolved.map(\.rawValue))")
        XCTAssertEqual(shownResolved, Array(repeating: .show, count: 5))
    }

    func test_R02_ruleResumingTheLinkedSessionRunsWithTheLinksChoice() throws {
        let store = makeStore()
        var a = rule(focus: .keep, session: Automation.linkedSession)
        a.pr = nil
        store.mutate { f in f.enabled = true; f.autoFocus = .keep; f.automations = [a]; f.sessions = [self.link(self.sidA, focus: .show)] }
        func focus(_ label: String) throws -> OpenFocus {
            let r = try AutomationCLI.prepareRun([shortID(a), "--pr", "octo-org/widgets#12"], store: store, state: tracked, env: env, now: t0)
            evidence("then-\(label).txt", "resolved session=\(r.automation.sessionID ?? "nil") focus=\(r.focus.rawValue)")
            XCTAssertEqual(r.automation.sessionID, sidA, "HARNESS: the linked session resolved")
            return r.focus
        }
        evidence("given-levels.txt", "rule focus=keep, autoFocus=keep, link focus=show")
        XCTAssertEqual(try focus("link-show"), .show, "the link over the rule")
        store.mutate { $0.sessions = [self.link(self.sidA)] }
        XCTAssertEqual(try focus("link-nil"), .keep, "no link choice: the rule's")
        store.mutate { f in f.automations[0].focus = nil; f.autoFocus = .show }
        XCTAssertEqual(try focus("rule-nil-setting-show"), .show, "no rule choice: the setting")
    }

    func test_R03_relinkKeepsTheChoiceOnlyForTheSameSessionWhateverTheCase() throws {
        let store = makeStore()
        let a = cli(store, ["session", "set", "--pr", "octo-org/widgets#12", "--session", sidA, "--cwd", "work", "--focus", "keep", "--quiet"])
        XCTAssertEqual(a.status, 0, a.error)
        let b = cli(store, ["session", "set", "--pr", "Octo-Org/Widgets#12", "--session", sidA, "--cwd", "work", "--quiet"])
        XCTAssertEqual(b.status, 0, b.error)
        let afterCase = store.load().sessions
        evidence("when-relink-same-session.txt", "links=\(afterCase.map { "\($0.pr.repo)#\($0.pr.number) \($0.sessionID.prefix(8)) focus=\($0.focus?.rawValue ?? "nil")" })")
        XCTAssertEqual(afterCase.count, 1)
        XCTAssertEqual(afterCase.first?.focus, .keep, "same session, other repository case: the choice stays")
        let c = cli(store, ["session", "set", "--pr", "octo-org/widgets#12", "--session", sidB, "--cwd", "work", "--quiet"])
        XCTAssertEqual(c.status, 0, c.error)
        let afterOther = store.load().sessions
        evidence("then-relink-other-session.txt", "links=\(afterOther.map { "\($0.pr.repo)#\($0.pr.number) \($0.sessionID.prefix(8)) focus=\($0.focus?.rawValue ?? "nil")" })")
        XCTAssertEqual(afterOther.count, 1)
        XCTAssertEqual(afterOther.first?.sessionID, sidB)
        XCTAssertNil(afterOther.first?.focus, "another session starts without a choice")
    }

    func test_R04_sessionResumeWithoutAChoiceOpensAsPD3Says() throws {
        let store = makeStore()
        store.mutate { f in
            f.enabled = true; f.autoFocus = .keep; f.handler.enabled = true
            f.targets = [LaunchTarget(id: "ghostex", name: "Ghostex", launcher: .ghostex)]
            f.sessions = [self.link(self.sidA)]
        }
        func resume(_ extra: [String], _ label: String) throws -> OpenFocus {
            let r = try AutomationCLI.prepareHandlerRun(["--pr", "octo-org/widgets#12"] + extra, store: store, state: tracked, env: env, now: t0)
            evidence("then-\(label).txt", "args=\(extra) focus=\(r.focus.rawValue)")
            return r.focus
        }
        evidence("given-state.txt", "handler on, link without focus, autoFocus=keep")
        XCTAssertEqual(try resume([], "no-choice"), .keep, "PD-3 B: link.focus ?? autoFocus")
        store.mutate { $0.sessions = [self.link(self.sidA, focus: .keep)] }
        XCTAssertEqual(try resume([], "link-keep"), .keep)
        XCTAssertEqual(try resume(["--focus", "show"], "flag-show"), .show)
    }

    func test_R05_aLinkWithAnUnknownFocusValueKeepsEveryLinkReadable() throws {
        func file(_ odd: String) -> Data {
            Data(#"{"version":2,"enabled":true,"automations":[],"sessions":["#.utf8) + Data([("a", 1, nil), ("b", 2, odd), ("c", 3, nil)].map { s, n, f in
                #"{"pr":{"repo":"octo-org/widgets","number":\#(n)},"agent":"codex","sessionID":"sid-\#(s)","cwd":"/w","setAt":"2027-01-15T08:00:00Z","source":"qa","by":""\#(f.map { #","focus":"\#($0)""# } ?? "")}"#
            }.joined(separator: ",").utf8) + Data("]}".utf8)
        }
        let good = try decoder.decode(AutomationFile.self, from: file("keep"))
        evidence("given-file-sideways.json", String(decoding: file("sideways"), as: UTF8.self))
        XCTAssertEqual(good.sessions.count, 3, "HARNESS: the fixture with a valid value decodes 3 links")
        let bad = try decoder.decode(AutomationFile.self, from: file("sideways"))
        evidence("then-decoded.txt", "links=\(bad.sessions.count) focus=\(bad.sessions.map { $0.focus?.rawValue ?? "nil" })")
        XCTAssertEqual(bad.sessions.count, 3)
        XCTAssertNil(bad.sessions.first { $0.pr.number == 2 }?.focus)
    }

    func test_R06_aLinkFileWithOneUnknownFocusValueDecodesEveryLinkAndKeepsTheValidValues() throws {
        func link(_ n: Int, _ focus: String?) -> String {
            #"{"pr":{"repo":"octo-org/widgets","number":\#(n)},"agent":"codex","sessionID":"sid-\#(n)","cwd":"/w","setAt":"2027-01-15T08:00:00Z","source":"qa","by":""\#(focus.map { #","focus":"\#($0)""# } ?? "")}"#
        }
        let json = #"{"version":2,"enabled":true,"automations":[],"sessions":["# + [link(1, "show"), link(2, "sideways"), link(3, "keep"), link(4, nil)].joined(separator: ",") + "]}"
        evidence("given-file.json", json)
        let decoded = try decoder.decode(AutomationFile.self, from: Data(json.utf8))
        let focus = decoded.sessions.map { $0.focus?.rawValue ?? "nil" }
        evidence("then-decoded.txt", "links=\(decoded.sessions.count) focus=\(focus)")
        XCTAssertEqual(decoded.sessions.count, 4)
        XCTAssertEqual(focus, ["show", "nil", "keep", "nil"])
    }

    // MARK: L, G

    func plan(reuse: Bool, prompt: Bool, agent: AgentKind) throws -> LaunchPlan {
        let home = sandbox.appendingPathComponent("home")
        try FileManager.default.createDirectory(at: home.appendingPathComponent("Code/widgets"), withIntermediateDirectories: true)
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0)
        pr.repo = "octo-org/widgets"
        pr.number = 12
        pr.url = URL(string: "https://github.com/octo-org/widgets/pull/12")!
        var a = Automation(name: "Follow up", kinds: [.reviewApproved], prompt: "x", workingDirectory: "~/Code/{repo_name}", createdAt: t0)
        a.agent = agent
        a.sessionID = "sid-1"
        a.launcher = .ghostex
        let target = LaunchTarget(id: "g", name: "G", launcher: .ghostex, reuseRunning: reuse)
        return try LaunchPlanner.plan(a, pr: pr, event: nil, account: "dana", runID: "RUN\(reuse)\(prompt)", runsDir: sandbox.appendingPathComponent("runs"),
                                      home: home.path, target: target, prompt: prompt, focus: .keep)
    }

    func test_L01_keepLooksForARunningSessionOnlyWhereReuseIsOnAndDraftsOnlyWithAPrompt() throws {
        let off = try plan(reuse: false, prompt: true, agent: .claude)
        let noPrompt = try plan(reuse: true, prompt: false, agent: .claude)
        let codex = try plan(reuse: true, prompt: true, agent: .codex)
        func line(_ p: LaunchPlan) -> String {
            "focusRunning=\(p.focusRunning.map(String.init(describing:)) ?? "nil") reuse=\(p.reuseSessionID ?? "nil") draft=\(p.draftLine.map { String(describing: $0.prefix(2)) } ?? "nil")"
        }
        evidence("then-plans.txt", "reuse off, prompt on: \(line(off))\nreuse on, prompt off: \(line(noPrompt))\nreuse on, prompt on, codex: \(line(codex))")
        XCTAssertNil(off.focusRunning)
        XCTAssertNil(off.reuseSessionID)
        XCTAssertNil(off.draftLine)
        XCTAssertEqual(noPrompt.focusRunning, ["sessions", "--json"])
        XCTAssertNil(noPrompt.draftLine)
        XCTAssertEqual(codex.focusRunning, ["sessions", "--json"])
        XCTAssertEqual(codex.reuseSessionID, "sid-1")
    }

    func test_G03_aSleepingGhostexSessionCountsAsRunningForAKeepResume() {
        let x = "1a2b3c4d-0000-4000-8000-000000000001"
        func rows(_ status: String?, id: String = "1a2b3c4d-0000-4000-8000-000000000001") -> Data {
            let row = #"{"ok":true,"sessions":["# + (status.map { s in
                #"{"title":"t","globalRef":"S1:P1:G1","zmxName":"z","projectName":"widgets","projectPath":"/w","projectId":"P1","status":"\#(s)","agentName":"codex","agentSessionId":"\#(id)"}"#
            } ?? "") + "]}"
            return Data(row.utf8)
        }
        var plan = LaunchPlan(cwd: "/", title: "t", promptText: "", promptPath: "", scriptPath: "", script: "", launchLine: "")
        plan.focus = .keep
        plan.reuseSessionID = x
        let sleep = rows("sleep"), running = rows("running"), none = rows(nil)
        evidence("given-sleep-row.json", String(decoding: sleep, as: UTF8.self))
        let results: [Bool?] = [GhostexSessions.found(sleep, plan: plan), GhostexSessions.running(sleep, sessionID: x),
                       GhostexSessions.found(running, plan: plan), GhostexSessions.running(running, sessionID: x),
                       GhostexSessions.found(none, plan: plan), GhostexSessions.running(none, sessionID: x)]
        evidence("then-results.txt", "sleep, running, no row: found/running \(results.map { $0.map(String.init) ?? "nil" })")
        XCTAssertEqual(results[0], true, "PD-2 A: listed = running (sleep, found)")
        XCTAssertEqual(results[1], true, "PD-2 A: listed = running (sleep, running)")
        XCTAssertEqual([results[2], results[3]], [true, true])
        XCTAssertEqual([results[4], results[5]], [false, false], "no row for X")
    }

    // MARK: C

    /// A handler resume request on Ghostex for a Claude session (no transcript under the sandbox HOME, so no "gone" refusal).
    func handoff(_ store: AutomationStore) throws -> RunRequest {
        store.mutate { f in
            f.enabled = true; f.handler.enabled = true
            f.targets = [LaunchTarget(id: "ghostex", name: "Ghostex", launcher: .ghostex)]
            f.sessions = [self.link(self.sidA, agent: .claude)]
        }
        return try AutomationCLI.prepareHandlerRun(["--pr", "octo-org/widgets#12", "--target", "ghostex"], store: store, state: tracked, env: env, now: t0)
    }

    func finish(_ store: AutomationStore, _ base: RunRequest, note: String, prompt: Bool = true, runID: String) -> (output: String, error: String, status: Int32) {
        var r = base
        r.note += note
        r.prompt = prompt
        return AutomationCLI.finishRun(r, runID: runID, error: nil, store: store, now: t0)
    }

    func test_C01_keepResumeSaysTheSessionIsOpenInGhostexAndNotShown() throws {
        let store = makeStore()
        let base = try handoff(store)
        let a = finish(store, base, note: GhostexSessions.runningNote, runID: "R1")
        let b = finish(store, base, note: GhostexSessions.runningNote, prompt: false, runID: "R2")
        let c = finish(store, base, note: GhostexSessions.notShownNote, runID: "R3")
        evidence("then-outputs.txt", [a, b, c].map(\.output).joined(separator: "\n"))
        XCTAssertEqual(a.output, "claude 1a2b3c4d… is open in Ghostex, not shown; sent it a line pointing at the prompt.")
        XCTAssertEqual(b.output, "claude 1a2b3c4d… is open in Ghostex, not shown.")
        XCTAssertTrue(c.output.hasPrefix("Resumed claude 1a2b3c4d… on octo-org/widgets #12 in Ghostex ("), c.output)
        XCTAssertTrue(c.output.hasSuffix(")."), c.output)
        let details = store.load().runs.map(\.detail)
        evidence("then-run-details.txt", details.joined(separator: "\n"))
        XCTAssertEqual(details.count, 3)
        XCTAssertTrue(details[0].hasSuffix(GhostexSessions.runningNote), details[0])
        XCTAssertTrue(details[2].hasSuffix(GhostexSessions.notShownNote), details[2])
    }

    func test_C03_focusDefaultIsRefusedWhereNothingFallsBackAndADryRunStandsForAClick() throws {
        let store = makeStore()
        var a = rule(); a.mode = .ask
        store.mutate { f in
            f.enabled = true; f.autoFocus = .keep; f.handler.enabled = true; f.automations = [a]
            f.sessions = [self.link(self.sidA, focus: .keep), self.link(self.sidB, number: 3)]
        }
        let pr12 = ["--pr", "octo-org/widgets#12"]
        func message(_ error: Error, _ group: String) -> (Int32, String) { let o = AutomationCLI.outcome(error, group: group); return (o.status, o.error) }
        var refusals: [(Int32, String)] = []
        do { _ = try AutomationCLI.prepareRun([shortID(a)] + pr12 + ["--focus", "default"], store: store, state: tracked, env: env, now: t0); XCTFail("run accepted default") }
        catch { refusals.append(message(error, "run")) }
        do { _ = try AutomationCLI.prepareHandlerRun(pr12 + ["--focus", "default"], store: store, state: tracked, env: env, now: t0); XCTFail("session resume accepted default") }
        catch { refusals.append(message(error, "session")) }
        do { _ = try AutomationCLI.prepareHandlerDryRun(pr12 + ["--dry-run", "--focus", "default"], store: store, state: tracked, env: env, now: t0); XCTFail("handler run accepted default") }
        catch { refusals.append(message(error, "handler")) }
        let setting = cli(store, ["automations", "focus", "sideways"])
        refusals.append((setting.status, setting.error))
        evidence("then-refusals.txt", refusals.map { "status \($0.0): \($0.1)" }.joined(separator: "\n"))
        XCTAssertEqual(refusals.count, 4)
        for r in refusals {
            XCTAssertEqual(r.0, 2, r.1)
            XCTAssertTrue(r.1.contains("--focus must be show or keep"), r.1)
            XCTAssertFalse(r.1.contains("(or default)"), r.1)
        }
        let dry = try AutomationCLI.prepareHandlerDryRun(pr12 + ["--dry-run"], store: store, state: tracked, env: env, now: t0)
        let plan = try LaunchPlanner.plan(dry.automation, pr: dry.pr, event: nil, account: "dana", runID: "DRY", runsDir: sandbox.appendingPathComponent("runs"),
                                          home: sandbox.path, target: dry.target, focus: dry.focus)
        let printed = AutomationCLI.dryRun(plan, json: false, request: dry)
        let status = cli(store, ["automations", "status"]), statusJSON = cli(store, ["automations", "status", "--json"]), list = cli(store, ["session", "list"])
        evidence("then-dry-run.txt", printed)
        evidence("then-status-and-list.txt", "\(status.output)\n\(statusJSON.output)\n\(list.output)")
        XCTAssertEqual(dry.focus, .show)
        XCTAssertTrue(printed.contains("focus        show (Open & Show)"), printed)
        XCTAssertFalse(status.output.contains(" · automatic runs"), status.output)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(statusJSON.output.utf8)) as? [String: Any])
        XCTAssertEqual(object["autoFocus"] as? String, "keep")
        let rows = list.output.split(separator: "\n").map(String.init)
        XCTAssertEqual(rows.count, 2, list.output)
        XCTAssertTrue(rows.first { $0.hasPrefix("octo-org/widgets #12") }?.hasSuffix("focus keep") ?? false, list.output)
        XCTAssertFalse(rows.first { $0.hasPrefix("octo-org/widgets #3 ") }?.contains("focus") ?? true, list.output)
    }

    func test_S07_aFailedRunOnAnEventNeverBlocksThatEventsWaitingRun() {
        let acct = Account(id: UUID(), login: me)
        var pr = TrackedPR(id: "PR_1", accountID: acct.id, firstTrackedAt: t0)
        pr.repo = "octo-org/widgets"
        pr.number = 12
        pr.roles = [.author]
        var a = Automation(name: "R", kinds: [.comment], workingDirectory: "/tmp", createdAt: t0)
        a.mode = .auto
        let ev = PREvent(id: "e", prID: pr.id, kind: .comment, actor: "alice", at: t0.addingTimeInterval(60), summary: "", url: nil, isOwn: false)
        let w = WaitingRun(automationID: a.id, event: ev, sessionID: "s", since: t0.addingTimeInterval(120))
        func record(_ id: String, ok: Bool) -> RunRecord { RunRecord(automationID: a.id, prID: pr.id, eventID: id, at: t0.addingTimeInterval(130), ok: ok, detail: "") }
        let now = t0.addingTimeInterval(3600)
        let r = AutomationMatcher.resume(waiting: [w], session: \.sessionID, state: { _ in .closed }, prs: [pr.id: pr], automations: [a], runs: [record("e", ok: false)],
                                         settingsEnabled: true, paused: false, accounts: [acct], now: now)
        XCTAssertEqual(r.start.map(\.event.id), ["e"], "dropped: \(r.dropped.map(\.1))")
        XCTAssertNil(AutomationMatcher.blocked(a, prID: pr.id, eventID: "e", runs: [record("e", ok: false)], now: now, manual: true))
        XCTAssertNotNil(AutomationMatcher.blocked(a, prID: pr.id, eventID: "manual:5", runs: [record("manual:5", ok: false)], now: now, manual: true))
        XCTAssertNotNil(AutomationMatcher.blocked(a, prID: pr.id, eventID: "e", runs: [record("e", ok: true)], now: now, manual: true))
    }
}
