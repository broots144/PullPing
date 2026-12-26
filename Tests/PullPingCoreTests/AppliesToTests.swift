import XCTest
@testable import PullPingCore

/// Which items a rule or Handle with Agent acts on (`Automation.appliesTo`): nothing written before discussions were tracked may act
/// on one, and pull requests and issues behave as before.
/// `Fixtures/v0141-automations.json` was written by 0.14.1's own encoder; `Fixtures/v0141-behaviour.json` is what the matcher
/// did with it just before the targets came (`V0141.behaviour`, run once on that code).
final class AppliesToTests: XCTestCase {
    private var dir: URL!
    private var store: AutomationStore!

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = AutomationStore(url: dir.appendingPathComponent("automations.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    private func write(_ change: (inout [String: Any]) -> Void = { _ in }) throws -> AutomationFile {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: fixture("v0141-automations")) as? [String: Any])
        change(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: store.url!)
        return store.load()
    }

    private func discussion(_ id: String = "D_43", roles: Set<Role> = []) -> TrackedPR {
        var d = V0141.item(id, 43, roles: roles)
        (d.isDiscussion, d.url) = (true, URL(string: "https://github.com/octo-org/widgets/discussions/43")!)
        return d
    }

    private func issue() -> TrackedPR { V0141.items().first { $0.id == "I_43" }! }

    private func run(_ args: [String], state: [TrackedPR] = [], env: [String: String] = [:]) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(args, store: store, env: ["HOME": dir.path, "PWD": dir.path, "PULLPING_REQUESTS": dir.appendingPathComponent("requests").path].merging(env) { $1 },
                          now: V0141.now, state: { self.tracked(state) })
    }

    private func tracked(_ prs: [TrackedPR]) -> TrackedState {
        var state = TrackedState()
        for pr in prs { state.prs[pr.id] = pr }
        return state
    }

    // MARK: A file from 0.14.1

    /// Every kind of event on a discussion, whoever wrote it and whatever part I have in it: no run, offer, queue entry, skip line,
    /// heads-up, menu entry or button, and no missed run is caught up.
    func testNothingFromBeforeActsOnADiscussion() throws {
        let file = try write()
        XCTAssertEqual(file.automations.count, 9)
        XCTAssertTrue(file.automations.allSatisfy { $0.appliesTo == [.involved, .issues] } && file.handler.appliesTo == [.involved, .issues])
        for (i, roles) in [[], [.author], [.commenter], [.mentioned], [.author, .commenter]].enumerated() as EnumeratedSequence<[Set<Role>]> {
            for state in [PRState.open, .closed] {
                var d = discussion("D_\(i)", roles: roles)
                (d.state, d.watched, d.headOID) = (state, roles.isEmpty, "ddd")
                let result = V0141.behaviour(file, on: [d], kinds: EventKind.allCases)
                XCTAssertEqual(result.filter { !$0.value.isEmpty }, [:], "\(roles) \(state)")
                // Only a click drafts a reply to an open one.
                for action in BackgroundAction.allCases {
                    XCTAssertEqual(BackgroundQueue.eligible(action, pr: d) == nil, action == .triage && state == .open, action.rawValue)
                }
                // Held and queued runs, had one come from somewhere: dropped, never started.
                let a = file.automations[0], event = V0141.event(d, .newCommits)
                let held = [WaitingRun(automationID: a.id, event: event, sessionID: "s", since: V0141.now.addingTimeInterval(-600))]
                let waiting = AutomationMatcher.resume(waiting: held, prs: [d.id: d], automations: file.automations, runs: [], settingsEnabled: true, paused: false,
                                                       accounts: [V0141.account], now: V0141.now, sessions: file.sessions)
                XCTAssertTrue(waiting.start.isEmpty && waiting.keep.isEmpty)
                let stack = Stacks.release(held: held, prs: [d.id: d], automations: file.automations, runs: [], settingsEnabled: true, paused: false,
                                           accounts: [V0141.account], now: V0141.now, sessions: file.sessions, count: 3)
                XCTAssertTrue(stack.start.isEmpty && stack.keep.isEmpty)
                let queue = [QueuedRun(automationID: a.id, event: event), QueuedRun(automationID: file.automations[5].id, event: event, firstReview: V0141.now)]
                let plan = V0141.plan([], [d], file, queue: queue)
                XCTAssertFalse(plan.contains { $0.hasPrefix("auto") || $0.hasPrefix("offer") }, "\(plan)")
            }
        }
    }

