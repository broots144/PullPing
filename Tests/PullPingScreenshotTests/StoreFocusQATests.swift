import XCTest
@testable import PullPing
@testable import PullPingCore

/// Shared fixture for the Store scenarios (QA harness H2-H4): a memory Store whose launcher captures the plan, whose installed
/// check says yes, and whose failures go to a sink instead of a beep and a panel. Nothing here opens a panel or a process.
@MainActor
class StoreQACase: QACase {
    final class Captured { var plans: [LaunchPlan] = [] }
    let captured = Captured()
    var failures: [String] = []
    static let prID = "PR_1"
    static let note = " (qa note)"

    var work: URL { sandbox.appendingPathComponent("work") }

    static func target(_ id: String, _ launcher: Launcher) -> LaunchTarget {
        LaunchTarget(id: id, name: id.capitalized, launcher: launcher, customCommand: launcher == .custom ? "open {script}" : "")
    }

    /// A fresh store per case: a manual event id has 1 s resolution and a second run on the same one is refused.
    func makeStore(autoFocus: OpenFocus = .keep, targets: [LaunchTarget]? = nil, handler: Bool = false,
                   _ configure: (inout AutomationFile) -> Void = { _ in }) -> Store {
        try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let store = Fixtures.sampleStore()
        let log = captured
        store.launcher = { plan in log.plans.append(plan); return (nil, Self.note, nil) }
        store.installed = { _ in true }
        store.failureSink = { [weak self] title, message in self?.failures.append("\(title): \(message)") }
        store.mutateAutomationFile { file in
            file.enabled = true
            file.repoFolders.roots = []
            file.autoFocus = autoFocus
            file.targets = targets ?? [Self.target("ghostex", .ghostex), Self.target("terminal", .terminal)]
            file.handler.enabled = handler
            file.handler.agent = .codex  // a Claude New Session would link a new Claude session, and the next resume reads ~/.claude
            configure(&file)
        }
        return store
    }

    var pr: (Store) -> TrackedPR { { $0.tracked.prs[Self.prID]! } }

    func rule(_ name: String, target: String? = "ghostex", focus: OpenFocus? = nil, linked: Bool = false) -> Automation {
        var a = Automation(name: name, kinds: [.reviewRequested], workingDirectory: work.path)
        a.mode = .auto
        a.agent = .codex
        a.target = target
        a.focus = focus
        if linked { a.sessionID = Automation.linkedSession }
        return a
    }

    func link(_ store: Store, session: String = "thread-1", focus: OpenFocus? = nil) -> SessionLink {
        let p = pr(store)
        var l = SessionLink(pr: PRRef(repo: p.repo, number: p.number), agent: .codex, sessionID: session, cwd: work.path, setAt: Date(), source: "qa", by: "")
        l.focus = focus
        return l
    }

    /// Runs `action` and waits (at most 5 s) for `runs` run records, which the store writes after the launcher returned.
    func capture(_ store: Store, runs: Int = 1, _ action: () -> Void) async -> [LaunchPlan] {
        let before = captured.plans.count, recorded = store.automationStore.load().runs.count
        action()
        for _ in 0..<250 where store.automationStore.load().runs.count < recorded + runs { try? await Task.sleep(for: .milliseconds(20)) }
        return Array(captured.plans.dropFirst(before))
    }

    func describe(_ plan: LaunchPlan) -> String {
        "focus=\(plan.focus.rawValue) focusRunning=\(plan.focusRunning.map { $0.joined(separator: " ") } ?? "nil") reuseSessionID=\(plan.reuseSessionID ?? "nil") launch=\(plan.launchLine.split(separator: " ").first.map(String.init) ?? "")"
    }

    func assertNoFailures(file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(failures, [], "HARNESS: a run failed that should have started", file: file, line: line)
    }
}

