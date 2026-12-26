import XCTest
@testable import PullPingCore

/// "Wait before starting": a rule's automatic runs wait, are checked again, and start once.
final class RuleDelayTests: XCTestCase {
    let account = Account(id: UUID(), login: me)
    var review = Automation(name: "Review", kinds: [.reviewRequested, .readyForReview], workingDirectory: "/tmp", createdAt: t0)
    var again = Automation(name: "Re-review", kinds: [.newCommits, .reviewRequested], workingDirectory: "/tmp", createdAt: t0)

    override func setUp() {
        (review.mode, review.scope, review.delayMinutes) = (.auto, .others, 120)
        (again.mode, again.myReview, again.delayMinutes) = (.auto, .notApproved, 30)
    }

    func minutes(_ n: Double) -> Date { t0.addingTimeInterval(n * 60) }

    func pr(_ head: String = "a1", id: String = "PR_1", _ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: t0)
        (pr.repo, pr.number, pr.authorLogin, pr.roles, pr.headOID) = ("octo-org/widgets", 12, "alice", [.reviewRequested], head)
        change(&pr)
        return pr
    }

    func event(_ kind: EventKind = .reviewRequested, _ id: String = "rr1", at: Double = 0, pr: String = "PR_1", by actor: String = "alice", own: Bool = false) -> PREvent {
        PREvent(id: id, prID: pr, kind: kind, actor: actor, at: minutes(at), summary: "", url: nil, isOwn: own)
    }

    func ran(_ a: Automation, at: Double, event: String = "old", head: String = "a1", ok: Bool = true) -> RunRecord {
        RunRecord(automationID: a.id, prID: "PR_1", eventID: event, at: minutes(at), ok: ok, detail: "", head: head)
    }

    /// The app between two checks: the queue goes through the file each time, as over a restart.
    var queue: [QueuedRun] = []
    var last: (auto: [AutomationMatcher.Match], offers: [AutomationMatcher.Match], limited: Int, skipped: [String], failed: Int, headsUp: Int)!

    /// One check at `at`; returns the names of the rules it starts.
    @discardableResult
    func check(_ at: Double, _ events: [PREvent] = [], _ prs: [TrackedPR]? = nil, rules: [Automation]? = nil, runs: [RunRecord] = [], enabled: Bool = true,
               paused: Bool = false, refreshed: Bool = true, sessions: [SessionLink] = [], budget: Int = 3, working: Bool = false, missed: [QueuedRun] = []) throws -> [String] {
        let byID = Dictionary(uniqueKeysWithValues: (prs ?? [pr()]).map { ($0.id, $0) })
        let p = AutomationMatcher.plan(events: events, prs: byID, automations: rules ?? [review], runs: runs, settingsEnabled: enabled, paused: paused, accounts: [account],
                                       now: minutes(at), sessions: sessions, background: true, queue: queue + missed, budget: budget,
                                       stacked: Set(Stacks.keys(byID).keys), working: { _ in working }, refreshed: { _ in refreshed })
        var file = AutomationFile()
        file.queuedRuns = p.queued
        queue = try StateStore.decoder.decode(AutomationFile.self, from: AutomationStore.encoder.encode(file)).queuedRuns
        XCTAssertEqual(queue.count, p.queued.count, "saved and read back")
        last = (p.auto, p.offers, p.limited.count, p.skipped.map { $0.1 }, p.failed.count, p.headsUp.count)
        return p.auto.map(\.automation.name)
    }

    // MARK: The wait

    func testNothingStartsBeforeTheDelayAndOneRunAfterIt() throws {
        XCTAssertEqual(try check(1, [event()]), [])
        let since = queue.first?.delay?.since, id = queue.first?.delay?.id
        XCTAssertEqual(since, t0)
        XCTAssertEqual(try check(119), [])
        XCTAssertEqual(queue.map { $0.delay?.id }, [id], "the same run")
        XCTAssertEqual(try check(120), ["Review"])
        XCTAssertTrue(queue.isEmpty && last.skipped.isEmpty)
        XCTAssertEqual(try check(121), [])
    }

    func testMoreEventsAreOneRunWithTheNewestStateAndDoNotRestartTheClock() throws {
        try check(1, [event(.reviewRequested, "rr1", at: 0)])
        try check(60, [event(.readyForReview, "ready", at: 59)], [pr("b2")])
        XCTAssertEqual(queue.map(\.event.id), ["ready"])
        XCTAssertEqual(queue.first?.delay?.since, t0)
        // The newest event of the very check that starts it counts too, and queues nothing of its own.
        XCTAssertEqual(try check(120, [event(.reviewRequested, "rr3", at: 119)], [pr("c3")]), ["Review"])
        XCTAssertEqual(last.auto.map(\.event.id), ["rr3"])
        XCTAssertEqual(last.auto.map(\.pr.headOID), ["c3"], "the newest commit")
        XCTAssertTrue(queue.isEmpty)
    }

    func testTheClockStartsAtTheFirstEventOfACheckNeverLaterThanNow() throws {
        try check(30, [event(.readyForReview, "b", at: 20), event(.reviewRequested, "a", at: 10)])
        XCTAssertEqual(queue.map(\.event.id), ["b"])
        XCTAssertEqual(queue.first?.delay?.since, minutes(10))
        queue = []
        try check(30, [event(at: 45)])
        XCTAssertEqual(queue.first?.delay?.since, minutes(30), "a clock ahead of this Mac's")
        queue = []
        XCTAssertEqual(try check(300, [event(at: 10)]), ["Review"], "PullPing was off longer than the delay")
    }

    /// A Mac asleep over the due time: the first check after the wake starts it, however late.
    func testDueDuringSleepStartsAfterTheWake() throws {
        try check(1, [event()])
        XCTAssertEqual(try check(3 * 1440), ["Review"])
    }

    func testAFailedOrOfflineCheckStartsNothing() throws {
        try check(1, [event()])
        XCTAssertEqual(try check(121, refreshed: false), [])
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(try check(122), ["Review"])
    }

    func testNoDelayStartsAtOnce() throws {
        review.delayMinutes = 0
        XCTAssertEqual(try check(1, [event()]), ["Review"])
        XCTAssertTrue(queue.isEmpty)
    }

    func testOnlyAutomaticRulesWait() throws {
        var ask = review, hook = review
        ask.mode = .ask
        (hook.pr, hook.id) = (PRRef(repo: "octo-org/widgets", number: 12), UUID())
        XCTAssertEqual(try check(1, [event()], rules: [ask]), [])
        XCTAssertEqual(last.offers.count, 1, "its button shows at once")
        XCTAssertEqual(try check(1, [event()], rules: [hook]), ["Review"])
        XCTAssertTrue(queue.isEmpty)
        // Changed to ask while a run waits: it is offered now.
        try check(1, [event()])
        try check(5, rules: [ask])
        XCTAssertEqual(last.offers.map(\.event.id), ["rr1"])
        XCTAssertTrue(queue.isEmpty)
    }

    func testABackgroundRuleWaitsToo() throws {
        review.background = .review
        XCTAssertEqual(try check(1, [event()]), [])
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(try check(120), ["Review"])
    }

    func testTwoRulesOnOneItemEachWaitTheirOwnTime() throws {
        var quick = review
        (quick.id, quick.name, quick.delayMinutes) = (UUID(), "Quick", 30)
        try check(1, [event()], rules: [review, quick])
        XCTAssertEqual(queue.count, 2)
        XCTAssertEqual(try check(31, rules: [review, quick]), ["Quick"])
        XCTAssertEqual(try check(121, rules: [review, quick], runs: [ran(quick, at: 31, event: "rr1")]), ["Review"])
    }

    // MARK: Checked again

    func testWhatNoLongerAsksIsNotStartedAndSaysWhy() throws {
        func why(_ kinds: Set<EventKind> = [.reviewRequested], _ kind: EventKind = .reviewRequested, runs: [RunRecord] = [], rule: (inout Automation) -> Void = { _ in },
                 _ change: (inout TrackedPR) -> Void) throws -> [String] {
            queue = []
            var a = review
            a.kinds = kinds
            try check(1, [event(kind)], [pr { $0.ci = kind == .ciFailed ? .failure : .none }], rules: [a])
            XCTAssertEqual(queue.count, 1)
            rule(&a)
            XCTAssertEqual(try check(121, [], [pr("a1", change)], rules: [a], runs: runs), [])
            XCTAssertTrue(queue.isEmpty)
            return last.skipped
        }
        XCTAssertEqual(try why { ($0.state, $0.closedAt) = (.merged, self.minutes(50)) }, ["the pull request was closed or merged"])
        XCTAssertEqual(try why { ($0.roles, $0.myReview) = ([.reviewer], MyReview(state: "APPROVED", commitOID: "a1", submittedAt: self.minutes(40))) }, ["you reviewed it meanwhile"])
        XCTAssertEqual(try why { $0.roles = [.reviewer] }, ["your review is no longer requested"])
        XCTAssertEqual(try why { $0.muted = true }, ["the pull request is muted"])
        XCTAssertEqual(try why { $0.hidden = true }, ["the pull request is dismissed"])
        XCTAssertEqual(try why([.readyForReview], .readyForReview) { $0.isDraft = true }, ["it is a draft again"])
        XCTAssertEqual(try why([.ciFailed], .ciFailed) { $0.ci = .success }, ["CI no longer fails"])
        XCTAssertEqual(try why([.newCommits], .newCommits) { $0.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: self.minutes(40)) },
                       ["your review already covers the newest commit"])
        XCTAssertEqual(try why(rule: { $0.repos = ["other/*"] }) { _ in }, ["the rule no longer matches it"])
        XCTAssertEqual(try why(runs: [ran(review, at: 60, event: "manual:x")]) { _ in }, ["it ran on this pull request meanwhile"])
        // Gone from the list: the line still names the pull request.
        queue = []
        try check(1, [event()])
        XCTAssertEqual(queue.first?.placeholder.ref, PRRef(repo: "octo-org/widgets", number: 12))
        XCTAssertEqual(try check(121, [], []), [])
        XCTAssertEqual(last.skipped, ["PullPing no longer tracks it"])
    }

    func testAMergeRuleWaitsPastTheMerge() throws {
        review.kinds = [.merged]
        review.scope = .any
        let merged = pr { ($0.state, $0.closedAt) = (.merged, t0) }
        try check(1, [event(.merged, "m", own: false)], [merged])
        XCTAssertEqual(try check(121, [], [merged]), ["Review"])
        try check(1, [event(.merged, "m")], [merged])
        XCTAssertEqual(try check(121), [])
        XCTAssertEqual(last.skipped, ["the pull request was reopened"])
    }

    /// What came in on the check that drops the run was part of it: no new wait for the same closed pull request.
    func testADroppedRunTakesItsEventsAlong() throws {
        review.kinds = [.comment]
        try check(1, [event(.comment, "c1")])
        XCTAssertEqual(try check(121, [event(.comment, "c2", at: 119)], [pr { ($0.state, $0.closedAt) = (.closed, self.minutes(120)) }]), [])
        XCTAssertEqual(last.skipped, ["the pull request was closed or merged"])
        XCTAssertTrue(queue.isEmpty)
    }

    /// Requested again after a review: asks again.
    func testANewRequestAfterAReviewStillStarts() throws {
        try check(1, [event()])
        let asked = pr { $0.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: self.minutes(40)) }
        try check(50, [event(.reviewRequested, "rr2", at: 49)], [asked])
        XCTAssertEqual(try check(120, [], [asked]), ["Review"])
    }

    // MARK: The other waits

    func testASnoozeThatEndsLaterWins() throws {
        try check(1, [event()])
        let snoozed = pr { $0.snoozedUntil = self.minutes(200) }
        XCTAssertEqual(try check(130, [], [snoozed]), [])
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(try check(200, [], [snoozed]), ["Review"])
    }

    func testDelayShorterThanTheCooldown() throws {
        again.delayMinutes = 5
        let old = pr("b2") { $0.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: t0) }
        let runs = [ran(again, at: 0)]
        try check(1, [event(.newCommits, "head:b2", at: 1)], [old], rules: [again], runs: runs)
        XCTAssertNil(queue.first?.until)
        XCTAssertEqual(try check(6, [], [old], rules: [again], runs: runs), [])
        XCTAssertEqual(queue.first?.until, minutes(10), "the cooldown ends later")
        XCTAssertNotNil(queue.first?.delay, "still Run Now and Cancel")
        // Another push joins it; no second delay.
        try check(9, [event(.newCommits, "head:c3", at: 9)], [old], rules: [again], runs: runs)
        XCTAssertEqual(queue.map(\.event.id), ["head:c3"])
        XCTAssertEqual(try check(10, [], [old], rules: [again], runs: runs), ["Re-review"])
        XCTAssertTrue(queue.isEmpty)
    }

    func testDelayLongerThanTheCooldown() throws {
        let old = pr("b2") { $0.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: t0) }
        let runs = [ran(again, at: 0)]
        try check(1, [event(.newCommits, "head:b2", at: 1)], [old], rules: [again], runs: runs)
        XCTAssertEqual(try check(11, [], [old], rules: [again], runs: runs), [])
        XCTAssertEqual(try check(31, [], [old], rules: [again], runs: runs), ["Re-review"])
    }

    /// The cooldown is skipped for a session in the middle of a turn; the delay is not.
    func testAWorkingSessionGetsNothingEarly() throws {
        again.sessionID = Automation.linkedSession
        let old = pr("b2") { $0.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: t0) }
        let link = [SessionLink(pr: old.ref, agent: .claude, sessionID: "s1", cwd: "/tmp", setAt: t0, source: "test", by: "")]
        XCTAssertEqual(try check(1, [event(.newCommits, "head:b2", at: 1)], [old], rules: [again], runs: [ran(again, at: 0)], sessions: link, working: true), [])
        XCTAssertEqual(queue.count, 1)
    }

    func testOverTheBudgetItStartsOnTheNextCheckWithoutASecondDelay() throws {
        let prs = [pr(), pr(id: "PR_2") { $0.number = 13 }]
        try check(1, [event(), event(pr: "PR_2")], prs)
        try check(119, [event(.readyForReview, "r1", at: 118), event(.readyForReview, "r2", at: 118, pr: "PR_2")], prs)
        XCTAssertEqual(try check(120, [], prs, budget: 1), ["Review"])
        XCTAssertEqual(queue.map { $0.delay?.since }, [t0])
        XCTAssertEqual(try check(121, [], prs, budget: 1), ["Review"])
        XCTAssertTrue(queue.isEmpty)
    }

    func testTheLimitReachedWhileWaitingAndBefore() throws {
        review.maxRunsPerPR = 1
        try check(1, [event()])
        // Another run of it (a hand run on the older commit) used the limit up before the newest event.
        try check(30, [event(.readyForReview, "ready", at: 29)])
        XCTAssertEqual(try check(120, runs: [ran(review, at: 10)]), [])
        XCTAssertEqual(last.limited, 1)
        XCTAssertTrue(queue.isEmpty)
        // Used up already: said at once, nothing is promised for later.
        XCTAssertEqual(try check(200, [event(.reviewRequested, "rr9", at: 199)], runs: [ran(review, at: 10)]), [])
        XCTAssertEqual(last.limited, 1)
        XCTAssertTrue(queue.isEmpty)
    }

    func testAStackOfThreeIsOneRun() throws {
        let prs = (1...3).map { i in
            pr("h\(i)", id: "S\(i)") { ($0.number, $0.headRef, $0.baseRef, $0.defaultBranch) = (100 + i, "s-\(i)", i == 1 ? "main" : "s-\(i - 1)", "main") }
        }
        // Requested a few minutes apart: the first one due waits for the others, not longer than a stack may wait.
        try check(1, [event(pr: "S1")], prs)
        try check(4, [event(at: 4, pr: "S2")], prs)
        try check(9, [event(at: 9, pr: "S3")], prs)
        XCTAssertEqual(try check(121, [], prs), [])
        XCTAssertEqual(try check(125, [], prs), [])
        XCTAssertEqual(try check(129, [], prs).count, 3)
        let held = last.auto.map { WaitingRun(automationID: $0.automation.id, event: $0.event, sessionID: "", since: minutes(129)) }
        let result = Stacks.release(held: held, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: [review], runs: [], settingsEnabled: true,
                                    paused: false, accounts: [account], now: minutes(129), sessions: [], count: 3)
        XCTAssertEqual(result.start.count, 1)
        XCTAssertEqual(result.start.first?.also.count, 2)
        // One requested an hour later does not hold the others back.
        queue = []
        try check(1, [event(pr: "S1")], prs)
        try check(60, [event(at: 60, pr: "S2")], prs)
        XCTAssertEqual(try check(120, [], prs).count, 1)
        XCTAssertEqual(queue.map(\.event.prID), ["S2"])
    }

    /// A push while the first review runs: no heads-up into its session, and the re-review waits from the push on.
    func testADelayedReReviewDuringTheFirstReview() throws {
        review.delayMinutes = 0
        let runs = [ran(review, at: 0)]
        try check(5, [event(.newCommits, "head:b2", at: 5)], [pr("b2")], rules: [review, again], runs: runs)
        XCTAssertEqual(last.headsUp, 0)
        XCTAssertNotNil(queue.first?.firstReview)
        let posted = pr("b2") { ($0.roles, $0.myReview) = ([.reviewer], MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: self.minutes(12))) }
        XCTAssertEqual(try check(13, [], [posted], rules: [review, again], runs: runs), [])
        XCTAssertEqual(queue.map { $0.delay?.since }, [minutes(5)])
        XCTAssertEqual(queue.map(\.automationID), [again.id])
        XCTAssertEqual(try check(35, [], [posted], rules: [review, again], runs: runs), ["Re-review"])
        // Without a delay the session is told, as before.
        again.delayMinutes = 0
        queue = []
        try check(5, [event(.newCommits, "head:b2", at: 5)], [pr("b2")], rules: [review, again], runs: runs)
        XCTAssertEqual(last.headsUp, 1)
    }

    func testAMissedRunWaitsAndAWaitingOneIsNotMissed() throws {
        let missed = QueuedRun(automationID: review.id, event: event(.reviewRequested, "missed:a1", at: 40))
        XCTAssertEqual(try check(40, missed: [missed]), [])
        XCTAssertEqual(queue.first?.delay?.since, minutes(40))
        var heads: [String: SeenHead]? = ["PR_1": SeenHead(oid: "a1", since: t0, done: false)]
        XCTAssertTrue(CatchUp.missed(heads: &heads, prs: ["PR_1": pr()], automations: [review], runs: [], busy: Set(queue.map(\.event.prID)), events: [],
                                     accounts: [account], sessions: [], now: minutes(100)).isEmpty)
        XCTAssertEqual(try check(160), ["Review"])
    }

    // MARK: Changes while it waits

    func testAnotherDelayCountsFromTheSameStart() throws {
        try check(1, [event()])
        review.delayMinutes = 180
        XCTAssertEqual(try check(120), [])
        review.delayMinutes = 60
        XCTAssertEqual(try check(121), ["Review"])
        try check(1, [event()])
        review.delayMinutes = 0
        XCTAssertEqual(try check(2), ["Review"], "0 = now")
    }

    func testARuleTurnedOnAWaitTakesItsWaitingRunsAlong() throws {
        // Held by the cooldown when the rule got its delay: counted from its event.
        var rule = again
        rule.delayMinutes = 0
        let old = pr("b2") { $0.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: t0) }
        try check(1, [event(.newCommits, "head:b2", at: 1)], [old], rules: [rule], runs: [ran(rule, at: 0)])
        XCTAssertNotNil(queue.first?.until)
        XCTAssertNil(queue.first?.delay)
        rule.delayMinutes = 30
        XCTAssertEqual(try check(11, [], [old], rules: [rule], runs: [ran(rule, at: 0)]), [])
        XCTAssertEqual(try check(31, [], [old], rules: [rule], runs: [ran(rule, at: 0)]), ["Re-review"])
    }

    func testARuleTurnedOffOrRemovedCancelsAndAPauseKeeps() throws {
        try check(1, [event()])
        XCTAssertEqual(try check(130, paused: true), [])
        XCTAssertEqual(try check(130, enabled: false), [])
        XCTAssertEqual(queue.count, 1)
        var file = AutomationFile()
        (file.automations, file.queuedRuns) = ([review], queue)
        XCTAssertTrue(RuleDelay.cancelled(file).isEmpty)
        file.automations[0].enabled = false
        XCTAssertEqual(RuleDelay.cancelled(file).map(\.why), ["its rule was turned off"])
        file.automations = []
        XCTAssertEqual(RuleDelay.cancelled(file).map(\.why), ["its rule was removed"])
        XCTAssertEqual(try check(131), ["Review"])
    }

    func testCancelIsNotUndoneByTheCatchUpAndANewEventMayWaitAgain() throws {
        try check(1, [event()])
        var file = AutomationFile()
        (file.automations, file.queuedRuns, file.heads) = ([review], queue, ["PR_1": SeenHead(oid: "a1", since: t0, done: false)])
        let id = try XCTUnwrap(queue.first?.delay?.id)
        XCTAssertNotNil(RuleDelay.cancel(id, in: &file, head: "a1", now: minutes(2)))
        XCTAssertNil(RuleDelay.take(id, from: &file), "once")
        queue = file.queuedRuns
        XCTAssertTrue(CatchUp.missed(heads: &file.heads, prs: ["PR_1": pr()], automations: [review], runs: [], busy: [], events: [], accounts: [account], sessions: [],
                                     now: minutes(300)).isEmpty)
        XCTAssertEqual(try check(301), [])
        try check(302, [event(.reviewRequested, "rr2", at: 302)])
        XCTAssertEqual(queue.count, 1)
    }

    func testACheckIsAskedForWhenTheTimeCame() throws {
        try check(1, [event()])
        var state = TrackedState()
        (state.prs, state.lastPollAt) = (["PR_1": pr()], [account.id: minutes(119)])
        func asks(_ at: Double) -> Int { RuleDelay.unchecked(queue, automations: [review], state: state, now: minutes(at)).count }
        XCTAssertEqual([asks(119.5), asks(120), asks(121)], [0, 1, 1])
        state.lastPollAt = [account.id: minutes(120.5)]
        XCTAssertEqual(asks(121), 0, "one ran since")
    }

    // MARK: The file and the words

    func testAFileWithoutTheSettingReadsAndWritesAsBefore() throws {
        review.delayMinutes = 0
        let plain = try AutomationStore.encoder.encode(review)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("delayMinutes"))
        XCTAssertEqual(try StateStore.decoder.decode(Automation.self, from: plain), review)
        review.delayMinutes = 45
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: AutomationStore.encoder.encode(review)) as? [String: Any])
        for (raw, want) in [(45, 45), (-5, 0), (99_999, 10_080), ("soon", 0)] as [(Any, Int)] {
            object["delayMinutes"] = raw
            XCTAssertEqual(try StateStore.decoder.decode(Automation.self, from: JSONSerialization.data(withJSONObject: object)).delayMinutes, want, "\(raw)")
        }
        let old = #"{"automationID":"\#(review.id)","event":{"id":"e","prID":"PR_1","kind":"comment","actor":"alice","at":"2026-12-01T10:00:00Z","summary":"","isOwn":false},"until":"2026-12-01T10:10:00Z"}"#
        let queued = try StateStore.decoder.decode(QueuedRun.self, from: Data(old.utf8))
        XCTAssertNil(queued.delay)
        XCTAssertNotNil(queued.until)
    }

    func testWords() {
        XCTAssertEqual(["30m", "2h", "1d", "7d", "0", "0m", "8d", "169h", "90", "-1h", "1w", "", "99999999999999999999h"].map(RuleDelay.parse), [30, 120, 1440, 10_080, 0, 0, nil, nil, nil, nil, nil, nil, nil])
        XCTAssertEqual([1, 60, 90, 120, 2880].map(RuleDelay.words), ["1 minute", "1 hour", "90 minutes", "2 hours", "2 days"])
        XCTAssertEqual([0, 90, 120, 1440].map(RuleDelay.short), ["0", "90m", "2h", "1d"])
        let noon = Calendar.current.startOfDay(for: t0).addingTimeInterval(12 * 3600), later = noon.addingTimeInterval(3600), tomorrow = noon.addingTimeInterval(86_400)
        XCTAssertEqual(RuleDelay.words(startsAt: later, now: noon), "Starts at \(later.formatted(date: .omitted, time: .shortened))")
        XCTAssertTrue(RuleDelay.words(startsAt: tomorrow, now: noon).contains(tomorrow.formatted(.dateTime.month(.abbreviated).day())))
        XCTAssertEqual(RuleDelay.words(startsAt: noon, now: noon), "Starts at the next check")
    }
}

