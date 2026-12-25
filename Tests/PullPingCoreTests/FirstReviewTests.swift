import XCTest
@testable import PullPingCore

/// A push while the first review of a pull request still runs, and rules whose starts keep failing.
final class FirstReviewTests: XCTestCase {
    let account = Account(id: UUID(), login: me)
    var first = Automation(name: "First review", kinds: [.reviewRequested, .readyForReview], workingDirectory: "/tmp", createdAt: t0)
    var after = Automation(name: "After my review", kinds: [.newCommits, .reviewRequested, .comment], workingDirectory: "/tmp", createdAt: t0)
    var approved = Automation(name: "After my approval", kinds: [.newCommits], workingDirectory: "/tmp", createdAt: t0)

    override func setUp() {
        (first.mode, first.myReview, first.scope) = (.auto, .notReviewed, .others)
        (after.mode, after.myReview, after.sessionID) = (.auto, .notApproved, Automation.linkedSession)
        (approved.mode, approved.myReview, approved.sessionID) = (.auto, .approved, Automation.linkedSession)
    }

    func minutes(_ n: Double) -> Date { t0.addingTimeInterval(n * 60) }

    func pr(_ head: String, id: String = "PR_1", _ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: t0)
        (pr.repo, pr.number, pr.authorLogin, pr.roles, pr.headOID) = ("octo-org/widgets", 12, "alice", [.reviewRequested], head)
        change(&pr)
        return pr
    }

    func reviewed(_ pr: TrackedPR, _ state: String = "COMMENTED", at commit: String) -> TrackedPR {
        var pr = pr
        pr.myReview = MyReview(state: state, commitOID: commit, submittedAt: t0)
        return pr
    }

    func push(_ head: String, id: String = "PR_1", _ at: Date, own: Bool = false) -> PREvent {
        PREvent(id: "head:\(head)", prID: id, kind: .newCommits, actor: own ? me : "alice", at: at, summary: "", url: nil, isOwn: own)
    }

    /// The first review started at `t0` on head "a1".
    func started(_ id: String = "PR_1", at: Date = t0, head: String = "a1", ok: Bool = true) -> RunRecord {
        RunRecord(automationID: first.id, prID: id, eventID: "rr:\(at.timeIntervalSince1970)", at: at, ok: ok, detail: "", head: head)
    }

    struct Poll { var auto: [AutomationMatcher.Match], queued: [QueuedRun], skipped: [String], failed: [AutomationMatcher.Match], limited: Int, offers: Int, headsUp: [AutomationMatcher.Match] }

    func poll(_ events: [PREvent] = [], _ prs: [TrackedPR], runs: [RunRecord], at now: Date, queue: [QueuedRun] = [],
              rules: [Automation]? = nil, budget: Int = 3) -> Poll {
        let byID = Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) })
        let p = AutomationMatcher.plan(events: events, prs: byID, automations: rules ?? [first, after, approved], runs: runs, settingsEnabled: true, paused: false,
                                       accounts: [account], now: now, queue: queue, budget: budget, stacked: Set(Stacks.keys(byID).keys))
        return Poll(auto: p.auto, queued: p.queued, skipped: p.skipped.map { $0.1 }, failed: p.failed, limited: p.limited.count, offers: p.offers.count, headsUp: p.headsUp)
    }

    /// Two pushes during the review, saved and loaded in between.
    func held() throws -> [QueuedRun] {
        let one = poll([push("b2", minutes(12))], [pr("b2")], runs: [started()], at: minutes(12))
        XCTAssertTrue(one.auto.isEmpty && one.skipped.isEmpty)
        XCTAssertEqual(one.queued.map(\.firstReview), [t0])
        var file = AutomationFile()
        file.queuedRuns = one.queued
        let loaded = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file)).queuedRuns
        XCTAssertEqual(loaded, one.queued)
        let two = poll([push("c3", minutes(20))], [pr("c3")], runs: [started()], at: minutes(20), queue: loaded)
        XCTAssertEqual(two.queued.map(\.event.id), ["head:c3"], "one wait, for the newest push")
        return two.queued
    }

    func testAPushDuringTheFirstReviewStartsOneReReviewOnceItIsPosted() throws {
        let queue = try held()
        for (state, rule) in [("COMMENTED", after), ("APPROVED", approved)] {
            let posted = poll([], [reviewed(pr("c3"), state, at: "a1")], runs: [started()], at: minutes(25), queue: queue)
            XCTAssertEqual(posted.auto.map(\.automation.id), [rule.id], state)
            XCTAssertEqual(posted.auto.map(\.event.id), ["head:c3"])
            XCTAssertTrue(posted.queued.isEmpty && posted.skipped.isEmpty)
        }
        // Another push on the same check: still one run.
        let both = poll([push("d4", minutes(25))], [reviewed(pr("d4"), at: "a1")], runs: [started()], at: minutes(25), queue: queue)
        XCTAssertEqual([both.auto.count, both.queued.count], [1, 0])
    }

    func testAReviewThatCoversTheNewestCommitEndsTheWait() throws {
        let covered = poll([], [reviewed(pr("c3"), at: "c3")], runs: [started()], at: minutes(25), queue: try held())
        XCTAssertTrue(covered.auto.isEmpty && covered.queued.isEmpty)
        XCTAssertEqual(covered.skipped, ["your review already covers this commit"])
        let unmatched = poll([], [reviewed(pr("c3"), "APPROVED", at: "a1")], runs: [started()], at: minutes(25), queue: try held(), rules: [first, after])
        XCTAssertEqual(unmatched.skipped, ["no re-review rule fits the review you posted"])
    }

    /// 30 minutes after the last heads-up and nothing posted: the first review's rule runs again, once, on the newest commit.
    func testAReviewThatWasNeverPostedStartsAgainOnce() throws {
        let queue = try held()
        XCTAssertEqual(queue.map(\.headsUp), [minutes(20)])
        XCTAssertEqual(poll([], [pr("c3")], runs: [started()], at: minutes(49), queue: queue).queued, queue, "the clock restarted with the push")
        let gone = poll([], [pr("c3")], runs: [started()], at: minutes(50), queue: queue)
        XCTAssertEqual(gone.auto.map(\.automation.id), [first.id])
        XCTAssertEqual(gone.auto.map(\.event.kind), [.reviewRequested])
        XCTAssertTrue(gone.queued.isEmpty)
        let runs = [started(), started(at: minutes(50), head: "c3")]
        let next = poll([], [pr("c3")], runs: runs, at: minutes(90))
        XCTAssertTrue(next.auto.isEmpty && next.queued.isEmpty, "once")
    }

    func testEveryKindAReReviewRuleListsGivesAHeadsUp() throws {
        let comment = PREvent(id: "comment:1", prID: "PR_1", kind: .comment, actor: "alice", at: minutes(15), summary: "", url: nil, isOwn: false)
        let alone = poll([comment], [pr("a1")], runs: [started()], at: minutes(15))
        XCTAssertEqual(alone.headsUp.map(\.event.id), ["comment:1"])
        XCTAssertEqual(alone.headsUp.map(\.automation.id), [first.id], "for the session of the first review")
        XCTAssertTrue(alone.auto.isEmpty && alone.queued.isEmpty, "only a push waits")
        let both = poll([comment], [pr("c3")], runs: [started()], at: minutes(25), queue: try held())
        XCTAssertEqual(both.queued.map(\.headsUp), [minutes(25)], "the clock starts over")
        XCTAssertTrue(poll([comment], [pr("a1")], runs: [], at: minutes(15)).headsUp.isEmpty, "no first review")
        XCTAssertTrue(poll([comment], [pr("a1")], runs: [started()], at: minutes(15), rules: [first, approved]).headsUp.isEmpty, "no rule lists it")
    }

    func testTheNewRunWaitsOutTheCooldownAndKeepsTheLimits() {
        let queue = poll([push("b2", minutes(2))], [pr("b2")], runs: [started()], at: minutes(2)).queued
        let runs = [started(), started(at: minutes(25))]
        XCTAssertEqual(poll([], [pr("b2")], runs: runs, at: minutes(32), queue: queue).queued, queue)
        XCTAssertEqual(poll([], [pr("b2")], runs: runs, at: minutes(35), queue: queue).auto.count, 1)
        first.maxRunsPerPR = 1
        let full = poll([], [pr("b2")], runs: [started()], at: minutes(32), queue: queue)
        XCTAssertEqual([full.auto.count, full.queued.count, full.limited], [0, 0, 1])
        // A re-review rule that ran here minutes ago keeps its own cooldown.
        let ran = RunRecord(automationID: after.id, prID: "PR_1", eventID: "x", at: minutes(5), ok: true, detail: "", head: "a1")
        let cooling = poll([], [reviewed(pr("b2"), at: "a1")], runs: [started(), ran], at: minutes(8), queue: queue)
        XCTAssertTrue(cooling.auto.isEmpty)
        XCTAssertEqual(cooling.queued.map(\.until), [minutes(15)])
        XCTAssertEqual(cooling.queued.map(\.automationID), [after.id])
    }

    func testTheWaitEndsOnADraftAClosedPullRequestAndAfterADay() throws {
        let queue = try held()
        func end(_ change: @escaping (inout TrackedPR) -> Void, at now: Date) -> Poll { poll([], [pr("c3", change)], runs: [started()], at: now, queue: queue) }
        for (result, why) in [(end({ $0.isDraft = true }, at: minutes(25)), "the pull request is a draft"),
                              (end({ $0.state = .merged }, at: minutes(25)), "the pull request was closed or merged"),
                              (end({ _ in }, at: t0.addingTimeInterval(AutomationMatcher.waitLimit)), "the first review did not end within a day")] {
            XCTAssertTrue(result.auto.isEmpty && result.queued.isEmpty)
            XCTAssertEqual(result.skipped, [why])
        }
        XCTAssertTrue(end({ $0.muted = true }, at: minutes(25)).queued.isEmpty)
    }

    func testWhatNeverWaitsForAFirstReview() {
        let runs = [started()], at = minutes(12)
        func queued(_ event: PREvent, _ pr: TrackedPR, runs: [RunRecord], rules: [Automation]? = nil) -> Int { poll([event], [pr], runs: runs, at: at, rules: rules).queued.count }
        XCTAssertEqual(queued(push("b2", at), pr("b2"), runs: runs), 1)
        XCTAssertEqual(queued(push("b2", at, own: true), pr("b2"), runs: runs), 0, "my own push")
        var mine = push("review", at, own: true)
        mine.kind = .reviewCommented
        XCTAssertEqual(queued(mine, pr("b2"), runs: runs), 0, "the review the run posts")
        XCTAssertEqual(queued(push("b2", at), pr("b2"), runs: []), 0, "no review was started")
        XCTAssertEqual(queued(push("b2", at), pr("b2"), runs: [started(ok: false)]), 0, "it failed to start")
        XCTAssertEqual(queued(push("b2", at), pr("b2"), runs: runs, rules: [first]), 0, "no rule for pushes")
        XCTAssertEqual(queued(push("a1", at), pr("a1"), runs: runs), 0, "the commit under review")
        var any = after
        (any.id, any.myReview, any.sessionID) = (UUID(), nil, nil)
        let direct = poll([push("b2", at)], [pr("b2")], runs: runs, at: at, rules: [first, after, any])
        XCTAssertEqual(direct.auto.map(\.automation.id), [any.id])
        XCTAssertTrue(direct.queued.isEmpty, "a rule without a condition took it")
    }

    /// A push to a stack whose first reviews still run: one run once all of them ended.
    func testAStackWaitsForAllItsFirstReviews() {
        func member(_ i: Int, _ head: String) -> TrackedPR {
            pr(head, id: "s\(i)") { ($0.number, $0.headRef, $0.baseRef, $0.defaultBranch) = (100 + i, "part-\(i)", i == 1 ? "main" : "part-\(i - 1)", "main") }
        }
        let runs = [started("s1"), started("s2")], now = [member(1, "b1"), member(2, "b2")]
        let queue = poll([push("b1", id: "s1", minutes(12)), push("b2", id: "s2", minutes(12))], now, runs: runs, at: minutes(12)).queued
        XCTAssertEqual(queue.count, 2)
        let half = poll([], [reviewed(now[0], at: "a1"), now[1]], runs: runs, at: minutes(20), queue: queue)
        XCTAssertTrue(half.auto.isEmpty)
        XCTAssertEqual(Set(half.queued.map(\.event.prID)), ["s1", "s2"])
        let done = now.map { reviewed($0, at: "a1") }
        let all = poll([], done, runs: runs, at: minutes(25), queue: half.queued, budget: 1)
        XCTAssertEqual(all.auto.count, 2, "to the stack's queue, past the budget")
        XCTAssertTrue(all.queued.isEmpty)
        let held = all.auto.map { WaitingRun(automationID: $0.automation.id, event: $0.event, sessionID: "", since: minutes(25)) }
        let release = Stacks.release(held: held, prs: Dictionary(uniqueKeysWithValues: done.map { ($0.id, $0) }), automations: [first, after, approved],
                                     runs: runs, settingsEnabled: true, paused: false, accounts: [account], now: minutes(26), sessions: [], count: 3)
        XCTAssertEqual(release.start.map(\.also.count), [1])
    }

    // MARK: Failed starts

    func testThreeFailedStartsStopTheRuleUntilANewCommit() {
        let failed = (1...3).map { RunRecord(automationID: after.id, prID: "PR_1", eventID: "f\($0)", at: minutes(Double($0)), ok: false, detail: "Ghostex did not answer", head: "b\($0)") }
        func start(_ head: String, runs: [RunRecord]) -> Poll { poll([push("e\(head)", minutes(60))], [reviewed(pr(head), at: "a1")], runs: runs, at: minutes(60)) }
        XCTAssertEqual(start("b3", runs: Array(failed.prefix(2))).auto.count, 1)
        let stopped = start("b3", runs: failed)
        XCTAssertTrue(stopped.auto.isEmpty && stopped.queued.isEmpty)
        XCTAssertEqual(stopped.failed.map(\.automation.id), [after.id])
        XCTAssertEqual(start("c4", runs: failed).auto.count, 1, "a new commit")
        // The fresh set is three tries again.
        func more(_ n: Int) -> [RunRecord] { failed + (0..<n).map { RunRecord(automationID: after.id, prID: "PR_1", eventID: "g\($0)", at: minutes(20), ok: false, detail: "", head: "c4") } }
        XCTAssertEqual(start("c4", runs: more(2)).auto.count, 1)
        XCTAssertEqual(start("c4", runs: more(3)).failed.count, 1)
    }

    func testOneNoticePerRuleAndPullRequestAndPerError() throws {
        var file = AutomationFile()
        XCTAssertTrue(file.noteFailure(after, prID: "PR_1", error: "Ghostex did not answer", now: minutes(1)))
        XCTAssertFalse(file.noteFailure(after, prID: "PR_2", error: "Ghostex did not answer", now: minutes(2)), "the same error")
        file = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file))
        XCTAssertFalse(file.noteFailure(after, prID: "PR_1", error: "Another error", now: minutes(3)), "once there, across a restart")
        XCTAssertTrue(file.noteFailure(after, prID: "PR_2", error: "Another error", now: minutes(4)))
        // A run started somewhere: the error is news again, but not where it was already told.
        file.runs = [RunRecord(automationID: after.id, prID: "PR_3", eventID: "e", at: minutes(5), ok: true, detail: "")]
        XCTAssertFalse(file.noteFailure(after, prID: "PR_1", error: "Ghostex did not answer", now: minutes(6)))
        XCTAssertTrue(file.noteFailure(after, prID: "PR_4", error: "Ghostex did not answer", now: minutes(6)))
        AutomationStore.prune(&file, now: minutes(7).addingTimeInterval(SessionLink.maxAge))
        XCTAssertTrue(file.failureNotices.isEmpty)
    }
}