    /// The same for a pull request that is only on the watch list, whatever its repository's level: every kind of event, alone and all at
    /// once, by anyone, held and queued runs, a manual first review running, missed runs. Only a click reaches one.
    func testNothingFromBeforeStartsOnAPullRequestIOnlyWatch() throws {
        var file = try write()
        for everything in [false, true] {
            for state in [PRState.open, .merged, .closed] {
                var pr = V0141.item("PR_list", 90, roles: [])
                (pr.foundByList, pr.everything, pr.state, pr.headOID) = (true, everything, state, "ddd")
                XCTAssertTrue(pr.isListOnly)
                let result = V0141.behaviour(file, on: [pr], kinds: EventKind.allCases).filter { !$0.key.hasSuffix(" menu") }
                XCTAssertEqual(result.filter { !$0.value.isEmpty }, [:], "\(everything) \(state)")
                let all = EventKind.allCases.map { V0141.event(pr, $0) }
                XCTAssertEqual(V0141.plan(all, [pr], file), [])
                XCTAssertNil(file.handler.handlerEvent(in: all, on: pr))
                for a in file.automations {
                    let held = [WaitingRun(automationID: a.id, event: all[0], sessionID: "s", since: V0141.now.addingTimeInterval(-600))]
                    let waiting = AutomationMatcher.resume(waiting: held, prs: [pr.id: pr], automations: file.automations, runs: [], settingsEnabled: true, paused: false,
                                                           accounts: [V0141.account], now: V0141.now, sessions: file.sessions)
                    XCTAssertTrue(waiting.start.isEmpty && waiting.keep.isEmpty, a.name)
                    let stack = Stacks.release(held: held, prs: [pr.id: pr], automations: file.automations, runs: [], settingsEnabled: true, paused: false,
                                               accounts: [V0141.account], now: V0141.now, sessions: file.sessions, count: 3)
                    XCTAssertTrue(stack.start.isEmpty && stack.keep.isEmpty, a.name)
                    let queue = [QueuedRun(automationID: a.id, event: all[0]), QueuedRun(automationID: a.id, event: all[0], firstReview: V0141.now),
                                 QueuedRun(automationID: a.id, event: all[0], delay: .init(since: V0141.now.addingTimeInterval(-7200), rule: a.name, item: pr.ref))]
                    let plan = V0141.plan([], [pr], file, queue: queue)
                    XCTAssertFalse(plan.contains { $0.hasPrefix("auto") || $0.hasPrefix("offer") }, "\(a.name): \(plan)")
                }
            }
        }
        // I started a review there by hand, and then they push: nothing follows it by itself.
        var pr = V0141.item("PR_list", 90, roles: [])
        (pr.foundByList, pr.headOID) = (true, "ddd")
        for a in file.automations { file.runs.append(RunRecord(automationID: a.id, prID: pr.id, eventID: "manual:1", at: V0141.now.addingTimeInterval(-300), ok: true, detail: "")) }
        XCTAssertEqual(V0141.plan([V0141.event(pr, .newCommits), V0141.event(pr, .comment)], [pr], file), [])
    }

    /// The opt-in: a rule or Handle with Agent that applies to `watched` acts there like anywhere else, and only that one does.
    func testTheWatchedTarget() {
        var watched = V0141.item("PR_list", 90, roles: [])
        watched.foundByList = true
        var involved = watched
        involved.roles = [.commenter]
        XCTAssertEqual([watched.target, involved.target], [.watched, .involved])
        for mode in [RunMode.auto, .ask] {
            for kind in [EventKind.pullOpened, .comment, .merged, .newCommits, .ciFailed] {
                func plan(_ targets: Set<AutomationTarget>, _ pr: TrackedPR) -> [String] {
                    var file = AutomationFile(), a = Automation(name: "R", kinds: [kind], workingDirectory: "/tmp", createdAt: t0)
                    (a.appliesTo, a.mode) = (targets, mode)
                    file.automations = [a]
                    return V0141.plan([V0141.event(pr, kind)], [pr], file)
                }
                let started = [mode == .auto ? "auto R" : "offer R"]
                XCTAssertEqual(plan([.watched], watched), started, kind.rawValue)
                XCTAssertEqual(plan([.watched], involved), [], "not the ones that involve me")
                XCTAssertEqual(plan([.involved, .issues, .discussions], watched), [], "\(kind): every other target ticked is not enough")
                XCTAssertEqual(plan([.involved], involved), started)
            }
        }
        var a = Automation(name: "R", kinds: [.comment], workingDirectory: "/tmp", createdAt: t0)
        XCTAssertNil(a.refusal(on: watched), "by hand, a rule for pull requests runs on any")
        a.appliesTo = [.issues]
        XCTAssertEqual(a.refusal(on: watched), "R does not apply to pull requests you only watch")
        a.appliesTo = [.watched]
        XCTAssertEqual(a.refusal(on: involved), "R does not apply to pull requests that involve you")
        XCTAssertEqual(a.itemNoun, "pull request")
        // Handle with Agent: the default kinds have the opening, and it shows once the target is ticked.
        var handler = Automation.defaultHandler()
        XCTAssertNil(handler.handlerEvent(in: [V0141.event(watched, .pullOpened)], on: watched))
        handler.appliesTo.insert(.watched)
        XCTAssertEqual(handler.handlerEvent(in: [V0141.event(watched, .pullOpened)], on: watched)?.kind, .pullOpened)
    }