/// `--delay`, `runs --waiting`, `run now`, `run cancel`.
final class RuleDelayCLITests: XCTestCase {
    var dir: URL!
    var store: AutomationStore!
    let accountID = UUID()
    var state: TrackedState {
        var pr = TrackedPR(id: "PR_12", accountID: accountID, firstTrackedAt: t0)
        (pr.repo, pr.number, pr.headOID, pr.roles) = ("octo-org/widgets", 12, "a1", [.reviewRequested])
        var state = TrackedState()
        state.prs = [pr.id: pr]
        return state
    }
    var env: [String: String] { ["PWD": dir.path, "HOME": dir.path] }

    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        store = AutomationStore(url: dir.appendingPathComponent("automations.json"))
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func run(_ line: String...) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(line, store: store, env: env, now: t0, state: { self.state })
    }

    /// A rule that waits two hours, with a run that waits since `t0`; the run's id prefix.
    func waiting() -> String {
        run("rule", "add", "--name", "Review", "--on", "reviewRequested", "--auto", "--delay", "2h", "--actors", "alice", "--agent", "codex", "--cwd", dir.path)
        let event = PREvent(id: "rr1", prID: "PR_12", kind: .reviewRequested, actor: "alice", at: t0, summary: "", url: nil, isOwn: false)
        let delay = QueuedRun.Delay(since: t0, rule: "Review", item: PRRef(repo: "octo-org/widgets", number: 12))
        store.mutate { $0.queuedRuns = [QueuedRun(automationID: $0.automations[0].id, event: event, delay: delay)] }
        return String(delay.id.uuidString.lowercased().prefix(8))
    }

    func testTheRuleOption() throws {
        let added = run("rule", "add", "--name", "Review", "--on", "reviewRequested", "--delay", "30m")
        XCTAssertEqual(added.status, 0)
        XCTAssertTrue(added.error.contains("no effect until the rule runs automatically"), added.error)
        let id = String(try XCTUnwrap(store.load().automations.first).id.uuidString.prefix(8))
        XCTAssertTrue(run("rule", "edit", id, "--auto", "--delay", "2h").output.contains("auto after 2 hours"))
        XCTAssertEqual(store.load().automations[0].delayMinutes, 120)
        XCTAssertTrue(run("rule", "list").output.contains("delay 2h"))
        XCTAssertTrue(run("rule", "show", id).output.contains("\ndelay           2h\n"))
        XCTAssertTrue(run("rule", "show", id, "--json").output.contains("\"delayMinutes\" : 120"))
        XCTAssertEqual(run("rule", "edit", id, "--delay", "8d").status, 2)
        run("rule", "edit", id, "--delay", "0")
        XCTAssertEqual(store.load().automations[0].delayMinutes, 0)
        XCTAssertFalse(run("rule", "list").output.contains("delay"))
        let hook = run("hook", "add", "--pr", "octo-org/widgets#12", "--on", "comment", "--prompt", "Go", "--delay", "1h")
        XCTAssertTrue(hook.status == 2 && hook.error.contains("--delay is for rules only"), hook.error)
        XCTAssertEqual(run("handler", "set", "--delay", "1h").status, 2)
    }

    func testTheListOfWaitingRuns() throws {
        XCTAssertEqual(run("runs", "--waiting").output, "No waiting runs.")
        let id = waiting(), time = RuleDelay.words(startsAt: t0.addingTimeInterval(7200), now: t0)
        XCTAssertEqual(run("runs", "--waiting").output, "\(id)  octo-org/widgets #12  Review  \(time)  its rule waits 2 hours")
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(run("runs", "--waiting", "--json").output.utf8)) as? [[String: Any]])
        XCTAssertEqual(json.first?["startsAt"] as? String, iso(t0.addingTimeInterval(7200)))
        XCTAssertEqual(json.first?["number"] as? Int, 12)
        XCTAssertEqual(run("runs", "--waiting", "--all").status, 2)
        XCTAssertEqual(run("runs").output, "No runs yet.", "a waiting run is no run")
    }

    func testRunNowTakesItOnce() throws {
        let id = waiting()
        func now(_ more: String...) throws -> RunRequest { try AutomationCLI.prepareRun(["now", id] + more, store: store, state: state, env: env, now: t0) }
        XCTAssertNoThrow(try now("--dry-run"))
        XCTAssertEqual(store.load().queuedRuns.count, 1, "a dry run takes nothing")
        store.mutate { $0.enabled = false }
        XCTAssertThrowsError(try now())
        XCTAssertEqual(store.load().queuedRuns.count, 1, "nor a refused one")
        store.mutate { $0.enabled = true }
        let request = try now()
        XCTAssertEqual([request.eventID, request.event?.id, request.pr.id], ["rr1", "rr1", "PR_12"])
        XCTAssertTrue(store.load().queuedRuns.isEmpty)
        XCTAssertThrowsError(try now()) { XCTAssertTrue("\($0)".contains("no waiting run matches"), "\($0)") }
    }

    func testCancelAndABackgroundRulesRunNow() throws {
        func waitingCommand(_ args: String..., log: @escaping (QueuedRun) -> Void = { _ in }) throws -> String? {
            try AutomationCLI.waiting(args, store: store, state: state, now: t0, log: { q, _, _ in log(q) })
        }
        XCTAssertNil(try waitingCommand("abcd1234"), "an ordinary run")
        var id = waiting(), logged = 0
        store.mutate { $0.heads = ["PR_12": SeenHead(oid: "a1", since: t0, done: false)] }
        XCTAssertNil(try waitingCommand("now", id), "prepareRun's")
        XCTAssertEqual(try waitingCommand("cancel", id, log: { _ in logged += 1 }), "Cancelled Review on octo-org/widgets #12.")
        XCTAssertEqual(logged, 1)
        XCTAssertTrue(store.load().queuedRuns.isEmpty)
        XCTAssertEqual(store.load().heads?["PR_12"]?.done, true, "the catch-up leaves it alone")
        XCTAssertThrowsError(try waitingCommand("cancel", id))

        store.mutate { $0.automations = [] }
        id = waiting()
        store.mutate { ($0.automations[0].background, $0.automations[0].agent, $0.background.enabled) = (.review, .claude, true) }
        XCTAssertEqual(try waitingCommand("now", id)?.hasPrefix("Queued Review on octo-org/widgets #12"), true)
        XCTAssertEqual(store.load().runs.map(\.status), [.queued])
        XCTAssertTrue(store.load().queuedRuns.isEmpty)
    }
}
