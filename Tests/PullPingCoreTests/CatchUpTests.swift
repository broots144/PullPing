import XCTest
@testable import PullPingCore

/// Runs a rule missed: found by the pull request's state, once per commit.
final class CatchUpTests: XCTestCase {
    let account = Account(id: UUID(), login: me)
    var first = Automation(name: "First review", kinds: [.reviewRequested], workingDirectory: "/tmp", createdAt: t0)
    var after = Automation(name: "After my review", kinds: [.newCommits], workingDirectory: "/tmp", createdAt: t0)

    override func setUp() {
        (first.mode, first.myReview, first.scope) = (.auto, .notReviewed, .others)
        (after.mode, after.myReview, after.sessionID) = (.auto, .notApproved, Automation.linkedSession)
    }

    func minutes(_ n: Double) -> Date { t0.addingTimeInterval(n * 60) }

    func pr(_ head: String, id: String = "PR_1", reviewed: String? = nil, _ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: t0)
        (pr.repo, pr.number, pr.authorLogin, pr.headOID) = ("octo-org/widgets", 12, "alice", head)
        pr.roles = reviewed == nil ? [.reviewRequested] : [.reviewer]
        pr.myReview = reviewed.map { MyReview(state: "COMMENTED", commitOID: $0, submittedAt: t0) }
        change(&pr)
        return pr
    }

    /// `heads` after a first check at `t0` that saw commit "a1" everywhere.
    func baseline(_ ids: String...) -> [String: SeenHead]? { Dictionary(uniqueKeysWithValues: ids.map { ($0, SeenHead(oid: "a1", since: t0, done: true)) }) }

    func missed(_ heads: inout [String: SeenHead]?, _ prs: [TrackedPR], at now: Date, runs: [RunRecord] = [], busy: Set<String> = [], events: [PREvent] = [],
                rules: [Automation]? = nil) -> [QueuedRun] {
        CatchUp.missed(heads: &heads, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: rules ?? [first, after], runs: runs, busy: busy,
                       events: events, accounts: [account], sessions: [], now: now)
    }

    func testTheFirstCheckOfThisVersionStartsNothing() {
        var heads: [String: SeenHead]?
        let old = (1...20).map { pr("a1", id: "PR_\($0)") }
        XCTAssertTrue(missed(&heads, old, at: t0).isEmpty)
        XCTAssertTrue(missed(&heads, old, at: minutes(600)).isEmpty, "nor later")
        XCTAssertEqual(heads?.values.filter(\.done).count, 20)
    }

    func testAMissedPushIsCaughtUpOncePerCommit() throws {
        for (what, reviewed, rule) in [("a first review", nil, first), ("a re-review", "a1", after)] as [(String, String?, Automation)] {
            var heads = baseline("PR_1")
            XCTAssertTrue(missed(&heads, [pr("b2", reviewed: reviewed)], at: minutes(1)).isEmpty, what)
            XCTAssertTrue(missed(&heads, [pr("b2", reviewed: reviewed)], at: minutes(30)).isEmpty, "\(what): 29 minutes")
            heads = try JSONDecoder().decode([String: SeenHead]?.self, from: JSONEncoder().encode(heads))  // a restart
            let run = missed(&heads, [pr("b2", reviewed: reviewed)], at: minutes(31))
            XCTAssertEqual(run.map(\.automationID), [rule.id], what)
            XCTAssertEqual(run.map(\.event.id), ["missed:b2"], what)
            XCTAssertTrue(missed(&heads, [pr("b2", reviewed: reviewed)], at: minutes(300)).isEmpty, "\(what): once")
            XCTAssertTrue(missed(&heads, [pr("c3", reviewed: reviewed)], at: minutes(301)).isEmpty)
            XCTAssertEqual(missed(&heads, [pr("c3", reviewed: reviewed)], at: minutes(331)).count, 1, "\(what): the next commit")
        }
    }

    func testWhatIsNotMissed() {
        func count(_ pr: TrackedPR, runs: [RunRecord] = [], busy: Set<String> = [], rules: [Automation]? = nil) -> Int {
            var heads = baseline("PR_1")
            _ = missed(&heads, [pr], at: minutes(1), rules: rules)
            return missed(&heads, [pr], at: minutes(60), runs: runs, busy: busy, rules: rules).count
        }
        func ran(_ rule: UUID, _ head: String, ok: Bool = true) -> [RunRecord] { [RunRecord(automationID: rule, prID: "PR_1", eventID: "e", at: minutes(2), ok: ok, detail: "", head: head)] }
        XCTAssertEqual(count(pr("b2")), 1)
        XCTAssertEqual(count(pr("b2", reviewed: "b2")), 0, "my review covers it")
        XCTAssertEqual(count(pr("b2"), runs: ran(first.id, "b2")), 0, "a run started on it")
        XCTAssertEqual(count(pr("b2"), runs: ran(Automation.handlerID, "b2")), 0, "Handle with Agent started on it")
        XCTAssertEqual(count(pr("b2"), runs: ran(first.id, "a1")), 1, "a run on an older commit")
        XCTAssertEqual(count(pr("b2"), runs: ran(first.id, "b2", ok: false)), 1, "it failed to start")
        XCTAssertEqual(count(pr("b2"), busy: ["PR_1"]), 0, "one waits")
        XCTAssertEqual(count(pr("b2") { $0.isDraft = true }), 0)
        XCTAssertEqual(count(pr("b2") { $0.state = .merged }), 0)
        XCTAssertEqual(count(pr("b2") { $0.muted = true }), 0)
        XCTAssertEqual(count(pr("b2") { $0.roles = [.author] }), 0, "mine")
        XCTAssertEqual(count(pr("b2") { $0.roles = [.commenter] }), 0, "nobody asked")
        var ask = first, off = first
        (ask.mode, off.enabled) = (.ask, false)
        XCTAssertEqual(count(pr("b2"), rules: [ask, off]), 0)
    }

    func testTheHalfHourStartsAgainWhileSomethingWaitsOrHappens() {
        var heads = baseline("PR_1")
        let now = pr("b2")
        _ = missed(&heads, [now], at: minutes(1))
        XCTAssertTrue(missed(&heads, [now], at: minutes(40), busy: ["PR_1"]).isEmpty)
        XCTAssertTrue(missed(&heads, [now], at: minutes(69)).isEmpty)
        let request = PREvent(id: "rr", prID: "PR_1", kind: .reviewRequested, actor: "alice", at: minutes(69), summary: "", url: nil, isOwn: false)
        XCTAssertTrue(missed(&heads, [now], at: minutes(70), events: [request]).isEmpty, "the event itself runs")
        XCTAssertTrue(missed(&heads, [now], at: minutes(99)).isEmpty)
        XCTAssertEqual(missed(&heads, [now], at: minutes(100)).count, 1)
    }

    /// The normal path decides: the limit's and the failures' notices, the cooldown's wait.
    func testLimitsApplyToACatchUp() {
        var heads = baseline("PR_1")
        let now = pr("b2", reviewed: "a1")
        _ = missed(&heads, [now], at: minutes(1))
        let queue = missed(&heads, [now], at: minutes(31))
        func plan(_ runs: [RunRecord]) -> (auto: Int, limited: Int, queued: Int, failed: Int) {
            let p = AutomationMatcher.plan(events: [], prs: ["PR_1": now], automations: [first, after], runs: runs, settingsEnabled: true, paused: false, accounts: [account],
                                           now: minutes(31), queue: queue)
            return (p.auto.count, p.limited.count, p.queued.count, p.failed.count)
        }
        func runs(_ n: Int, ok: Bool = true, at: Double = -60) -> [RunRecord] {
            (0..<n).map { RunRecord(automationID: after.id, prID: "PR_1", eventID: "e\($0)", at: minutes(at), ok: ok, detail: "", head: ok ? "a1" : "b2") }
        }
        XCTAssertTrue(plan([]) == (1, 0, 0, 0))
        XCTAssertTrue(plan(runs(3)) == (0, 1, 0, 0), "runs per pull request")
        XCTAssertTrue(plan(runs(3, ok: false)) == (0, 0, 0, 1), "failed starts")
        XCTAssertTrue(plan(runs(1, at: 25)) == (0, 0, 1, 0), "the cooldown")
    }

    func testAStackIsCaughtUpAsOneRun() {
        func member(_ i: Int) -> TrackedPR {
            pr("b\(i)", id: "s\(i)", reviewed: "a1") { ($0.number, $0.headRef, $0.baseRef, $0.defaultBranch) = (100 + i, "part-\(i)", i == 1 ? "main" : "part-\(i - 1)", "main") }
        }
        var heads = baseline("s1", "s2", "s3")
        let prs = [member(1), member(2), member(3)], byID = Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) })
        _ = missed(&heads, prs, at: minutes(1))
        let queue = missed(&heads, prs, at: minutes(31))
        XCTAssertEqual(queue.count, 3)
        let p = AutomationMatcher.plan(events: [], prs: byID, automations: [first, after], runs: [], settingsEnabled: true, paused: false, accounts: [account], now: minutes(31),
                                       queue: queue, budget: 1, stacked: Set(Stacks.keys(byID).keys))
        let held = p.auto.map { WaitingRun(automationID: $0.automation.id, event: $0.event, sessionID: "", since: minutes(31)) }
        let release = Stacks.release(held: held, state: { _ in .closed }, prs: byID, automations: [first, after], runs: [], settingsEnabled: true, paused: false,
                                     accounts: [account], now: minutes(35), sessions: [], count: 3)
        XCTAssertEqual(release.start.map(\.also.count), [2])
    }

    // MARK: Runs that ended without a word

    func testABackgroundOrUnlinkedRuleSaysWhyItDidNotStart() {
        var background = first, linked = after
        (background.background, linked.myReview) = (.review, nil)
        func why(_ rule: Automation, _ kind: EventKind, background on: Bool, _ pr: TrackedPR) -> [String] {
            let event = PREvent(id: "e", prID: "PR_1", kind: kind, actor: "alice", at: minutes(1), summary: "", url: nil, isOwn: false)
            return AutomationMatcher.plan(events: [event], prs: ["PR_1": pr], automations: [rule], runs: [], settingsEnabled: true, paused: false, accounts: [account],
                                          now: minutes(1), background: on).skipped.map { $0.1 }
        }
        XCTAssertEqual(why(background, .reviewRequested, background: false, pr("b2")), ["Background Runs are off"])
        XCTAssertEqual(why(background, .reviewRequested, background: true, pr("b2") { $0.isDraft = true }).count, 1)
        XCTAssertEqual(why(background, .reviewRequested, background: true, pr("b2")), [])
        XCTAssertEqual(why(linked, .newCommits, background: false, pr("b2")), ["no session is linked to it"])
        XCTAssertEqual(why(linked, .comment, background: false, pr("b2")), [], "not an event of the rule")
    }
}