    /// Background triage can run on a discussion, so nothing but the target keeps an old broad triage rule from one: it is not even
    /// considered there (no "not started" line either), also when it ran on the issue of the same number.
    func testAnOldTriageRuleStaysOnIssues() throws {
        var file = try write()
        file.automations = file.automations.filter { $0.background == .triage }
        var rule = try XCTUnwrap(file.automations.first)
        XCTAssertTrue(rule.mode == .auto && rule.scope == .any && rule.repos.isEmpty && rule.kinds.count > 20)
        let d = discussion()
        for kind in EventKind.allCases {
            XCTAssertFalse(AutomationMatcher.matches(rule, pr: d, event: V0141.event(d, kind), me: me, sessions: file.sessions), kind.rawValue)
            XCTAssertEqual(V0141.plan([V0141.event(d, kind)], [d], file), [], kind.rawValue)
        }
        XCTAssertEqual(V0141.plan([V0141.event(issue(), .comment), V0141.event(d, .comment)], [issue(), d], file), ["auto Triage"])
        XCTAssertEqual(AutomationMatcher.applicable([rule], pr: d), [])
        XCTAssertNotNil(rule.refusal(on: d))
        rule.appliesTo.insert(.discussions)
        XCTAssertTrue(AutomationMatcher.matches(rule, pr: d, event: V0141.event(d, .comment), me: me), "ticked: the rule sees it")
    }

    /// "Runs per …", "Already ran 3 times on this …".
    func testItemNoun() {
        func noun(_ targets: Set<AutomationTarget>, _ kinds: Set<EventKind> = [.comment], triage: Bool = false, hook: PRRef? = nil) -> String {
            var a = Automation(name: "R", kinds: kinds, workingDirectory: "/tmp", createdAt: t0)
            (a.appliesTo, a.background, a.pr) = (targets, triage ? .triage : nil, hook)
            return a.itemNoun
        }
        let before = Automation.defaultTargets, all = Set(AutomationTarget.allCases)
        XCTAssertEqual([noun(before), noun(before, [.issueOpened]), noun(before, triage: true)], ["pull request", "issue", "issue"], "as before")
        XCTAssertEqual([noun(all), noun(all, [.issueOpened]), noun(all, triage: true)], ["pull request", "issue", "issue or discussion"])
        XCTAssertEqual([noun([.discussions]), noun([.discussions], triage: true), noun([.issues]), noun([.issues, .discussions])],
                       ["discussion", "discussion", "issue", "issue or discussion"])
        XCTAssertEqual([noun(before, hook: issue().ref), noun(before, hook: discussion().ref)], ["pull request", "discussion"])
    }

    /// The same file on pull requests and issues: exactly what the code before the targets did, event by event.
    /// One entry was changed since: a first review that started within 30 minutes is no missed run (`PR_first missed`).
    func testPullRequestsAndIssuesBehaveAsBefore() throws {
        let file = try write()
        let before = EventKind.allCases.filter { ![.discussionOpened, .answered, .pullOpened].contains($0) }
        let recorded = try JSONDecoder().decode([String: [String]].self, from: fixture("v0141-behaviour"))
        let now = V0141.behaviour(file, on: V0141.items(), kinds: before)
        XCTAssertGreaterThan(recorded.values.filter { !$0.isEmpty }.count, 200, "the recording is about something")
        XCTAssertEqual(Set(now.keys), Set(recorded.keys))
        for (key, expected) in recorded.sorted(by: { $0.key < $1.key }) { XCTAssertEqual(now[key], expected, key) }
    }

    /// The handler gains the new kind only when it still has the previous defaults, once; its prompts move on like older ones did.
    func testTheHandlerAndPromptsMigrate() throws {
        let previous = Automation.handlerKinds2.map(\.rawValue)
        func handler(_ kinds: [String]) throws -> AutomationFile {
            try write { json in
                var h = json["handler"] as! [String: Any]
                h["kinds"] = kinds
                json["handler"] = h
            }
        }
        let gained = try handler(previous)
        XCTAssertEqual(gained.handler.kinds, Automation.defaultHandlerKinds)
        XCTAssertEqual(gained.version, 4)
        XCTAssertNil(gained.handler.handlerEvent(in: EventKind.allCases.map { V0141.event(discussion(), $0) }, on: discussion()), "and still shows nothing there")
        XCTAssertEqual(try handler([]).handler.kinds, [], "every kind stays every kind")
        XCTAssertEqual(try handler(["comment"]).handler.kinds, [.comment])
        store.mutate { $0.handler.kinds = Automation.handlerKinds2 }
        XCTAssertEqual(store.load().handler.kinds, Automation.handlerKinds2, "a current file is not migrated again")
        XCTAssertEqual(gained.handler.prompt, Automation.defaultHandlerPrompt)
        XCTAssertTrue(gained.automations.allSatisfy { $0.prompt == Automation.defaultPrompt })
    }

    // MARK: The targets