final class StoreFocusQATests: StoreQACase {
    func test_S01_automaticRunOpensAsRuleAndSettingSayNotAsAClickWould() async throws {
        var lines: [String] = []
        for (label, autoFocus, ruleFocus, expected) in [("autoFocus keep", OpenFocus.keep, OpenFocus?.none, OpenFocus.keep),
                                                        ("autoFocus show", .show, nil, .show),
                                                        ("autoFocus show, rule keep", .show, .keep, .keep)] {
            let r = rule("Auto rule", focus: ruleFocus)
            let store = makeStore(autoFocus: autoFocus)
            let plans = await capture(store) { store.run(r, prID: Self.prID, event: nil, auto: true) }
            let detail = store.automationStore.load().runs.last?.detail
            lines.append("\(label): \(plans.first.map(describe) ?? "no plan") detail=\(detail ?? "nil")")
            XCTAssertEqual(plans.count, 1, "HARNESS: \(label): no plan captured")
            XCTAssertEqual(plans.first?.focus, expected, label)
            XCTAssertEqual(detail, "Ghostex" + Self.note, label)
        }
        evidence("given-cases.txt", "rule on ghostex, auto, no session; (autoFocus, rule.focus): (keep, nil) (show, nil) (show, keep)")
        evidence("then-plans.txt", lines.joined(separator: "\n"))
        assertNoFailures()
    }

    func test_S02_plainClickShowsEvenWhenTheFileSaysKeepEverywhere() async throws {
        var lines: [String] = []
        for (label, focus, expected) in [("click", OpenFocus.show, OpenFocus.show), ("eye button", .keep, .keep)] {
            let r = rule("Resume rule", focus: .keep, linked: true)
            let store = makeStore(autoFocus: .keep)
            store.mutateAutomationFile { $0.setLink(self.link(store, focus: .keep)); $0.automations = [r] }
            let plans = await capture(store) { focus == .show ? store.run(r, prID: Self.prID, event: nil) : store.run(r, prID: Self.prID, event: nil, focus: .keep) }
            lines.append("\(label): \(plans.first.map(describe) ?? "no plan")")
            XCTAssertEqual(plans.count, 1, "HARNESS: \(label): no plan captured")
            XCTAssertEqual(plans.first?.focus, expected, label)
        }
        evidence("given-file.txt", "autoFocus=keep, rule.focus=keep, link.focus=keep (codex session thread-1), rule resumes the linked session")
        evidence("then-plans.txt", lines.joined(separator: "\n"))
        assertNoFailures()
    }

    func test_S03_automaticRunNeverReusesARunningSessionAKeepClickLooksForIt() async throws {
        var lines: [String] = []
        var results: [String: LaunchPlan] = [:]
        for label in ["automatic", "keep click"] {
            let store = makeStore(autoFocus: .keep) { file in file.targets = [Self.target("ghostex", .ghostex)] }
            let p = pr(store)
            var hook = rule("Hook")
            hook.pr = PRRef(repo: p.repo, number: p.number)
            hook.sessionID = "thread-1"
            store.mutateAutomationFile { $0.automations = [hook] }
            let plans = await capture(store) {
                label == "automatic" ? store.run(hook, prID: Self.prID, event: nil, auto: true) : store.run(hook, prID: Self.prID, event: nil, focus: .keep)
            }
            XCTAssertEqual(plans.count, 1, "HARNESS: \(label): no plan captured")
            if let plan = plans.first { results[label] = plan; lines.append("\(label): \(describe(plan))") }
        }
        evidence("given-hook.txt", "hook pinned to codex session thread-1, Ghostex target reuseRunning=true, autoFocus=keep")
        evidence("then-plans.txt", lines.joined(separator: "\n"))
        XCTAssertNil(results["automatic"]?.focusRunning)
        XCTAssertEqual(results["keep click"]?.focusRunning, ["sessions", "--json"])
        XCTAssertEqual(results["keep click"]?.reuseSessionID, "thread-1")
        assertNoFailures()
    }

