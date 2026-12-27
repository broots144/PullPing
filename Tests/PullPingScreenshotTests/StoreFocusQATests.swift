import XCTest
@testable import PullPing
@testable import PullPingCore

/// The linked session's made-up id, another one in every test process: `DeliveryDesk` looks for it among the Mac's running processes,
/// where a test that runs beside this one may hold it.
let thread1 = "t\(getpid())"  // a notice shows the first 8 characters

/// Shared fixture for the Store scenarios (QA harness H2-H4): a memory Store whose launcher captures the plan, whose installed
/// check says yes, and whose failures go to a sink instead of a beep and a panel. Nothing here opens a panel or a process.
@MainActor
class StoreQACase: QACase {
    final class Captured { var plans: [LaunchPlan] = [], shown: [String] = [] }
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
        store.launcher = { plan in log.plans.append(plan); return (nil, Self.note) }
        store.installed = { _ in true }
        store.liveEnvironment = ["HOME": sandbox.path, "PULLPING_LIVE_DIR": sandbox.appendingPathComponent("live").path]
        store.showWindow = { id, _ in log.shown.append(id) }
        // Every look is 11 seconds after the one before: the router's second look and its limits pass without waiting for them.
        var looks = 0.0
        store.deliveryClock = { looks += 1; return Date().addingTimeInterval(looks * 11) }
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

    func link(_ store: Store, session: String = thread1, focus: OpenFocus? = nil) -> SessionLink {
        let p = pr(store)
        var l = SessionLink(pr: p.ref, agent: .codex, sessionID: session, cwd: work.path, setAt: Date(), source: "qa", by: "")
        l.focus = focus
        return l
    }

    /// Runs `action` and waits (at most 5 s) for `runs` run records, which the store writes after the launcher returned.
    func capture(_ store: Store, runs: Int = 1, _ action: () -> Void) async -> [LaunchPlan] {
        let before = captured.plans.count, recorded = store.automationStore.load().runs.count
        action()
        for _ in 0..<250 where store.automationStore.load().runs.count < recorded + runs { try? await Task.sleep(for: .milliseconds(20)) }
        func waits() -> Bool { store.automationStore.load().deliveries.contains { if case .waiting = $0.state { $0.failure == nil } else { false } } }
        for _ in 0..<250 where store.following || waits() { store.followDeliveries(); try? await Task.sleep(for: .milliseconds(20)) }
        return Array(captured.plans.dropFirst(before))
    }