    func testEachTargetMatchesItsItemsOnly() {
        let items = V0141.items() + [discussion()]
        func covered(_ targets: Set<AutomationTarget>) -> Set<String> {
            var file = AutomationFile()
            var a = Automation(name: "R", kinds: [.comment], workingDirectory: "/tmp", createdAt: t0)
            a.appliesTo = targets
            file.automations = [a]
            let offered = Set(items.filter { !V0141.plan([V0141.event($0, .comment)], [$0], file).isEmpty }.map(\.id))
            XCTAssertEqual(offered, Set(items.filter { !AutomationMatcher.applicable([a], pr: $0).isEmpty }.map(\.id)))
            a.kinds = []
            XCTAssertEqual(offered, Set(items.filter { a.handlerEvent(in: [V0141.event($0, .comment)], on: $0) != nil }.map(\.id)))
            XCTAssertEqual(offered, Set(items.filter { a.refusal(on: $0) == nil }.map(\.id)))
            return offered
        }
        let pulls = Set(items.filter(\.isPullRequest).map(\.id)), issues = Set(items.filter(\.isIssue).map(\.id))
        XCTAssertTrue(pulls.contains("PR_none"), "a pull request without a role of mine ran rules before, so it still does")
        XCTAssertEqual(covered([.involved]), pulls)
        XCTAssertEqual(covered([.issues]), issues)
        XCTAssertEqual(covered([.discussions]), ["D_43"])
        XCTAssertEqual(covered([]), [])
    }