    func test_S08_automaticRunWaitsWhenGhostexDoesNotSayWhetherItsSessionRuns() async throws {
        var lines: [String] = []
        for (label, running) in [("no answer", Bool?.none), ("running", true), ("not running", false)] {
            let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
            let r = rule("Resume rule", linked: true)
            store.mutateAutomationFile { $0.setLink(self.link(store)); $0.automations = [r] }
            let state: SessionState = running == nil ? .busy(.unknown) : running == true ? .busy(.working) : .closed
            store.sessionStates = { ids in Dictionary(uniqueKeysWithValues: ids.map { ($0, state) }) }
            let event = PREvent(id: "e", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
            let match = AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: pr(store), event: event)
            let before = captured.plans.count
            let held = await store.startAutomatic([match])
            if running == false { for _ in 0..<250 where captured.plans.count == before { try? await Task.sleep(for: .milliseconds(20)) } } else { try? await Task.sleep(for: .milliseconds(200)) }
            let started = captured.plans.count - before, waiting = store.automationStore.load().waitingRuns.map(\.sessionID)
            lines.append("\(label): started=\(started) live=\(held.live.count) unsure=\(held.unsure.count) waiting=\(waiting)")
            XCTAssertEqual(started, running == false ? 1 : 0, label)
            XCTAssertEqual([held.live.count, held.unsure.count], [running == true ? 1 : 0, running == nil ? 1 : 0], label)
            XCTAssertEqual(waiting, running == false ? [] : ["thread-1"], label)
        }
        evidence("given-rule.txt", "auto rule on Ghostex resuming linked codex session thread-1; the Ghostex check answers nil, true, false")
        evidence("then-results.txt", lines.joined(separator: "\n"))
        assertNoFailures()
    }

