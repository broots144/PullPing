import XCTest
@testable import PullPingCore

/// A push to a stack of pull requests: one run, not one per pull request.
final class StacksTests: XCTestCase {
    let account = Account(id: UUID(), login: me)
    var after = Automation(name: "After my review", kinds: [.newCommits, .reviewRequested], workingDirectory: "/tmp", createdAt: t0)
    var approved = Automation(name: "After my approval", kinds: [.newCommits], workingDirectory: "/tmp", createdAt: t0)

    override func setUp() {
        (after.mode, after.sessionID, after.myReview) = (.auto, Automation.linkedSession, .notApproved)
        (approved.mode, approved.sessionID, approved.myReview) = (.auto, Automation.linkedSession, .approved)
        (after.maxRunsPerPR, approved.maxRunsPerPR) = (10, 10)
    }

    /// `count` pull requests of one author, each based on the one below; the lower half approved, the upper half commented.
    func stack(_ count: Int, prefix: String = "s", first: Int = 100, chained: Bool = true) -> [TrackedPR] {
        (1...count).map { i in
            var pr = TrackedPR(id: "\(prefix)\(i)", accountID: account.id, firstTrackedAt: t0)
            (pr.repo, pr.number, pr.authorLogin, pr.roles) = ("octo-org/widgets", first + i, "alice", [.reviewer])
            (pr.headRef, pr.baseRef, pr.defaultBranch) = ("\(prefix)-\(i)", i == 1 || !chained ? "main" : "\(prefix)-\(i - 1)", "main")
            pr.myReview = MyReview(state: i <= count / 2 ? "APPROVED" : "COMMENTED", commitOID: "a", submittedAt: t0)
            return pr
        }
    }