    /// A value from a newer build is kept and written back; alone, the rule acts on nothing here.
    func testUnknownTargetsAreKept() throws {
        func targets(_ value: Any?) throws -> AutomationFile {
            try write { json in
                var all = json["automations"] as! [[String: Any]]
                all[0]["appliesTo"] = value
                json["automations"] = all
            }
        }
        let mixed = try targets(["issues", "newer"])
        XCTAssertEqual(mixed.automations[0].appliesTo, [.issues])
        XCTAssertEqual(try targets(["newer"]).automations[0].appliesTo, [])
        XCTAssertFalse(V0141.items().contains { mixed.automations[0].covers($0) && !$0.isIssue })
        store.mutate { $0.findSessions = true }
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: store.url!)) as? [String: Any])
        XCTAssertEqual((saved["automations"] as? [[String: Any]])?.first?["appliesTo"] as? [String], ["newer"])
        XCTAssertEqual(try targets("nonsense").automations[0].appliesTo, Automation.defaultTargets)
    }

    /// A first review is a pull request's: a rule the user points at discussions too must not read its run there as one.
    func testNoFirstReviewOnADiscussion() {
        var a = Automation(name: "R", kinds: [.reviewRequested, .comment], workingDirectory: "/tmp", createdAt: t0)
        a.appliesTo = [.discussions]
        let run = RunRecord(automationID: a.id, prID: "D_43", eventID: "e", at: V0141.now, ok: true, detail: "")
        XCTAssertNil(FirstReview.run(on: discussion(), automations: [a], runs: [run], now: V0141.now))
    }

    // MARK: Commands

    func testCommandLine() throws {
        func add(_ more: [String]) -> (output: String, error: String, status: Int32) { run(["rule", "add", "--name", "R", "--on", "comment"] + more) }
        let plain = add([])
        XCTAssertEqual(store.load().automations.last?.appliesTo, [.involved, .issues])
        XCTAssertFalse(plain.output.contains("only"), plain.output)
        let both = add(["--applies-to", "discussions, issues"])
        XCTAssertEqual(store.load().automations.last?.appliesTo, [.issues, .discussions])
        XCTAssertTrue(both.output.contains("comment on any, only issues,discussions →"), both.output)
        let id = String(store.load().automations.last!.id.uuidString.prefix(8))
        XCTAssertTrue(run(["rule", "show", id]).output.contains("\napplies to      issues,discussions\n"))
        XCTAssertTrue(run(["rule", "list"]).output.contains("  any issues,discussions  "))
        let json = try StateStore.decoder.decode(Automation.self, from: Data(run(["rule", "show", id, "--json"]).output.utf8))
        XCTAssertEqual(json.appliesTo, [.issues, .discussions])
        XCTAssertEqual(run(["rule", "edit", id, "--applies-to", "involved"]).status, 0)
        XCTAssertEqual(store.load().automations.last?.appliesTo, [.involved])
        for (value, words) in [("", "needs at least one"), (" , ", "needs at least one"), ("issues,wathced", "got wathced")] {
            let bad = run(["rule", "edit", id, "--applies-to", value])
            XCTAssertEqual(bad.status, 2)
            XCTAssertTrue(bad.error.contains(words), bad.error)
        }
        XCTAssertEqual(store.load().automations.last?.appliesTo, [.involved], "a refused edit changes nothing")
        let hook = run(["hook", "add", "--pr", "octo-org/widgets#1", "--on", "comment", "--prompt", "p", "--applies-to", "issues"])
        XCTAssertEqual(hook.status, 2)
        XCTAssertTrue(hook.error.contains("--applies-to is for rules only"), hook.error)
        XCTAssertEqual(run(["handler", "set", "--applies-to", "issues,discussions"]).status, 0)
        XCTAssertEqual(store.load().handler.appliesTo, [.issues, .discussions])
        XCTAssertTrue(run(["handler", "show"]).output.contains("\napplies to      issues,discussions\n"))
        // A kind that only a discussion has, on a rule that never sees one: said at once.
        XCTAssertTrue(run(["rule", "add", "--name", "D", "--on", "discussionOpened"]).error.contains("--applies-to discussions"))
        XCTAssertEqual(run(["rule", "add", "--name", "D", "--on", "discussionOpened", "--applies-to", "discussions"]).error, "")
        XCTAssertTrue(run(["rule", "add", "--name", "P", "--on", "pullOpened"]).error.contains("--applies-to watched"))
        XCTAssertEqual(run(["rule", "add", "--name", "P", "--on", "pullOpened", "--applies-to", "watched"]).error, "")
        XCTAssertEqual(store.load().automations.last?.appliesTo, [.watched])
    }

    /// `run`, `handler run --dry-run`, `session resume` and `background run` on a discussion.
    func testRunsByHand() throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("work"), withIntermediateDirectories: true)
        let d = discussion(), state = tracked([d, issue()]), page = d.url.absoluteString, env = ["HOME": dir.path, "PWD": dir.path]
        store.mutate { file in
            var a = Automation(name: "Everything", kinds: [.comment], workingDirectory: "/tmp", createdAt: t0)
            a.agent = .codex
            file.automations = [a]
            file.handler.enabled = true
            file.handler.agent = .codex
        }
        let id = store.load().automations[0].id.uuidString
        func error(_ body: () throws -> RunRequest) -> String { do { _ = try body(); return "" } catch { return AutomationCLI.outcome(error, group: "run").error } }
        func rule() -> String { error { try AutomationCLI.prepareRun([id, "--pr", page], store: store, state: state, env: env, now: V0141.now) } }
        func dry() -> String { error { try AutomationCLI.prepareHandlerDryRun(["--pr", page, "--dry-run"], store: store, state: state, env: env, now: V0141.now) } }
        func resume() -> String { error { try AutomationCLI.prepareHandlerRun(["--pr", page], store: store, state: state, env: env, now: V0141.now) } }
        func link(_ source: String) {
            store.mutate { $0.setLink(SessionLink(pr: d.ref, agent: .codex, sessionID: "thread", cwd: "/tmp", setAt: t0, source: source, by: "")) }
        }
        XCTAssertTrue(rule().contains("Everything does not apply to discussions"), rule())
        XCTAssertTrue(dry().contains("Handle with Agent does not apply to discussions"), dry())
        XCTAssertTrue(resume().contains("No session linked to octo-org/widgets discussion #43"), resume())
        link("app")
        XCTAssertTrue(resume().contains("does not apply to discussions"), resume())
        for source in ["cli", "found"] {
            link(source)
            XCTAssertEqual(resume(), "", "linked on purpose (\(source)): may be resumed")
        }
        store.mutate { $0.handler.appliesTo.insert(.discussions); $0.automations[0].appliesTo.insert(.discussions) }
        link("app")
        XCTAssertEqual([rule(), dry(), resume()], ["", "", ""])
        store.mutate { $0.handler.agent = .claude }  // background runs need it
        let background = run(["background", "run", "summarize", "--pr", page, "--dry-run"], state: [d, issue()])
        XCTAssertEqual(background.status, 1)
        XCTAssertTrue(background.error.contains("is for pull requests"), background.error)
    }

    // MARK: Discussion 43 and issue 43

    func testTheSameNumberNeverCrosses() async throws {
        let d = discussion(), i = issue(), page = d.url.absoluteString, short = "octo-org/widgets#43"
        XCTAssertEqual([d.repo, "\(d.number)"], [i.repo, "\(i.number)"])
        // Links.
        for (ref, session) in [(page, "for-discussion"), (short, "for-issue")] {
            XCTAssertEqual(run(["session", "set", "--pr", ref, "--session", session, "--agent", "codex", "--cwd", dir.path]).status, 0)
        }
        XCTAssertEqual(store.load().link(for: d.ref)?.sessionID, "for-discussion")
        XCTAssertEqual(store.load().link(for: i.ref)?.sessionID, "for-issue")
        XCTAssertTrue(run(["session", "show", "--pr", page]).output.contains("for-discussion"))
        XCTAssertTrue(run(["session", "show", "--pr", i.url.absoluteString]).output.contains("for-issue"))
        XCTAssertTrue(run(["session", "list"]).output.contains("octo-org/widgets discussion #43"))
        // A linked-session rule, on both, reads its own item's link.
        var linked = Automation(name: "L", kinds: [.comment], workingDirectory: "/tmp", createdAt: t0)
        (linked.sessionID, linked.appliesTo) = (Automation.linkedSession, [.issues, .discussions])
        for (item, session) in [(d, "for-discussion"), (i, "for-issue")] {
            XCTAssertEqual(try store.load().resolved(linked, item: item.ref, env: ["HOME": dir.path]).automation.sessionID, session)
            let other = store.load().sessions.filter { $0.sessionID != session }
            XCTAssertFalse(AutomationMatcher.fits(linked, item, sessions: other), "the other one's link is no link")
        }
        // Cleanup: each closes alone.
        for (item, session) in [(d, "for-discussion"), (i, "for-issue")] {
            var closed = item, open = item.isDiscussion ? i : d
            (closed.state, closed.closedAt, open.state) = (.closed, t0.addingTimeInterval(-90 * 86_400), .open)
            let result = await SessionCleanup.run(store: store, state: tracked([closed, open]), readers: [], days: 14, now: t0, dryRun: true,
                                                  transport: FakeTransport { _ in (500, [:], Data()) })
            XCTAssertEqual(result.removed.map(\.link.sessionID), [session])
            XCTAssertEqual(SessionCleanup.entries(result, at: t0).map(\.ref), [item.ref], "its Activity line is about the same item")
        }
        // Hooks.
        func hook(_ ref: String) throws -> Automation {
            XCTAssertEqual(run(["hook", "add", "--pr", ref, "--on", "comment", "--prompt", "p"]).status, 0)
            return try XCTUnwrap(store.load().automations.last)
        }
        let hooks = (discussion: try hook(page), issue: try hook(short))
        XCTAssertEqual(hooks.discussion.name, "octo-org/widgets discussion #43 hook")
        for (item, own, other) in [(d, hooks.discussion, hooks.issue), (i, hooks.issue, hooks.discussion)] {
            XCTAssertEqual(AutomationMatcher.applicable(store.load().automations, pr: item).map(\.id), [own.id], "a hook needs no target, and only its item")
            XCTAssertEqual(V0141.plan([V0141.event(item, .comment)], [item], store.load()), ["offer \(own.name)"])
            XCTAssertThrowsError(try AutomationCLI.prepareRun([other.id.uuidString, "--pr", item.ref.text], store: store, state: tracked([d, i]), env: [:], now: V0141.now))
        }
        XCTAssertEqual(run(["hook", "list", "--pr", page]).output.split(separator: "\n").count, 1)
        XCTAssertTrue(run(["hook", "rm", "--pr", page, "--all"]).output.hasPrefix("Removed 1 hook on octo-org/widgets discussion #43"))
        XCTAssertEqual(store.load().automations.map(\.id), [hooks.issue.id])
        // Mute requests.
        for (ref, item) in [(page, d), (short, i)] {
            XCTAssertEqual(run(["pr", "mute", ref], state: [d, i]).status, 0)
            let request = try XCTUnwrap(StateRequest.pending(in: dir.appendingPathComponent("requests")).last?.request)
            XCTAssertEqual(request.ids(in: tracked([d, i])), [item.id])
        }
        // Deliveries: which one waits, and what its session is told.
        func delivery(_ item: TrackedPR) -> PendingDelivery {
            PendingDelivery(ruleID: Automation.handlerID, ruleName: "Rule", prID: item.id, url: item.url.absoluteString, repo: item.repo, number: item.number, eventID: "e",
                            label: "Comment added", actor: "alice", head: "", conversation: "c", agent: .codex, cwd: "/tmp", prompt: "", createdAt: t0)
        }
        store.mutate { $0.deliveries = [delivery(d), delivery(i)] }
        XCTAssertEqual(try LiveCLI.waiting(["--pr", page], store: store).prID, d.id)
        XCTAssertEqual(try LiveCLI.waiting(["--pr", short], store: store).prID, i.id)
        XCTAssertNotEqual(delivery(d).id, delivery(i).id)
        let desk = DeliveryDesk(store: store, env: ["HOME": dir.path, "PULLPING_LIVE_DIR": dir.appendingPathComponent("live").path])
        XCTAssertEqual(desk.facts(delivery(d), in: store.load(), launchError: nil, now: t0).link?.sessionID, "for-discussion")
        XCTAssertEqual(desk.facts(delivery(i), in: store.load(), launchError: nil, now: t0).link?.sessionID, "for-issue")
        // The activity log.
        let log = dir.appendingPathComponent("activity.jsonl")
        ActivityLog.write([d, i].map { ActivityEntry(event: V0141.event($0, .comment), pr: $0, account: me, panel: .banner, quiet: nil, phone: false, updates: .everything, at: t0) }, appendingTo: log)
        for (ref, words, other) in [(page, "octo-org/widgets discussion #43", "octo-org/widgets #43"), (short, "octo-org/widgets #43", "discussion")] {
            let lines = run(["activity", "--pr", ref], env: ["PULLPING_ACTIVITY": log.path]).output
            XCTAssertEqual(lines.split(separator: "\n").count, 1)
            XCTAssertTrue(lines.contains(words) && !lines.contains(other), lines)
        }
    }

    /// `octo-org/widgets#43` in a transcript is the issue: not a session of the discussion.
    func testFindingSessionsNeverCrosses() throws {
        let projects = dir.appendingPathComponent(".claude/projects/p")
        try FileManager.default.createDirectory(at: projects, withIntermediateDirectories: true)
        for (id, text) in [("on-issue", "octo-org/widgets#43"), ("on-discussion", "https://github.com/octo-org/widgets/discussions/43")] {
            let file = projects.appendingPathComponent("\(id).jsonl")
            try Data(#"{"type":"user","cwd":"/tmp","sessionId":"x","message":{"content":"\#(text)"}}"#.utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: t0.addingTimeInterval(id == "on-issue" ? -60 : -120)], ofItemAtPath: file.path)
        }
        func find(_ item: TrackedPR) -> [String] {
            SessionFinder.find(url: item.url, repo: item.repo, number: 43, headRef: nil, env: ["HOME": dir.path], exclude: nil, now: t0).candidates.map(\.sessionID)
        }
        XCTAssertEqual(find(discussion()), ["on-discussion"])
        XCTAssertEqual(find(issue()), ["on-issue"])
    }

    // MARK: Words

    func testAddresses() {
        for (page, isDiscussion) in [("https://github.com/octo-org/widgets/discussions/43", true), ("https://github.com/octo-org/widgets/discussions/43#discussioncomment-1", true),
                                     ("https://github.com/orgs/octo-org/discussions/43", true),  // an organization's
                                     ("https://github.com/octo-org/widgets/issues/43", false), ("https://github.com/octo-org/discussions/issues/43", false), ("", false)] {
            XCTAssertEqual(PRRef(repo: "octo-org/widgets", number: 43, page: page).discussion == true, isDiscussion, page)
        }
        XCTAssertNil(AutomationCLI.parseRef("https://github.com/orgs/octo-org/discussions/43"), "names no repository")
        for ref in [discussion().ref, issue().ref] { XCTAssertEqual(AutomationCLI.parseRef(ref.text), ref, "what is printed to be passed back reads back") }
    }

    func testLinesSayTheKind() {
        func line(_ page: String) -> String {
            Delivery.line(rule: "R", label: "Comment added", actor: "bob", url: "https://github.com/octo-org/widgets/\(page)", repo: "octo-org/widgets", number: 43, head: "", id: "pp-1")
        }
        XCTAssertTrue(line("pull/43").hasPrefix("PullPing (R): Comment added by @bob on https://github.com/octo-org/widgets/pull/43 (octo-org/widgets #43). Run"), line("pull/43"))
        XCTAssertTrue(line("issues/43").hasPrefix("PullPing (R): Comment added by @bob on issue https://github.com/octo-org/widgets/issues/43 ("))
        XCTAssertTrue(line("discussions/43").hasPrefix("PullPing (R): Comment added by @bob on discussion https://github.com/octo-org/widgets/discussions/43 ("))
        XCTAssertTrue(Delivery.headsUp(label: "Comment added", actor: "bob", url: discussion().url.absoluteString, head: "").contains(" on discussion https://"))
        func title(_ item: TrackedPR) -> String {
            let r = PendingDelivery(ruleID: Automation.handlerID, ruleName: "R", prID: item.id, url: item.url.absoluteString, repo: item.repo, number: item.number, eventID: "e",
                                    label: "Comment added", actor: "bob", head: "", conversation: "c", agent: .codex, cwd: "/tmp", prompt: "", createdAt: t0)
            return Delivery.text(.gaveUp, for: r, canShow: false, home: "/").title
        }
        XCTAssertEqual(title(discussion()), "octo-org/widgets discussion #43: Comment added by @bob")
        XCTAssertEqual(title(issue()), "octo-org/widgets issue #43: Comment added by @bob")
        XCTAssertEqual(title(V0141.items()[0]), "octo-org/widgets #12: Comment added by @bob")
    }

    func testPrompts() throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("work"), withIntermediateDirectories: true)
        func text(_ prompt: String, _ item: TrackedPR, session: String? = nil) throws -> String {
            var a = Automation(name: "R", kinds: [.comment], prompt: prompt, workingDirectory: "/tmp", createdAt: t0)
            a.sessionID = session
            return try LaunchPlanner.plan(a, pr: item, event: V0141.event(item, .comment), account: me, runID: "R", runsDir: dir, home: dir.path).promptText
        }
        XCTAssertEqual(try [V0141.items()[0], issue(), discussion()].map { try text("a {item} {is_issue}", $0) }, ["a pull request false", "a issue true", "a discussion false"])
        for prompt in [Automation.defaultPrompt, Automation.defaultHandlerPrompt] {
            let there = try text(prompt, discussion(), session: "thread")
            XCTAssertFalse(there.contains("this pull request") || there.contains("{item}"), there)
            XCTAssertTrue(there.contains("for a discussion, `gh api graphql`") && there.contains(discussion().url.absoluteString))
            XCTAssertTrue(try text(prompt, V0141.items()[0]).contains("If you have no earlier context on this pull request, run"))
        }
        XCTAssertEqual(try text("{resume_note}", V0141.items()[0], session: "thread").trimmingCharacters(in: .newlines),
                       "This is the session that worked on this pull request before; start from what changed since your last turn.")
    }

    /// A discussion I only watch rings the phone only for what also alerts on the Mac; my own and all other items as ever.
    func testPhone() {
        var settings = AppSettings()
        settings.ntfyTopic = "t"
        settings.phoneOthers = Set(EventKind.allCases)
        settings.phoneMine = [.comment]
        func rings(_ kind: EventKind, _ item: TrackedPR) -> Bool { settings.pushesToPhone(V0141.event(item, kind), pr: item, now: V0141.now) }
        XCTAssertTrue(rings(.discussionOpened, discussion()))
        XCTAssertFalse(rings(.comment, discussion()))
        XCTAssertFalse(rings(.closed, discussion()))
        settings.updateKinds = []
        XCTAssertFalse(rings(.discussionOpened, discussion()), "off in the Updates list: off on the phone too")
        XCTAssertTrue(rings(.comment, discussion(roles: [.commenter])))
        XCTAssertTrue(rings(.comment, discussion(roles: [.author])))
        XCTAssertTrue(rings(.labeled, V0141.items().first { $0.id == "I_watched" }!), "issues and pull requests: every ticked kind, as before")
        XCTAssertTrue(rings(.newCommits, V0141.items().first { $0.id == "PR_none" }!))
    }
}