    /// An open, idle session is never resumed or typed into: a new one gets the hand-off text before the rule's own prompt, and
    /// the link stays with the old one.
    func test_S09_anOpenIdleSessionIsAskedByANewOne() async throws {
        let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
        var first = rule("First rule", linked: true), second = rule("Second rule", linked: true)
        (first.agent, second.agent) = (.claude, .claude)
        first.prompt = "BARE TASK"  // no placeholders: the hand-off text must not depend on one
        var old = link(store)
        old.agent = .claude
        // Resuming a Claude link needs its transcript; a throwaway config dir holds one.
        let config = sandbox.appendingPathComponent("claude")
        let transcripts = config.appendingPathComponent("projects/p")
        try FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
        try Data().write(to: transcripts.appendingPathComponent("thread-1.jsonl"))
        let before = getenv("CLAUDE_CONFIG_DIR").map { String(cString: $0) }
        setenv("CLAUDE_CONFIG_DIR", config.path, 1)
        defer { if let before { setenv("CLAUDE_CONFIG_DIR", before, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") } }
        store.mutateAutomationFile { $0.setLink(old); $0.automations = [first, second] }
        store.sessionStates = { ids in Dictionary(uniqueKeysWithValues: ids.map { ($0, .open(Peer(name: "old one", socket: "/tmp/x.sock"))) }) }
        let event = PREvent(id: "e", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        let matches = store.automationFile.automations.map { AutomationMatcher.Match(automation: $0, pr: pr(store), event: event) }
        var held = 0
        let plans = await capture(store) { Task { held = await store.startAutomatic(matches).live.count } }
        XCTAssertEqual(plans.count, 1)
        let plan = try XCTUnwrap(plans.first)
        XCTAssertNil(plan.reuseSessionID)
        XCTAssertNil(plan.focusRunning)
        XCTAssertNil(plan.draftLine)
        XCTAssertFalse(plan.script.contains("--resume"))
        XCTAssertTrue(plan.promptText.hasPrefix("PullPing (hand-off):"))
        XCTAssertTrue(plan.promptText.hasSuffix("BARE TASK"))
        for part in ["name \"old one\"", "session id thread-1", "uds:/tmp/x.sock", "3 minutes", "thread-1.jsonl", "do nothing the task below says"] { XCTAssertTrue(plan.promptText.contains(part), part) }
        XCTAssertEqual(store.automationStore.load().link(for: pr(store).repo, number: pr(store).number)?.sessionID, "thread-1")
        XCTAssertEqual(held, 0, "the run just started covers the second rule on the same pull request")
        XCTAssertTrue(store.automationStore.load().waitingRuns.isEmpty)
        assertNoFailures()
    }

    /// A held stack starts one run that counts against, and links, every pull request it covers.
    func test_S12_aStackStartsOneRunForAllItsPullRequests() async throws {
        let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
        var r = rule("Re-review", linked: true)
        (r.myReview, r.agent) = (.commented, .claude)
        r.kinds = [.newCommits]
        var lower = pr(store)
        (lower.headRef, lower.baseRef, lower.defaultBranch, lower.headOID) = ("part-1", "main", "main", "aaaa")
        lower.myReview = MyReview(state: "COMMENTED", commitOID: "0", submittedAt: Date())
        var upper = TrackedPR(id: "PR_UP", accountID: lower.accountID, firstTrackedAt: lower.firstTrackedAt)
        (upper.repo, upper.number, upper.url, upper.authorLogin, upper.roles) = (lower.repo, 99, lower.url.appendingPathComponent("up"), lower.authorLogin, lower.roles)
        (upper.headRef, upper.baseRef, upper.defaultBranch, upper.headOID, upper.myReview) = ("part-2", "part-1", "main", "bbbb", lower.myReview)
        store.mutate { $0.prs[lower.id] = lower; $0.prs[upper.id] = upper }
        store.mutateAutomationFile { $0.automations = [r] }
        store.sessionStates = { _ in [:] }
        let pushed = Date().addingTimeInterval(-600)
        let matches = [lower, upper].map { p in
            AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: p,
                                    event: PREvent(id: "head:\(p.headOID)", prID: p.id, kind: .newCommits, actor: "alice", at: pushed, summary: "", url: nil, isOwn: false))
        }
        store.hold(matches)
        XCTAssertEqual(store.automationStore.load().stackRuns.count, 2)
        let plans = await capture(store, runs: 2) { Task { await store.releaseStacks() } }
        XCTAssertEqual(plans.count, 1)
        let prompt = try XCTUnwrap(plans.first).promptText
        XCTAssertTrue(prompt.hasPrefix("PullPing (stack):"))
        for part in ["covers 2 pull requests", "(head aaaa)", "(head bbbb)"] { XCTAssertTrue(prompt.contains(part), part) }
        let file = store.automationStore.load()
        XCTAssertTrue(file.stackRuns.isEmpty)
        XCTAssertEqual(Set(file.runs.map(\.prID)), [lower.id, upper.id])
        let session = try XCTUnwrap(file.link(for: lower.repo, number: lower.number)?.sessionID)
        XCTAssertEqual(file.link(for: upper.repo, number: upper.number)?.sessionID, session)
        assertNoFailures()
    }

    /// The night this is for: a stack already linked to one session, open and idle, or closed.
    func test_S13_aLinkedStackAsksItsOpenSessionOnceAndResumesAClosedOneOnce() async throws {
        let config = sandbox.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: config.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
        try Data().write(to: config.appendingPathComponent("projects/p/thread-1.jsonl"))
        let before = getenv("CLAUDE_CONFIG_DIR").map { String(cString: $0) }
        setenv("CLAUDE_CONFIG_DIR", config.path, 1)
        defer { if let before { setenv("CLAUDE_CONFIG_DIR", before, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") } }
        for open in [true, false] {
            let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
            var r = rule("Re-review", linked: true)
            (r.myReview, r.agent, r.kinds) = (.commented, .claude, [.newCommits])
            var lower = pr(store)
            (lower.headRef, lower.baseRef, lower.defaultBranch, lower.headOID) = ("part-1", "main", "main", "aaaa")
            lower.myReview = MyReview(state: "COMMENTED", commitOID: "0", submittedAt: Date())
            var upper = TrackedPR(id: "PR_UP", accountID: lower.accountID, firstTrackedAt: lower.firstTrackedAt)
            (upper.repo, upper.number, upper.url, upper.authorLogin, upper.roles) = (lower.repo, 99, lower.url.appendingPathComponent("up"), lower.authorLogin, lower.roles)
            (upper.headRef, upper.baseRef, upper.defaultBranch, upper.headOID, upper.myReview) = ("part-2", "part-1", "main", "bbbb", lower.myReview)
            XCTAssertEqual(try JSONDecoder().decode(TrackedPR.self, from: JSONEncoder().encode(upper)).baseRef, "part-1")
            store.mutate { $0.prs[lower.id] = lower; $0.prs[upper.id] = upper }
            var links = [link(store), link(store)]
            links[1].pr = PRRef(repo: upper.repo, number: upper.number)
            links = links.map { var l = $0; l.agent = .claude; return l }
            store.mutateAutomationFile { file in file.automations = [r]; for l in links { file.setLink(l) } }
            store.sessionStates = { ids in Dictionary(uniqueKeysWithValues: ids.map { ($0, open ? .open(Peer(name: "old one")) : .closed) }) }
            let pushed = Date().addingTimeInterval(-600)
            let matches = [lower, upper].map { p in
                AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: p,
                                        event: PREvent(id: "head:\(p.headOID)", prID: p.id, kind: .newCommits, actor: "alice", at: pushed, summary: "", url: nil, isOwn: false))
            }
            store.hold(matches)
            let plans = await capture(store, runs: 2) { Task { await store.releaseStacks() } }
            XCTAssertEqual(plans.count, 1, "open=\(open)")
            let plan = try XCTUnwrap(plans.first)
            let ids = [lower, upper].map { store.automationStore.load().link(for: $0.repo, number: $0.number)?.sessionID }
            XCTAssertEqual(ids, ["thread-1", "thread-1"], "open=\(open)")
            if open {
                XCTAssertTrue(plan.promptText.hasPrefix("PullPing (hand-off):"))
                XCTAssertTrue(plan.promptText.contains("PullPing (stack):"))
                XCTAssertTrue(plan.promptText.contains("--session thread-1"))
                XCTAssertNil(plan.reuseSessionID)
            } else {
                XCTAssertTrue(plan.promptText.hasPrefix("PullPing (stack):"))
                XCTAssertTrue(plan.script.contains("--resume"))
            }
            // Seconds later nothing shows the session as running yet: a second run still must not start on it.
            store.hold([AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: upper,
                                                event: PREvent(id: "head:new", prID: upper.id, kind: .newCommits, actor: "alice", at: pushed, summary: "", url: nil, isOwn: false))])
            let count = captured.plans.count
            await store.releaseStacks()
            XCTAssertEqual(captured.plans.count, count)
        }
        assertNoFailures()
    }

    func test_S11_aReReviewRuleWithNoLinkStartsANewSessionAndLinksIt() async throws {
        let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
        var r = rule("Re-review", linked: true)
        r.myReview = .commented
        r.agent = .claude
        store.mutateAutomationFile { $0.automations = [r] }
        store.sessionStates = { ids in XCTAssertEqual(ids, [], "no linked session to ask about"); return [:] }
        XCTAssertNil(store.runBlocked(store.automationFile.automations[0], pr(store)))
        let event = PREvent(id: "e", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        let match = AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: pr(store), event: event)
        let plans = await capture(store) { Task { _ = await store.startAutomatic([match]) } }
        XCTAssertEqual(plans.count, 1)
        XCTAssertNil(plans.first?.reuseSessionID)
        XCTAssertFalse(plans.first?.promptText.contains("PullPing (hand-off)") ?? true)
        let linked = store.automationStore.load().link(for: pr(store).repo, number: pr(store).number)
        XCTAssertNotNil(linked)
        XCTAssertEqual(linked?.cwd, plans.first?.cwd)
        assertNoFailures()
    }

    func test_S10_aReminderOffersTheWaitingRunAndSaysWhatItWaitsFor() {
        let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
        let r = rule("Resume rule", linked: true)
        let event = PREvent(id: "e", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        store.mutateAutomationFile { file in
            file.setLink(self.link(store))
            file.automations = [r]
            file.waitingRuns = [WaitingRun(automationID: r.id, event: event, sessionID: "thread-1", since: Date(), why: WaitReason.working.rawValue)]
        }
        let reminder = Reminders.event(for: pr(store), now: Date())
        let shown = store.agentButtons(pr(store), events: [reminder], offers: [], live: [], now: Date())
        XCTAssertEqual(shown.actions.map(\.title), ["Go to Session"])
        XCTAssertEqual(shown.actions.map(\.keepsOpen), [false])
        XCTAssertEqual(shown.waiting, "Waiting to run Resume rule: its linked session is working")
        XCTAssertTrue(store.agentButtons(pr(store), events: [event], offers: [], live: [], now: Date()).actions.isEmpty)
    }

    /// Four more ask-mode rules than a pop-up has room for are fine: the builder is called directly, no panel shows.
    func test_S04_offerGetsAKeepTwinUnlessGoToSessionBackgroundOrCustom() async throws {
        func offers(_ store: Store) -> [PanelAction] {
            let p = pr(store)
            let early = p.events.first!, late = p.events.last!
            var bg = rule("Background rule", target: nil)
            bg.background = .review
            let rules = [rule("Ghostex rule"), rule("Terminal rule", target: "terminal"), bg, rule("Custom rule", target: "custom")]
            store.mutateAutomationFile { file in
                file.targets = [Self.target("ghostex", .ghostex), Self.target("terminal", .terminal), Self.target("custom", .custom)]
                file.automations = rules
            }
            let matches = rules.map { AutomationMatcher.Match(automation: $0, pr: p, event: late) }
            let liveMatch = AutomationMatcher.Match(automation: rules[0], pr: p, event: early)
            return store.offerActions(pr: p, offers: matches + [liveMatch], live: [liveMatch])
        }
        let first = makeStore()
        let actions = offers(first)
        let summary = actions.map { "\($0.title): quiet=\($0.quiet != nil)" }
        evidence("given-offers.txt", "ghostex rule, terminal rule, background rule, custom-command rule, ghostex rule again as a live match")
        evidence("then-actions.txt", summary.joined(separator: "\n"))
        XCTAssertEqual(actions.map(\.title), ["Run Ghostex rule", "Run Terminal rule", "Review in Background", "Run Custom rule", "Go to Session"])
        XCTAssertEqual(actions.map { $0.quiet != nil }, [true, true, false, false, false])

        let quietPlans = await capture(first) { actions[0].quiet?() }
        let second = makeStore()
        let showActions = offers(second)
        let showPlans = await capture(second) { showActions[0].run() }
        evidence("when-click.txt", "quiet: \(quietPlans.first.map(describe) ?? "no plan")\nrun: \(showPlans.first.map(describe) ?? "no plan")")
        XCTAssertEqual(quietPlans.first?.focus, .keep)
        XCTAssertEqual(showPlans.first?.focus, .show)
        XCTAssertEqual(quietPlans.count + showPlans.count, 2, "HARNESS: plan not captured")
        assertNoFailures()
    }

    func test_S05_handleWithAgentButtonsGetKeepTwinsOnlyWhenTheDefaultTargetCanOpenWithoutShowing() async throws {
        let store = makeStore(handler: true) { file in
            file.targets = [Self.target("ghostex", .ghostex), Self.target("custom", .custom)]
        }
        store.mutateAutomationFile { $0.setLink(self.link(store)) }
        let p = pr(store)
        let first = store.handlerActions(p, event: nil, scenario: nil)
        let firstSummary = first.map { "\($0.title): quiet=\($0.quiet != nil)" }
        XCTAssertEqual(first.map(\.title).prefix(2), ["Resume Session", "New Session"])
        XCTAssertEqual(first.prefix(2).map { $0.quiet != nil }, [true, true])
        let plans = await capture(store) { first.first { $0.title == "Resume Session" }?.quiet?() }

        store.mutateAutomationFile { $0.targets = [Self.target("custom", .custom), Self.target("ghostex", .ghostex)] }
        let second = store.handlerActions(p, event: nil, scenario: nil)
        let secondSummary = second.map { "\($0.title): quiet=\($0.quiet != nil)" }
        evidence("given-targets.txt", "build 1: [ghostex, custom]; build 2: [custom, ghostex]; linked codex session thread-1")
        evidence("then-actions.txt", "build 1\n" + firstSummary.joined(separator: "\n") + "\nbuild 2\n" + secondSummary.joined(separator: "\n"))
        evidence("when-resume-quiet.txt", plans.first.map(describe) ?? "no plan")
        XCTAssertEqual(plans.count, 1, "HARNESS: plan not captured")
        XCTAssertEqual(plans.first?.focus, .keep)
        XCTAssertEqual(plans.first?.focusRunning, ["sessions", "--json"])
        XCTAssertFalse(second.isEmpty)
        XCTAssertEqual(second.filter { $0.quiet != nil }.count, 0, "no Keep twin when the default target is a custom command")
        assertNoFailures()
    }

    func test_S06_aRunWhoseLineCouldNotReachItsRunningSessionIsRecordedAsFailedAndDoesNotUseUpTheRunCap() async throws {
        let listed = #"{"ok":true,"sessions":[{"title":"qa","globalRef":"S1:P1:G2","status":"running","agentName":"codex","agentSessionId":"thread-1"}]}"#
        let runner = FakeRunner()
        runner.answers = ["sessions": (0, listed), "send-message": (1, "")]
        let runs = sandbox.appendingPathComponent("runs")
        var r = rule("Resume rule", linked: true)
        r.maxRunsPerPR = 1
        let store = makeStore(autoFocus: .keep)
        store.mutateAutomationFile { $0.setLink(self.link(store)); $0.automations = [r] }
        // The real launcher on the fake runner (H2 seam), its prompt file in the sandbox instead of the app's runs folder.
        store.launcher = { plan in
            var p = plan
            p.promptPath = runs.appendingPathComponent("\(UUID().uuidString).prompt.md").path
            return AgentLauncher.run(p, runsDir: runs, runner: runner.run)
        }
        _ = await capture(store) { store.run(r, prID: Self.prID, event: nil, focus: .keep) }
        try await Task.sleep(for: .milliseconds(1_200))  // a manual event id has 1 s resolution
        _ = await capture(store) { store.run(r, prID: Self.prID, event: nil, focus: .keep) }
        let records = store.automationStore.load().runs
        evidence("given-fake.txt", "Keep click on linked codex session thread-1 (listed by sessions --json); send-message -> exit 1; rule maxRunsPerPR 1")
        evidence("then-records.txt", records.map { "ok=\($0.ok) \($0.detail)" }.joined(separator: "\n") + "\ncalls=\(runner.log)\nfailures=\(failures)")
        XCTAssertEqual(records.map(\.ok), [false, false], "both runs recorded as failed; the second one was not blocked by the cap")
        XCTAssertEqual(runner.log.filter { $0.hasPrefix("ghostex send-message") }.count, 2)
        XCTAssertEqual(failures.filter { $0.contains("Couldn't start") }.count, 2, "the failure sink fired for each: \(failures)")
        XCTAssertFalse(failures.contains { $0.contains("Already ran") }, "\(failures)")
        XCTAssertEqual(runner.unexpected, [], "HARNESS: unanswered call")
    }
}