    func byID(_ prs: [TrackedPR]) -> [String: TrackedPR] { Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }) }
    func links(_ prs: [TrackedPR], _ session: String = "old") -> [SessionLink] {
        prs.map { SessionLink(pr: PRRef(repo: $0.repo, number: $0.number), agent: .claude, sessionID: session, cwd: "/tmp", setAt: t0, source: "test", by: "") }
    }
    func push(_ prs: [TrackedPR], at: Date) -> [PREvent] {
        prs.map { PREvent(id: "head:\($0.id):\(at.timeIntervalSince1970)", prID: $0.id, kind: .newCommits, actor: "alice", at: at, summary: "", url: nil, isOwn: false) }
    }

    /// One poll: plan, then hold the stack's runs as the app does.
    func poll(_ events: [PREvent], _ prs: [TrackedPR], held: [WaitingRun], runs: [RunRecord], sessions: [SessionLink], at now: Date)
        -> (direct: [AutomationMatcher.Match], held: [WaitingRun]) {
        let stacked = Set(Stacks.keys(byID(prs)).keys)
        let plan = AutomationMatcher.plan(events: events, prs: byID(prs), automations: [after, approved], runs: runs, settingsEnabled: true,
                                          paused: false, accounts: [account], now: now, sessions: sessions, budget: 3, stacked: stacked)
        XCTAssertTrue(plan.queued.isEmpty || stacked.isEmpty, "a stack takes nothing from the per-poll budget")
        var held = held
        for m in plan.auto where stacked.contains(m.pr.id) {
            held = Stacks.adding(WaitingRun(automationID: m.automation.id, event: m.event, sessionID: "", since: now), to: held)
        }
        return (plan.auto.filter { !stacked.contains($0.pr.id) }, held)
    }

    func release(_ held: [WaitingRun], _ prs: [TrackedPR], runs: [RunRecord] = [], sessions: [SessionLink], at now: Date,
                 state: SessionState = .closed, count: Int = 3) -> (start: [AutomationMatcher.Match], keep: [WaitingRun], dropped: [(WaitingRun, String)]) {
        Stacks.release(held: held, state: { _ in state }, prs: byID(prs), automations: [after, approved], runs: runs, settingsEnabled: true,
                       paused: false, accounts: [account], now: now, sessions: sessions, count: count)
    }

    func records(_ match: AutomationMatcher.Match, at: Date) -> [RunRecord] {
        ([match] + match.also).map { RunRecord(automationID: $0.automation.id, prID: $0.pr.id, eventID: $0.event.id, at: at, ok: true, detail: "") }
    }

    func testBranchesMakeAStackAndTheDefaultBranchDoesNot() {
        XCTAssertEqual(Set(Stacks.keys(byID(stack(3))).values).count, 1)
        XCTAssertTrue(Stacks.keys(byID(stack(3, chained: false))).isEmpty, "same author and repository alone")
        var other = stack(2)
        other[1].authorLogin = "bob"
        XCTAssertTrue(Stacks.keys(byID(other)).isEmpty)
        var release = stack(1)[0]
        (release.headRef, release.baseRef, release.defaultBranch) = ("main", "stable", "main")
        XCTAssertTrue(Stacks.keys(byID(stack(3, chained: false) + [TrackedPR(copying: release, id: "r")])).isEmpty, "a release pull request from main")
    }

    func testATwelvePullRequestStackGivesOneRunBottomFirst() {
        let prs = stack(12), sessions = links(prs)
        let polled = poll(push(prs, at: t0), prs, held: [], runs: [], sessions: sessions, at: t0.addingTimeInterval(30))
        XCTAssertTrue(polled.direct.isEmpty)
        XCTAssertEqual(polled.held.count, 12)
        XCTAssertTrue(release(polled.held, prs, sessions: sessions, at: t0.addingTimeInterval(179)).start.isEmpty, "not quiet yet")
        let result = release(polled.held, prs, sessions: sessions, at: t0.addingTimeInterval(180))
        XCTAssertEqual(result.start.count, 1)
        XCTAssertEqual(([result.start[0]] + result.start[0].also).map(\.pr.number), Array(101...112))
        XCTAssertEqual(result.start[0].automation.id, approved.id, "the rule of the lowest one")
        XCTAssertTrue(result.keep.isEmpty && result.dropped.isEmpty)
    }

    func testTwoStacksGiveTwoRunsAndUnrelatedPullRequestsStayOnTheirOwn() {
        let prs = stack(3) + stack(3, prefix: "t", first: 200) + stack(2, prefix: "u", first: 300, chained: false)
        let polled = poll(push(prs, at: t0), prs, held: [], runs: [], sessions: links(prs), at: t0.addingTimeInterval(30))
        XCTAssertEqual(Set(polled.direct.map(\.pr.id)), ["u1", "u2"])
        let apart = links(Array(prs.prefix(3)), "one") + links(Array(prs[3..<6]), "two")
        XCTAssertEqual(release(polled.held, prs, sessions: apart, at: t0.addingTimeInterval(200)).start.map { $0.also.count + 1 }, [3, 3])
        let shared = release(polled.held, prs, sessions: links(prs), at: t0.addingTimeInterval(200))
        XCTAssertEqual(shared.start.count, 1, "one run per session")
        XCTAssertEqual(shared.keep.map(\.why), ["turn", "turn", "turn"])
    }

    func testASecondPushInTheWindowUpdatesTheGroupAndItSurvivesARestart() throws {
        let prs = stack(4), sessions = links(prs)
        var held = poll(push(prs, at: t0), prs, held: [], runs: [], sessions: sessions, at: t0.addingTimeInterval(10)).held
        held = poll(push(prs, at: t0.addingTimeInterval(120)), prs, held: held, runs: [], sessions: sessions, at: t0.addingTimeInterval(130)).held
        XCTAssertEqual(held.count, 4)
        var file = AutomationFile()
        file.stackRuns = held
        held = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file)).stackRuns
        XCTAssertEqual(held.map(\.since), Array(repeating: t0.addingTimeInterval(10), count: 4), "the limit counts from the first push")
        XCTAssertTrue(release(held, prs, sessions: sessions, at: t0.addingTimeInterval(240)).start.isEmpty, "quiet counts from the last push")
        let result = release(held, prs, sessions: sessions, at: t0.addingTimeInterval(300))
        XCTAssertEqual(result.start.count, 1)
        XCTAssertEqual(result.start[0].also.count, 3)
    }

    func testAStackThatNeverGoesQuietRunsAtTheLimit() {
        let prs = stack(3), sessions = links(prs)
        var held: [WaitingRun] = [], started: TimeInterval?
        for minute in stride(from: 0.0, through: 20, by: 2) where started == nil {
            let now = t0.addingTimeInterval(minute * 60)
            held = poll(push(prs, at: now), prs, held: held, runs: [], sessions: sessions, at: now).held
            if !release(held, prs, sessions: sessions, at: now.addingTimeInterval(60)).start.isEmpty { started = minute * 60 + 60 }
        }
        XCTAssertEqual(started, Stacks.limit)
    }

    /// Six pushes to one stack, spaced as on a busy night, one of them 4 minutes after another: six runs, none lost.
    func testARealNightOfPushesGivesOneRunEach() {
        let prs = stack(12), sessions = links(prs)
        var held: [WaitingRun] = [], runs: [RunRecord] = [], starts = 0
        let pushes: [TimeInterval] = [0, 15, 19, 42, 94, 148].map { $0 * 60 }
        var next = 0
        for minute in 0..<200 {
            let now = t0.addingTimeInterval(Double(minute) * 60)
            if next < pushes.count, pushes[next] <= Double(minute) * 60 {
                held = poll(push(prs, at: t0.addingTimeInterval(pushes[next])), prs, held: held, runs: runs, sessions: sessions, at: now).held
                next += 1
            }
            let result = release(held, prs, runs: runs, sessions: sessions, at: now)
            held = result.keep
            for match in result.start { starts += 1; runs += records(match, at: now); XCTAssertEqual(match.also.count, 11) }
        }
        XCTAssertEqual(starts, 6)
        XCTAssertTrue(held.isEmpty)
    }

    /// A run the cooldown holds, whose pull request then gets another one on top: only the stack's run happens.
    func testAHeldRunJoinsTheStackItsPullRequestBecamePartOf() {
        let prs = stack(2), sessions = links(prs)
        let ran = RunRecord(automationID: approved.id, prID: "s1", eventID: "old", at: t0, ok: true, detail: "")
        func plan(_ events: [PREvent], _ prs: [TrackedPR], queue: [QueuedRun], at now: Date) -> (auto: [AutomationMatcher.Match], queued: [QueuedRun]) {
            let result = AutomationMatcher.plan(events: events, prs: byID(prs), automations: [after, approved], runs: [ran], settingsEnabled: true, paused: false,
                                                accounts: [account], now: now, sessions: sessions, queue: queue, stacked: Set(Stacks.keys(byID(prs)).keys))
            return (result.auto, result.queued)
        }
        let alone = plan(push([prs[0]], at: t0.addingTimeInterval(300)), [prs[0]], queue: [], at: t0.addingTimeInterval(300))
        XCTAssertTrue(alone.auto.isEmpty)
        XCTAssertEqual(alone.queued.map(\.event.prID), ["s1"])
        let joined = plan(push([prs[1]], at: t0.addingTimeInterval(400)), prs, queue: alone.queued, at: t0.addingTimeInterval(400))
        XCTAssertTrue(joined.queued.isEmpty)
        XCTAssertEqual(Set(joined.auto.map(\.pr.id)), ["s1", "s2"], "both go to the stack's queue (`Store.handle`)")
        let held = joined.auto.map { WaitingRun(automationID: $0.automation.id, event: $0.event, sessionID: "", since: t0.addingTimeInterval(400)) }
        XCTAssertTrue(release(held, prs, runs: [ran], sessions: sessions, at: t0.addingTimeInterval(590)).start.isEmpty, "the cooldown counts there too")
        XCTAssertEqual(release(held, prs, runs: [ran], sessions: sessions, at: t0.addingTimeInterval(601)).start.map(\.also.count), [1])
    }

    func testABusySessionHoldsTheStackAndAnIdleOneIsHandedOff() {
        let prs = stack(3), sessions = links(prs)
        let held = poll(push(prs, at: t0), prs, held: [], runs: [], sessions: sessions, at: t0).held
        let later = t0.addingTimeInterval(400)
        let busy = release(held, prs, sessions: sessions, at: later, state: .busy(.working))
        XCTAssertTrue(busy.start.isEmpty)
        XCTAssertEqual(busy.keep.map(\.why), ["working", "working", "working"])
        XCTAssertEqual(release(held, prs, sessions: sessions, at: later, state: .open(Peer(name: "n"))).start.first?.handOff, Peer(name: "n"))
    }

    func testTheSessionWithMostOfTheStackGetsTheRun() {
        let prs = stack(5)
        let sessions = links(Array(prs.prefix(2)), "low") + links(Array(prs.suffix(3)), "most")
        let held = poll(push(prs, at: t0), prs, held: [], runs: [], sessions: sessions, at: t0).held
        var asked: [String] = []
        let result = Stacks.release(held: held, state: { asked.append($0); return .closed }, prs: byID(prs), automations: [after, approved], runs: [],
                                    settingsEnabled: true, paused: false, accounts: [account], now: t0.addingTimeInterval(400), sessions: sessions, count: 3)
        XCTAssertEqual(asked, ["most"])
        XCTAssertEqual(result.start.first?.pr.number, 103)
    }
}

private extension TrackedPR {
    init(copying pr: TrackedPR, id: String) {
        self.init(id: id, accountID: pr.accountID, firstTrackedAt: pr.firstTrackedAt)
        (repo, number, authorLogin, headRef, baseRef, defaultBranch) = (pr.repo, pr.number + 500, pr.authorLogin, pr.headRef, pr.baseRef, pr.defaultBranch)
    }
}