/// The items and the question asked about each event, the same on both sides of the change (see `AppliesToTests`).
// V0141-BEGIN
enum V0141 {
    static let account = Account(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!, login: "dana")
    static let now = Date(timeIntervalSince1970: 1_800_007_200)

    static func item(_ id: String, _ number: Int, roles: Set<Role>) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: now.addingTimeInterval(-7200))
        (pr.repo, pr.number, pr.roles, pr.authorLogin) = ("octo-org/widgets", number, roles, roles.contains(.author) ? "dana" : "alice")
        pr.url = URL(string: "https://github.com/octo-org/widgets/pull/\(number)")!
        return pr
    }

    static func items() -> [TrackedPR] {
        var pulls = [item("PR_mine", 12, roles: [.author]), item("PR_review", 13, roles: [.reviewRequested]), item("PR_none", 14, roles: []),
                     item("PR_first", 15, roles: [.reviewRequested]), item("PR_reviewed", 16, roles: [.reviewer])]
        for i in pulls.indices { pulls[i].headOID = "ccc" }
        pulls[4].myReview = MyReview(state: "CHANGES_REQUESTED", commitOID: "bbb", submittedAt: now.addingTimeInterval(-3600))
        var issues = [item("I_43", 43, roles: [.author]), item("I_watched", 44, roles: [])]
        for i in issues.indices {
            issues[i].isIssue = true
            issues[i].url = URL(string: "https://github.com/octo-org/widgets/issues/\(issues[i].number)")!
        }
        issues[1].watched = true
        return pulls + issues
    }

    static func event(_ pr: TrackedPR, _ kind: EventKind, own: Bool = false) -> PREvent {
        PREvent(id: "\(pr.id)-\(kind.rawValue)", prID: pr.id, kind: kind, actor: own ? "dana" : "bob", at: now.addingTimeInterval(-60), summary: "", url: nil, isOwn: own)
    }

    /// What one check does with `events`, a line per result.
    static func plan(_ events: [PREvent], _ prs: [TrackedPR], _ file: AutomationFile, queue: [QueuedRun] = []) -> [String] {
        let p = AutomationMatcher.plan(events: events, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: file.automations, runs: file.runs,
                                       settingsEnabled: true, paused: false, accounts: [account], now: now, sessions: file.sessions, background: true, queue: queue)
        func name(_ id: UUID) -> String { file.automations.first { $0.id == id }?.name ?? "?" }
        var lines = p.auto.map { "auto \($0.automation.name)" } + p.offers.map { "offer \($0.automation.name)" }
        lines += p.queued.map { "queued \(name($0.automationID))" } + p.limited.map { "limited \($0.automation.name)" }
        lines += p.skipped.map { "skipped \($0.0.automation.name): \($0.1)" } + p.failed.map { "failed \($0.automation.name)" }
        lines += p.headsUp.map { "heads-up \($0.automation.name)" }
        return lines
    }

    /// Every kind of event on every item, one at a time: the check's results, the Run Automation menu, the handler's button, a missed run.
    static func behaviour(_ file: AutomationFile, on items: [TrackedPR], kinds: [EventKind]) -> [String: [String]] {
        var result: [String: [String]] = [:]
        for pr in items {
            for kind in kinds {
                result["\(pr.id) \(kind.rawValue)"] = plan([event(pr, kind)], [pr], file)
                    + (file.handler.handlerEvent(in: [event(pr, kind)], on: pr) == nil ? [] : ["button"])
                result["\(pr.id) \(kind.rawValue) by me"] = plan([event(pr, kind, own: true)], [pr], file)
            }
            result["\(pr.id) menu"] = AutomationMatcher.applicable(file.automations, pr: pr, sessions: file.sessions).map(\.name)
            var heads: [String: SeenHead]? = [pr.id: SeenHead(oid: pr.headOID, since: now.addingTimeInterval(-7200), done: false)]
            result["\(pr.id) missed"] = CatchUp.missed(heads: &heads, prs: [pr.id: pr], automations: file.automations, runs: file.runs, busy: [], events: [],
                                                       accounts: [account], sessions: file.sessions, now: now).map { "missed \($0.event.kind.rawValue)" }
        }
        return result
    }
}
// V0141-END