    func describe(_ plan: LaunchPlan) -> String {
        "focus=\(plan.focus.rawValue) launch=\(plan.launchLine.split(separator: " ").first.map(String.init) ?? "")"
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
        evidence("given-file.txt", "autoFocus=keep, rule.focus=keep, link.focus=keep (codex session \(thread1)), rule resumes the linked session")
        evidence("then-plans.txt", lines.joined(separator: "\n"))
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
        let pushed = Date().addingTimeInterval(-600)
        let matches = [lower, upper].map { p in
            AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: p,
                                    event: PREvent(id: "head:\(p.headOID)", prID: p.id, kind: .newCommits, actor: "alice", at: pushed, summary: "", url: nil, isOwn: false))
        }
        store.hold(matches)
        XCTAssertEqual(store.automationStore.load().stackRuns.count, 2)
        let plans = await capture(store, runs: 2) { store.releaseStacks() }
        XCTAssertEqual(plans.count, 1)
        let prompt = try XCTUnwrap(plans.first).promptText
        XCTAssertTrue(prompt.hasPrefix("PullPing (stack):"))
        for part in ["covers 2 pull requests", "(head aaaa)", "(head bbbb)"] { XCTAssertTrue(prompt.contains(part), part) }
        let file = store.automationStore.load()
        XCTAssertTrue(file.stackRuns.isEmpty)
        XCTAssertEqual(Set(file.runs.map(\.prID)), [lower.id, upper.id])
        let session = try XCTUnwrap(file.link(for: lower.ref)?.sessionID)
        XCTAssertEqual(file.link(for: upper.ref)?.sessionID, session)
        assertNoFailures()
    }

    /// The night this is for: a stack already linked to one session.
    func test_S13_aLinkedStackResumesItsSessionOnce() async throws {
        let config = sandbox.appendingPathComponent("claude")
        try FileManager.default.createDirectory(at: config.appendingPathComponent("projects/p"), withIntermediateDirectories: true)
        try Data().write(to: config.appendingPathComponent("projects/p/\(thread1).jsonl"))
        let before = getenv("CLAUDE_CONFIG_DIR").map { String(cString: $0) }
        setenv("CLAUDE_CONFIG_DIR", config.path, 1)
        defer { if let before { setenv("CLAUDE_CONFIG_DIR", before, 1) } else { unsetenv("CLAUDE_CONFIG_DIR") } }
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
        links[1].pr = upper.ref
        links = links.map { var l = $0; l.agent = .claude; return l }
        store.mutateAutomationFile { file in file.automations = [r]; for l in links { file.setLink(l) } }
        let pushed = Date().addingTimeInterval(-600)
        let matches = [lower, upper].map { p in
            AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: p,
                                    event: PREvent(id: "head:\(p.headOID)", prID: p.id, kind: .newCommits, actor: "alice", at: pushed, summary: "", url: nil, isOwn: false))
        }
        store.hold(matches)
        let plans = await capture(store, runs: 2) { store.releaseStacks() }
        XCTAssertEqual(plans.count, 1)
        let plan = try XCTUnwrap(plans.first)
        XCTAssertEqual([lower, upper].map { store.automationStore.load().link(for: $0.ref)?.sessionID }, [thread1, thread1])
        XCTAssertTrue(plan.promptText.hasPrefix("PullPing (stack):"))
        XCTAssertTrue(plan.script.contains("--resume"))
        // A push seconds later waits out the cooldown: a second run does not start on the session.
        store.hold([AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: upper,
                                            event: PREvent(id: "head:new", prID: upper.id, kind: .newCommits, actor: "alice", at: pushed, summary: "", url: nil, isOwn: false))])
        let count = captured.plans.count
        store.releaseStacks()
        XCTAssertEqual(captured.plans.count, count)
        assertNoFailures()
    }

    func test_S11_aReReviewRuleWithNoLinkStartsANewSessionAndLinksIt() async throws {
        let store = makeStore(targets: [Self.target("ghostex", .ghostex)])
        var r = rule("Re-review", linked: true)
        r.myReview = .commented
        r.agent = .claude
        store.mutateAutomationFile { $0.automations = [r] }
        XCTAssertNil(store.runBlocked(store.automationFile.automations[0], pr(store)))
        let event = PREvent(id: "e", prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        let match = AutomationMatcher.Match(automation: store.automationFile.automations[0], pr: pr(store), event: event)
        let plans = await capture(store) { store.startAutomatic([match]) }
        XCTAssertEqual(plans.count, 1)
        let linked = store.automationStore.load().link(for: pr(store).ref)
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
            file.waitingRuns = [WaitingRun(automationID: r.id, event: event, sessionID: thread1, since: Date(), why: WaitReason.cooldown.rawValue)]
        }
        let reminder = Reminders.event(for: pr(store), now: Date())
        let shown = store.agentButtons(pr(store), events: [reminder], offers: [], now: Date())
        XCTAssertEqual(shown.actions.map(\.title), ["Run Resume rule"])
        XCTAssertEqual(shown.actions.map(\.keepsOpen), [false])
        XCTAssertEqual(shown.waiting, "Waiting to run Resume rule: it ran on this pull request a short time ago")
        XCTAssertTrue(store.agentButtons(pr(store), events: [event], offers: [], now: Date()).actions.isEmpty)
    }

    /// Four more ask-mode rules than a pop-up has room for are fine: the builder is called directly, no panel shows.
    func test_S04_offerGetsAKeepTwinUnlessBackgroundOrCustom() async throws {
        func offers(_ store: Store) -> [PanelAction] {
            let p = pr(store)
            let late = p.events.last!
            var bg = rule("Background rule", target: nil)
            bg.background = .review
            let rules = [rule("Ghostex rule"), rule("Terminal rule", target: "terminal"), bg, rule("Custom rule", target: "custom")]
            store.mutateAutomationFile { file in
                file.targets = [Self.target("ghostex", .ghostex), Self.target("terminal", .terminal), Self.target("custom", .custom)]
                file.automations = rules
            }
            let matches = rules.map { AutomationMatcher.Match(automation: $0, pr: p, event: late) }
            return store.offerActions(pr: p, offers: matches)
        }
        let first = makeStore()
        let actions = offers(first)
        let summary = actions.map { "\($0.title): quiet=\($0.quiet != nil)" }
        evidence("given-offers.txt", "ghostex rule, terminal rule, background rule, custom-command rule")
        evidence("then-actions.txt", summary.joined(separator: "\n"))
        XCTAssertEqual(actions.map(\.title), ["Run Ghostex rule", "Run Terminal rule", "Review in Background", "Run Custom rule"])
        XCTAssertEqual(actions.map { $0.quiet != nil }, [true, true, false, false])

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
        evidence("given-targets.txt", "build 1: [ghostex, custom]; build 2: [custom, ghostex]; linked codex session \(thread1)")
        evidence("then-actions.txt", "build 1\n" + firstSummary.joined(separator: "\n") + "\nbuild 2\n" + secondSummary.joined(separator: "\n"))
        evidence("when-resume-quiet.txt", plans.first.map(describe) ?? "no plan")
        XCTAssertEqual(plans.count, 1, "HARNESS: plan not captured")
        XCTAssertEqual(plans.first?.focus, .keep)
        XCTAssertFalse(second.isEmpty)
        XCTAssertEqual(second.filter { $0.quiet != nil }.count, 0, "no Keep twin when the default target is a custom command")
        assertNoFailures()
    }
}
