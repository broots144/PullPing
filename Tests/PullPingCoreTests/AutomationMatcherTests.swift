import XCTest
@testable import PullPingCore

final class AutomationMatcherTests: XCTestCase {
    let account = Account(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, login: me)

    func pr(_ id: String = "PR_1", repo: String = "octo-org/widgets", number: Int = 12, mine: Bool = true) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: t0)
        pr.repo = repo
        pr.number = number
        pr.roles = mine ? [.author] : [.reviewRequested]
        return pr
    }

    func event(_ id: String = "IC_1", prID: String = "PR_1", _ kind: EventKind = .comment, by actor: String = "alice",
               at: Date = t0.addingTimeInterval(60), own: Bool = false) -> PREvent {
        PREvent(id: id, prID: prID, kind: kind, actor: actor, at: at, summary: "", url: nil, isOwn: own)
    }

    func rule(_ kinds: Set<EventKind> = [.comment], mode: RunMode = .ask) -> Automation {
        var a = Automation(name: "Rule", kinds: kinds, workingDirectory: "/tmp", createdAt: t0)
        a.mode = mode
        return a
    }

    func hook(repo: String = "octo-org/widgets", number: Int = 12, _ kinds: Set<EventKind> = [.comment]) -> Automation {
        var a = rule(kinds)
        a.pr = PRRef(repo: repo, number: number)
        a.maxRunsPerPR = 1
        a.repos = ["other/*"]  // ignored on hooks
        a.scope = .others
        return a
    }

    func plan(_ events: [PREvent], _ prs: [TrackedPR], _ automations: [Automation], runs: [RunRecord] = [],
              enabled: Bool = true, paused: Bool = false, accounts: [Account]? = nil, now: Date = t0.addingTimeInterval(120),
              queue: [QueuedRun] = [], budget: Int = AutomationMatcher.autoBudget)
              -> (auto: [AutomationMatcher.Match], offers: [AutomationMatcher.Match], queued: [QueuedRun], limited: [AutomationMatcher.Match],
                  skipped: [(AutomationMatcher.Match, String)], failed: [AutomationMatcher.Match]) {
        AutomationMatcher.plan(events: events, prs: Dictionary(uniqueKeysWithValues: prs.map { ($0.id, $0) }), automations: automations, runs: runs,
                               settingsEnabled: enabled, paused: paused, accounts: accounts ?? [account], now: now, queue: queue, budget: budget)
    }

    func testKinds() {
        XCTAssertTrue(AutomationMatcher.matches(rule([.comment]), pr: pr(), event: event(), me: me))
        XCTAssertFalse(AutomationMatcher.matches(rule([.ciFailed]), pr: pr(), event: event(), me: me))
        var off = rule([.comment])
        off.enabled = false
        XCTAssertFalse(AutomationMatcher.matches(off, pr: pr(), event: event(), me: me))
    }

    func testScope() {
        var a = rule()
        for (scope, mine, expected) in [(AutomationScope.any, true, true), (.any, false, true), (.mine, true, true), (.mine, false, false),
                                        (.others, true, false), (.others, false, true)] {
            a.scope = scope
            XCTAssertEqual(AutomationMatcher.matches(a, pr: pr(mine: mine), event: event(), me: me), expected, "\(scope) mine=\(mine)")
        }
    }

    func testRepos() {
        XCTAssertTrue(AutomationMatcher.repoMatches("octo-org/widgets", "octo-org/widgets"))
        XCTAssertTrue(AutomationMatcher.repoMatches("Octo-Org/Widgets", "octo-org/widgets"))
        XCTAssertTrue(AutomationMatcher.repoMatches("octo-org/*", "Octo-Org/gadgets"))
        XCTAssertFalse(AutomationMatcher.repoMatches("octo-org/*", "octo-organization/widgets"))
        XCTAssertFalse(AutomationMatcher.repoMatches("octo-org/widget", "octo-org/widgets"))
        var a = rule()
        a.repos = ["other/thing", "octo-org/*"]
        XCTAssertTrue(AutomationMatcher.matches(a, pr: pr(), event: event(), me: me))
        a.repos = ["other/thing"]
        XCTAssertFalse(AutomationMatcher.matches(a, pr: pr(), event: event(), me: me))
    }

    func testActors() {
        var a = rule()
        a.actors = ["Alice"]
        XCTAssertTrue(AutomationMatcher.matches(a, pr: pr(), event: event(by: "alice"), me: me))
        XCTAssertFalse(AutomationMatcher.matches(a, pr: pr(), event: event(by: "mallory"), me: me))
    }

    /// `issueOpened` on an issue in a watched repository: repository patterns and actors apply; it is never mine, so a Mine
    /// rule never matches it.
    func testIssueOpenedRule() {
        var issue = pr("I_1", repo: "octo-org/widgets", number: 140, mine: false)
        (issue.isIssue, issue.watched, issue.roles) = (true, true, [])
        var a = rule([.issueOpened])
        a.repos = ["octo-org/*"]
        let opened = event("opened:I_1", prID: "I_1", .issueOpened, by: "alice")
        XCTAssertTrue(AutomationMatcher.matches(a, pr: issue, event: opened, me: me))
        a.actors = ["dependabot[bot]"]
        XCTAssertFalse(AutomationMatcher.matches(a, pr: issue, event: opened, me: me))
        a.actors = []
        a.repos = ["octo-org/gadgets"]
        XCTAssertFalse(AutomationMatcher.matches(a, pr: issue, event: opened, me: me))
        a.repos = []
        a.scope = .mine
        XCTAssertFalse(AutomationMatcher.matches(a, pr: issue, event: opened, me: me))
        a.scope = .others
        XCTAssertTrue(AutomationMatcher.matches(a, pr: issue, event: opened, me: me))
        XCTAssertEqual(plan([opened], [issue], [a]).offers.map(\.event.id), ["opened:I_1"])
    }

    func testHooksMatchByRepoAndNumberOnly() {
        XCTAssertTrue(AutomationMatcher.matches(hook(repo: "OCTO-ORG/widgets"), pr: pr(mine: true), event: event(), me: me))
        XCTAssertFalse(AutomationMatcher.matches(hook(number: 13), pr: pr(), event: event(), me: me))
        XCTAssertFalse(AutomationMatcher.matches(hook(repo: "octo-org/gadgets"), pr: pr(), event: event(), me: me))
        XCTAssertEqual(AutomationMatcher.applicable([rule(), hook(), hook(number: 13)], pr: pr()).count, 2)
    }

    func testOwnEvents() {
        let p = pr()
        XCTAssertFalse(AutomationMatcher.eligible(event("E", .comment, by: me, own: true), pr: p, me: me))  // my comment never triggers
        XCTAssertFalse(AutomationMatcher.eligible(event("E", .newCommits, by: me, own: true), pr: p, me: me))  // agent pushes as me
        XCTAssertTrue(AutomationMatcher.eligible(event("E", .merged, by: "DANA", own: true), pr: p, me: me))  // I merged it after tracking began
        XCTAssertFalse(AutomationMatcher.eligible(event("E", .merged, by: me, at: t0.addingTimeInterval(-60), own: true), pr: p, me: me))  // seeded history
        XCTAssertFalse(AutomationMatcher.eligible(event("E", .merged, by: "alice", own: true), pr: p, me: me))  // seeded merge by someone else
        XCTAssertTrue(AutomationMatcher.eligible(event("E", .merged, by: "alice"), pr: p, me: me))
        XCTAssertTrue(plan([event("E", .merged, by: me, own: true)], [p], [rule([.merged], mode: .auto)]).auto.count == 1)
    }

    /// A bot's event silenced by `ignoreBots` (`isOwn`, `bot`) neither starts nor offers a rule.
    func testIgnoredBotEventsNeverTrigger() {
        var e = event("E", .comment, by: "claude", own: true)
        e.bot = true
        XCTAssertFalse(AutomationMatcher.eligible(e, pr: pr(), me: me))
        let result = plan([e], [pr()], [rule([.comment], mode: .auto), rule([.comment])])
        XCTAssertEqual(result.auto.count + result.offers.count, 0)
    }

    func testDuplicateCooldownAndMaxRuns() {
        let a = rule(mode: .auto), now = t0.addingTimeInterval(3600)
        func record(_ eventID: String, minutesAgo: Double, ok: Bool = true) -> RunRecord {
            RunRecord(automationID: a.id, prID: "PR_1", eventID: eventID, at: now.addingTimeInterval(-minutesAgo * 60), ok: ok, detail: "")
        }
        XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e", runs: [], now: now))
        XCTAssertNotNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e", runs: [record("e", minutesAgo: 60)], now: now))
        XCTAssertNotNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e", runs: [record("e", minutesAgo: 60)], now: now, manual: true))
        XCTAssertNotNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e2", runs: [record("e", minutesAgo: 5)], now: now))
        XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e2", runs: [record("e", minutesAgo: 5)], now: now, manual: true))
        XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e2", runs: [record("e", minutesAgo: 11)], now: now))
        XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_2", eventID: "e2", runs: [record("e", minutesAgo: 5)], now: now))  // per pull request
        let three = [record("a", minutesAgo: 60), record("b", minutesAgo: 50), record("c", minutesAgo: 40)]
        XCTAssertNotNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "d", runs: three, now: now, manual: true))
        let failed = three.map { var r = $0; r.ok = false; return r }  // only successful runs count toward maxRuns
        XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "d", runs: Array(failed.prefix(2)), now: now))
        XCTAssertEqual(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "d", runs: failed, now: now), "Failed 3 times on this pull request")
        XCTAssertNil(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "d", runs: failed, now: now, manual: true))  // Run still works
        XCTAssertEqual(AutomationMatcher.blocked(a, prID: "PR_1", eventID: "e2", runs: [record("e", minutesAgo: 5)], now: now), "Ran less than 10 minutes ago")
    }

    /// `limited`: only what the runs per pull request alone stopped, never what would not have started anyway.
    func testLimitedListsOnlyWhatTheLimitAloneStopped() {
        let a = rule(mode: .auto), now = t0.addingTimeInterval(86_400)
        func ran(_ minutesAgo: [Double], _ a: Automation, ok: Bool = true) -> [RunRecord] {
            minutesAgo.map { RunRecord(automationID: a.id, prID: "PR_1", eventID: "old\($0)", at: now.addingTimeInterval(-$0 * 60), ok: ok, detail: "") }
        }
        let full = ran([60, 50, 40], a)
        let result = plan([event("IC_1"), event("IC_2", at: t0.addingTimeInterval(90))], [pr()], [a], runs: full, now: now)
        XCTAssertEqual(result.limited.map(\.event.id), ["IC_2"], "one per rule and pull request, the newest event")
        XCTAssertTrue(result.auto.isEmpty && result.offers.isEmpty && result.queued.isEmpty)
        XCTAssertTrue(plan([event()], [pr()], [a], runs: Array(full.prefix(2)), now: now).limited.isEmpty, "below the limit it runs")
        XCTAssertTrue(plan([event("old60.0")], [pr()], [a], runs: full, now: now).limited.isEmpty, "ran for this event")
        XCTAssertTrue(plan([event()], [pr()], [a], runs: ran([60, 50, 5], a), now: now).limited.isEmpty, "inside the cooldown")
        XCTAssertTrue(plan([event()], [pr()], [a], runs: full + ran([9000, 9001, 9002], a, ok: false), now: now).limited.isEmpty, "failure cap")
        XCTAssertTrue(plan([event("x", .ciFailed)], [pr()], [a], runs: full, now: now).limited.isEmpty, "another kind")
        XCTAssertTrue(plan([event(own: true)], [pr()], [a], runs: full, now: now).limited.isEmpty, "my own event")
        var muted = pr()
        muted.muted = true
        XCTAssertTrue(plan([event()], [muted], [a], runs: full, now: now).limited.isEmpty, "muted")
        let ask = rule(mode: .ask)
        XCTAssertTrue(plan([event()], [pr()], [ask], runs: ran([60, 50, 40], ask), now: now).limited.isEmpty, "an ask rule starts nothing on its own")
        var once = hook()
        once.mode = .auto
        XCTAssertTrue(plan([event()], [pr()], [once], runs: ran([60], once), now: now).limited.isEmpty, "a used-up hook")
    }

    func testLimitedWaitingRuns() {
        var a = rule(mode: .auto)
        a.maxRunsPerPR = 1
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "sess-1", since: t0.addingTimeInterval(120))
        func limited(ranAt: Date) -> [AutomationMatcher.Match] {
            let run = RunRecord(automationID: a.id, prID: "PR_1", eventID: "other", at: ranAt, ok: true, detail: "")
            return AutomationMatcher.limited(resume([w], automations: [a], runs: [run]).dropped, prs: ["PR_1": pr()], automations: [a])
        }
        XCTAssertEqual(limited(ranAt: t0).map(\.event.id), ["IC_1"])
        XCTAssertTrue(limited(ranAt: t0.addingTimeInterval(200)).isEmpty, "a run since covers it: nothing was lost")
    }

    /// The head commit's author can't tell an agent's own push from someone else's: after a run, new commits only offer.
    func testNewCommitsAfterARunOnlyOffer() {
        let a = rule([.newCommits, .comment], mode: .auto), later = t0.addingTimeInterval(3600)
        let ran = RunRecord(automationID: a.id, prID: "PR_1", eventID: "old", at: t0, ok: true, detail: "")
        let push = event("head:abc", .newCommits, by: "Roy Padina", at: later)
        XCTAssertEqual(plan([push], [pr()], [a], now: later).auto.count, 1)  // never ran here: automatic
        let result = plan([push], [pr()], [a], runs: [ran], now: later)
        XCTAssertTrue(result.auto.isEmpty)
        XCTAssertEqual(result.offers.map(\.event.id), ["head:abc"])
        var failed = ran
        failed.ok = false  // nothing was started, so no agent pushed
        XCTAssertEqual(plan([push], [pr()], [a], runs: [failed], now: later).auto.count, 1)
        XCTAssertEqual(plan([event(at: later)], [pr()], [a], runs: [ran], now: later).auto.count, 1)  // other kinds stay automatic
    }

    /// On someone else's pull request an agent of mine only reviews: new commits after its run stay automatic.
    func testNewCommitsOnOthersPRStayAutomaticAfterARun() {
        let a = rule([.newCommits], mode: .auto), later = t0.addingTimeInterval(3600)
        let ran = RunRecord(automationID: a.id, prID: "PR_1", eventID: "old", at: t0, ok: true, detail: "")
        let push = event("head:abc", .newCommits, by: "bob", at: later)
        XCTAssertEqual(plan([push], [pr(mine: false)], [a], runs: [ran], now: later).auto.count, 1)
        XCTAssertEqual(plan([push], [pr(mine: true)], [a], runs: [ran], now: later).offers.count, 1)
    }

    /// `!pattern` leaves repositories out: alone it means "every repository but", with plain patterns "these, minus".
    func testRepoExclusions() {
        func fits(_ repos: [String], _ repo: String) -> Bool {
            var a = rule()
            a.repos = repos
            return AutomationMatcher.matches(a, pr: pr(repo: repo), event: event(), me: me)
        }
        XCTAssertFalse(fits(["!acme/*", "!Globex-Corp/*"], "globex-corp/api"))
        XCTAssertFalse(fits(["!acme/*", "!Globex-Corp/*"], "acme/tools"))
        XCTAssertTrue(fits(["!acme/*", "!Globex-Corp/*"], "octo-org/widgets"))
        XCTAssertTrue(fits(["octo-org/*", "!octo-org/legacy"], "octo-org/widgets"))
        XCTAssertFalse(fits(["octo-org/*", "!octo-org/legacy"], "octo-org/legacy"))
        XCTAssertFalse(fits(["octo-org/*", "!octo-org/legacy"], "other/widgets"))
        XCTAssertFalse(fits(["!octo-org/widgets"], "Octo-Org/Widgets"))
    }

    func testMyReviewCondition() {
        func reviewed(_ state: String?) -> TrackedPR {
            var p = pr(mine: false)
            p.myReview = state.map { MyReview(state: $0, commitOID: nil, submittedAt: t0) }
            return p
        }
        func fires(_ c: MyReviewCondition?, _ state: String?) -> Bool {
            var a = rule()
            a.myReview = c
            return AutomationMatcher.matches(a, pr: reviewed(state), event: event(), me: me)
        }
        XCTAssertTrue(fires(nil, "APPROVED"))
        XCTAssertTrue(fires(.notReviewed, nil))
        XCTAssertTrue(fires(.notReviewed, "DISMISSED"))
        XCTAssertFalse(fires(.notReviewed, "COMMENTED"))
        XCTAssertTrue(fires(.changesRequested, "CHANGES_REQUESTED"))
        XCTAssertFalse(fires(.changesRequested, "APPROVED"))
        XCTAssertTrue(fires(.approved, "APPROVED"))
        XCTAssertTrue(fires(.commented, "COMMENTED"))
        XCTAssertFalse(fires(.commented, nil))
        XCTAssertTrue(fires(.notApproved, "CHANGES_REQUESTED"))
        XCTAssertTrue(fires(.notApproved, "COMMENTED"))
        XCTAssertFalse(fires(.notApproved, "APPROVED"))
        XCTAssertFalse(fires(.notApproved, "DISMISSED"))
        XCTAssertFalse(fires(.notApproved, nil))
        var a = rule()
        a.myReview = .approved
        XCTAssertEqual(AutomationMatcher.applicable([a], pr: reviewed(nil)).count, 1, "the Run menu still offers it")
    }

    func testCurrentIsTheSavedEnabledUnexpiredAutomation() {
        var a = rule()
        a.prompt = "edited"
        XCTAssertEqual(AutomationMatcher.current(a.id, in: [rule(), a], now: t0)?.prompt, "edited")
        XCTAssertNil(AutomationMatcher.current(a.id, in: [rule()], now: t0))  // removed
        var off = a
        off.enabled = false
        XCTAssertNil(AutomationMatcher.current(a.id, in: [off], now: t0))
        var expired = hook()
        expired.expiresAt = t0
        XCTAssertNil(AutomationMatcher.current(expired.id, in: [expired], now: t0))
        expired.expiresAt = t0.addingTimeInterval(60)
        XCTAssertNotNil(AutomationMatcher.current(expired.id, in: [expired], now: t0))
    }

    /// Four matches in one poll, budget 3: three start, the fourth queues and starts on the next poll (no new events).
    func testBudgetQueuesFourthAutoMatchAndRunsItNextPoll() {
        let a = rule([.reviewRequested], mode: .auto)
        let prs = (1...4).map { pr("PR_\($0)", number: $0, mine: false) }
        let events = (1...4).map { event("RR_\($0)", prID: "PR_\($0)", .reviewRequested, at: t0.addingTimeInterval(Double(60 + $0))) }
        let first = plan(events, prs, [a])
        XCTAssertEqual(first.auto.count, 3)
        XCTAssertTrue(first.offers.isEmpty, "an auto match over the budget is queued, not demoted to an offer")
        XCTAssertEqual(first.queued.map(\.event.prID), ["PR_1"])
        let runs = first.auto.map { RunRecord(automationID: a.id, prID: $0.pr.id, eventID: $0.event.id, at: t0.addingTimeInterval(120), ok: true, detail: "") }
        let second = plan([], prs, [a], runs: runs, now: t0.addingTimeInterval(180), queue: first.queued)
        XCTAssertEqual(second.auto.map(\.pr.id), ["PR_1"])
        XCTAssertTrue(second.queued.isEmpty)
        XCTAssertEqual(Set((first.auto + second.auto).map(\.pr.id)), Set(prs.map(\.id)), "all four ran")
    }

    func testQueuedRunsGoFirstAndShareTheBudget() {
        let a = rule(mode: .auto)
        let prs = (1...3).map { pr("PR_\($0)", number: $0) }
        let queue = [QueuedRun(automationID: a.id, event: event("IC_1", prID: "PR_1"))]
        let result = plan([event("IC_2", prID: "PR_2"), event("IC_3", prID: "PR_3")], prs, [a], queue: queue, budget: 2)
        XCTAssertEqual(result.auto.map(\.pr.id), ["PR_1", "PR_2"])
        XCTAssertEqual(result.queued.map(\.event.prID), ["PR_3"])
        XCTAssertEqual(plan([], prs, [a], queue: queue, budget: 0).auto.count, 1, "a budget below 1 counts as 1")
    }

    func testQueueSurvivesPauseAndDropsWhatNoLongerFits() {
        var a = rule(mode: .auto)
        let queue = [QueuedRun(automationID: a.id, event: event())]
        XCTAssertEqual(plan([], [pr()], [a], paused: true, queue: queue).queued, queue)
        XCTAssertEqual(plan([], [pr()], [a], enabled: false, queue: queue).queued, queue)
        let ask = rule()  // another rule on the same event is not offered again from the queue
        XCTAssertTrue(plan([], [pr()], [a, ask], queue: queue).offers.isEmpty)
        let ran = RunRecord(automationID: a.id, prID: "PR_1", eventID: "IC_1", at: t0, ok: true, detail: "")
        let done = plan([], [pr()], [a], runs: [ran], queue: queue)
        XCTAssertTrue(done.auto.isEmpty && done.queued.isEmpty)
        var asked = a  // switched to Ask since it queued: comes back as an offer (the app shows its panel again)
        asked.mode = .ask
        let offer = plan([], [pr()], [asked], queue: queue)
        XCTAssertEqual(offer.offers.map(\.event.id), ["IC_1"])
        XCTAssertTrue(offer.auto.isEmpty && offer.queued.isEmpty)
        a.enabled = false
        let off = plan([], [pr()], [a], queue: queue)
        XCTAssertTrue(off.auto.isEmpty && off.queued.isEmpty)
        XCTAssertTrue(plan([], [], [rule(mode: .auto)], queue: queue).queued.isEmpty, "gone pull request")
    }

    // MARK: Runs held by the cooldown (`QueuedRun.until`)

    /// A review rule that ran at `t0` on head "a1", and the pull request, now at `head`.
    func reviewedAt(_ head: String) -> (rule: Automation, pr: TrackedPR, ran: RunRecord) {
        let a = rule([.newCommits, .reviewRequested, .comment], mode: .auto)
        var p = pr(mine: false)
        p.headOID = head
        return (a, p, RunRecord(automationID: a.id, prID: p.id, eventID: "head:a1", at: t0, ok: true, detail: "", head: "a1"))
    }
    func minutes(_ n: Double) -> Date { t0.addingTimeInterval(n * 60) }

    func testAPushInsideTheCooldownWaitsAndStartsOnceAfterARestart() throws {
        let (a, p, ran) = reviewedAt("b2")
        let push = event("head:b2", .newCommits, at: minutes(5))
        let held = plan([push], [p], [a], runs: [ran], now: minutes(5))
        XCTAssertTrue(held.auto.isEmpty && held.offers.isEmpty && held.skipped.isEmpty)
        XCTAssertEqual(held.queued, [QueuedRun(automationID: a.id, event: push, until: minutes(10))])
        var file = AutomationFile()
        file.queuedRuns = held.queued
        let queue = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file)).queuedRuns
        XCTAssertEqual(plan([], [p], [a], runs: [ran], now: minutes(9.9), queue: queue).queued, queue)
        // Hours late (the Mac slept): once.
        let woke = plan([], [p], [a], runs: [ran], now: minutes(300), queue: queue)
        XCTAssertEqual(woke.auto.map(\.event.id), ["head:b2"])
        XCTAssertTrue(woke.queued.isEmpty)
    }

    func testSeveralEventsInTheCooldownBecomeOneRunForTheNewest() {
        var (a, p, ran) = reviewedAt("b2")
        a.maxRunsPerPR = 10
        let first = plan([event("head:b2", .newCommits, at: minutes(3)), event("IC_1", at: minutes(2))], [p], [a], runs: [ran], now: minutes(3))
        XCTAssertEqual(first.queued.map(\.event.id), ["head:b2"])
        p.headOID = "c3"
        let second = plan([event("head:c3", .newCommits, at: minutes(6))], [p], [a], runs: [ran], now: minutes(6), queue: first.queued)
        XCTAssertEqual(second.queued.map(\.event.id), ["head:c3"])
        // One more push on the poll that starts it: still one run, on the head of that moment.
        p.headOID = "d4"
        let start = plan([event("head:d4", .newCommits, at: minutes(11))], [p], [a], runs: [ran], now: minutes(11), queue: second.queued)
        XCTAssertEqual(start.auto.map(\.pr.headOID), ["d4"])
        XCTAssertTrue(start.queued.isEmpty)
    }

    func testAHeldRunIsDroppedOnceItIsNotNeeded() {
        let (a, p, ran) = reviewedAt("b2")
        let queue = [QueuedRun(automationID: a.id, event: event("head:b2", .newCommits, at: minutes(5)), until: minutes(10))]
        func later(_ change: (inout TrackedPR) -> Void = { _ in }, rule: Automation? = nil, runs: [RunRecord] = [])
            -> (started: Int, why: [String]) {
            var p = p
            change(&p)
            let result = plan([], [p], [rule ?? a], runs: [ran] + runs, now: minutes(11), queue: queue)
            XCTAssertTrue(result.queued.isEmpty)
            return (result.auto.count, result.skipped.map(\.1))
        }
        XCTAssertEqual(later().started, 1)
        for state in [PRState.closed, .merged] {
            let gone = later({ $0.state = state })
            XCTAssertEqual(gone.started, 0)
            XCTAssertEqual(gone.why, ["the pull request was closed or merged"])
        }
        XCTAssertEqual(later({ $0.muted = true }).started, 0)
        var approved = a, off = a
        approved.myReview = .notApproved
        off.enabled = false
        XCTAssertEqual(later({ $0.myReview = MyReview(state: "APPROVED", commitOID: "a1", submittedAt: t0) }, rule: approved).started, 0)
        XCTAssertEqual(later(rule: off).started, 0)
        // Run by hand on the same head, a minute after the push: neither run again nor made to wait 10 more minutes.
        let manual = RunRecord(automationID: a.id, prID: p.id, eventID: "manual:x", at: minutes(6), ok: true, detail: "", head: "b2")
        XCTAssertEqual(later(runs: [manual]).why, ["a run already covered this commit"])
        // On an older head, or a failed one: the push still needs its run.
        for (head, ok) in [("a1", true), ("b2", false)] {
            let other = RunRecord(automationID: a.id, prID: p.id, eventID: "manual:y", at: t0, ok: ok, detail: "", head: head)
            XCTAssertEqual(later(runs: [other]).started, 1, "\(head) ok=\(ok)")
        }
    }

    /// The usual pair: a push starts the run, the review request for the same commit arrives on the next check. A comment is not
    /// about a commit: the run that started before it did not see it.
    func testAReviewRequestForTheCommitJustReviewedIsNotHeldACommentIs() {
        let (a, p, ran) = reviewedAt("a1")
        let request = plan([event("rr", .reviewRequested, at: minutes(3))], [p], [a], runs: [ran], now: minutes(3))
        XCTAssertTrue(request.queued.isEmpty && request.auto.isEmpty)
        XCTAssertEqual(request.skipped.map(\.1), ["a run already covered this commit"])
        let seen = plan([event("IC_1", at: t0.addingTimeInterval(-5))], [p], [a], runs: [ran], now: minutes(3))
        XCTAssertEqual(seen.skipped.map(\.1), ["a run already covered it"], "written before the run started")
        XCTAssertEqual(plan([event("IC_2", at: minutes(2))], [p], [a], runs: [ran], now: minutes(3)).queued.map(\.event.id), ["IC_2"])
    }

    /// The review a run posts must not queue the next run: neither from this account nor from another one of mine.
    func testMyOwnCommentOrReviewNeverHoldsARun() {
        var (a, p, ran) = reviewedAt("a1")
        a.kinds = [.comment, .mentioned, .reviewCommented, .reviewChangesRequested, .reviewApproved, .readyForReview]
        p.roles = [.author]
        for kind in [EventKind.comment, .reviewCommented, .reviewChangesRequested, .reviewApproved, .readyForReview] {
            let own = plan([event("own", kind, by: me, at: minutes(4), own: true)], [p], [a], runs: [ran], now: minutes(4))
            XCTAssertTrue(own.queued.isEmpty && own.auto.isEmpty && own.offers.isEmpty, "\(kind)")
        }
        let second = Account(id: UUID(), login: "Me-At-Work")
        let other = plan([event("IC_9", by: "me-at-work", at: minutes(4))], [p], [a], runs: [ran], accounts: [account, second], now: minutes(4))
        XCTAssertTrue(other.queued.isEmpty && other.auto.isEmpty)
        XCTAssertEqual(other.skipped.map(\.1), ["your own change within 10 minutes of a run"])
    }

    func testHeldRunsKeepTheBudgetAndTheRunsPerPullRequest() {
        var a = rule(mode: .auto)
        let prs = (1...3).map { pr("PR_\($0)", number: $0) }
        let ran = prs.map { RunRecord(automationID: a.id, prID: $0.id, eventID: "old", at: t0, ok: true, detail: "") }
        let held = plan((1...3).map { event("IC_\($0)", prID: "PR_\($0)", at: minutes(5)) }, prs, [a], runs: ran, now: minutes(5), budget: 2)
        XCTAssertEqual(held.queued.count, 3)
        let due = plan([], prs, [a], runs: ran, now: minutes(11), queue: held.queued, budget: 2)
        XCTAssertEqual([due.auto.count, due.queued.count], [2, 1])
        let closed = prs.map { var p = $0; p.state = .closed; return p }
        XCTAssertEqual(plan([], closed, [a], runs: ran, now: minutes(12), queue: due.queued, budget: 2).skipped.count, 1, "over the budget, still dropped once closed")
        a.maxRunsPerPR = 1
        let full = plan([], prs, [a], runs: ran, now: minutes(11), queue: held.queued, budget: 2)
        XCTAssertTrue(full.auto.isEmpty && full.queued.isEmpty)
        XCTAssertEqual(full.limited.count, 3, "the limit's notice")
    }

    func testAnAskRuleAndThreeFailuresHoldNothing() {
        let (a, p, ran) = reviewedAt("b2")
        let push = event("head:b2", .newCommits, at: minutes(5))
        var ask = a
        ask.mode = .ask
        let offered = plan([push], [p], [ask], runs: [ran], now: minutes(5))
        XCTAssertEqual([offered.offers.count, offered.queued.count], [1, 0])
        let failed = (1...3).map { RunRecord(automationID: a.id, prID: p.id, eventID: "f\($0)", at: t0, ok: false, detail: "", head: "b2") }
        XCTAssertTrue(plan([push], [p], [a], runs: failed, now: minutes(5)).queued.isEmpty)
    }

    func testAutoRunsPerPollSetting() {
        let prefs = Prefs.memory()
        func run(_ line: [String]) -> Int32 { AutomationCLI.run(line, store: AutomationStore(url: nil), env: [:], now: t0, prefs: prefs).status }
        XCTAssertEqual(AppSettings().autoRunsPerPoll, AutomationMatcher.autoBudget)
        XCTAssertEqual(run(["settings", "set", "autoRunsPerPoll", "0"]), 1, "0 would stall every automatic run")
        XCTAssertEqual(run(["settings", "set", "autoRunsPerPoll", "4"]), 1, "only the listed choices")
        XCTAssertEqual(run(["settings", "set", "autoRunsPerPoll", "5"]), 0)
        let saved = prefs.data(DefaultsKey.settings).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) }
        XCTAssertEqual(saved?.autoRunsPerPoll, 5)
    }

    func testQueuedRunsSurviveSaveAndLoad() throws {
        var file = AutomationFile()
        file.queuedRuns = [QueuedRun(automationID: UUID(), event: event())]
        let decoded = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded.queuedRuns, file.queuedRuns)
    }

    // MARK: Waiting runs (an auto run whose session ran in Ghostex)

    func resume(_ waiting: [WaitingRun], running: Set<String> = [], prs: [TrackedPR]? = nil, automations: [Automation], runs: [RunRecord] = [],
                paused: Bool = false, now: Date = t0.addingTimeInterval(3600))
                -> (start: [AutomationMatcher.Match], keep: [WaitingRun], dropped: [(WaitingRun, String)]) {
        AutomationMatcher.resume(waiting: waiting, session: \.sessionID, state: { running.contains($0) ? .busy(.working) : .closed },
                                 prs: Dictionary(uniqueKeysWithValues: (prs ?? [pr()]).map { ($0.id, $0) }), automations: automations, runs: runs,
                                 settingsEnabled: true, paused: paused, accounts: [account], now: now)
    }

    func testWaitingRunStartsOnceItsSessionStops() {
        let a = rule(mode: .auto)
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "sess-1", since: t0.addingTimeInterval(120))
        let still = resume([w], running: ["sess-1"], automations: [a])
        XCTAssertTrue(still.start.isEmpty)
        XCTAssertEqual(still.keep.map(\.why), ["working"])
        let stopped = resume([w], automations: [a])
        XCTAssertEqual(stopped.start.map(\.event.id), ["IC_1"])
        XCTAssertTrue(stopped.keep.isEmpty)  // one retry: it leaves the list when it starts
        let paused = resume([w], automations: [a], paused: true)
        XCTAssertEqual(paused.keep, [w])
        XCTAssertTrue(paused.start.isEmpty)
    }

    func testWaitingRunKeepsWhenGhostexCannotBeAsked() {
        let a = rule(mode: .auto)
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "sess-1", since: t0.addingTimeInterval(120))
        let result = AutomationMatcher.resume(waiting: [w], session: \.sessionID, state: { _ in .busy(.unknown) }, prs: ["PR_1": pr()], automations: [a], runs: [],
                                              settingsEnabled: true, paused: false, accounts: [account], now: t0.addingTimeInterval(3600))
        XCTAssertTrue(result.start.isEmpty)
        XCTAssertEqual(result.keep.map(\.why), ["unknown"])
    }

    func testAnOpenIdleSessionIsHandedOff() {
        let a = rule(mode: .auto)
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "sess-1", since: t0.addingTimeInterval(120))
        let result = AutomationMatcher.resume(waiting: [w], session: \.sessionID, state: { _ in .open(Peer(name: "old")) }, prs: ["PR_1": pr()],
                                              automations: [a], runs: [], settingsEnabled: true, paused: false, accounts: [account],
                                              now: t0.addingTimeInterval(3600))
        XCTAssertEqual(result.start.map(\.handOff), [Peer(name: "old")])
        XCTAssertTrue(result.keep.isEmpty)
    }

    /// One session linked to several pull requests takes one run at a time; a second rule on the same pull request is covered.
    func testOneStartPerSession() {
        let a = rule(mode: .auto)
        var b = rule([.comment], mode: .auto)
        b.name = "Other"
        let waits = [WaitingRun(automationID: a.id, event: event("IC_1"), sessionID: "s", since: t0.addingTimeInterval(120)),
                     WaitingRun(automationID: a.id, event: event("IC_2", prID: "PR_2"), sessionID: "s", since: t0.addingTimeInterval(120)),
                     WaitingRun(automationID: b.id, event: event("IC_3"), sessionID: "s", since: t0.addingTimeInterval(120))]
        let result = resume(waits, prs: [pr(), pr("PR_2", number: 13)], automations: [a, b])
        XCTAssertEqual(result.start.map(\.event.id), ["IC_1"])
        XCTAssertEqual(result.keep.map(\.event.id), ["IC_2"])
        XCTAssertEqual(result.keep.map(\.why), ["turn"])
        XCTAssertEqual(result.dropped.map(\.1), ["a run starting now on this pull request covers it"])
    }

    /// The cause of silent re-reviews: a rule that resumes the linked session fit nothing once the link was gone.
    func testAReReviewRuleWithNoLinkedSessionStartsANewOne() {
        var after = rule([.reviewRequested], mode: .auto), approved = rule([.newCommits], mode: .auto), comments = rule([.newCommits], mode: .auto)
        (after.sessionID, after.myReview) = (Automation.linkedSession, .notApproved)
        (approved.sessionID, approved.myReview) = (Automation.linkedSession, .approved)
        comments.sessionID = Automation.linkedSession  // not a re-review rule: still skipped
        var commented = pr(mine: false), accepted = pr("PR_2", number: 13, mine: false)
        commented.myReview = MyReview(state: "COMMENTED", commitOID: "a", submittedAt: t0)
        accepted.myReview = MyReview(state: "APPROVED", commitOID: "a", submittedAt: t0)
        let result = plan([event("rr", .reviewRequested), event("head:b", prID: "PR_2", .newCommits)], [commented, accepted], [after, approved, comments])
        XCTAssertEqual(Set(result.auto.map(\.automation.id)), [after.id, approved.id])
        // A waiting run whose link was removed starts too, whatever the old session does.
        let w = WaitingRun(automationID: approved.id, event: event("head:b", prID: "PR_2", .newCommits), sessionID: "gone", since: t0.addingTimeInterval(120))
        XCTAssertEqual(resume([w], running: ["gone"], prs: [accepted], automations: [approved]).start.count, 1)
    }

    func testAWaitingRunSaysTheLinkIsGone() {
        var a = rule(mode: .auto)
        a.sessionID = Automation.linkedSession
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "gone", since: t0.addingTimeInterval(120))
        XCTAssertEqual(resume([w], automations: [a]).dropped.map(\.1), ["the pull request has no linked session any more"])
    }

    func testAStartedWaitingRunClaimsItsPullRequestInThisPollsPlan() {
        let a = rule([.comment], mode: .auto)
        let started = AutomationMatcher.Match(automation: a, pr: pr(), event: event("IC_1"))
        let result = AutomationMatcher.plan(events: [event("IC_2", at: t0.addingTimeInterval(90))], prs: ["PR_1": pr()], automations: [a], runs: [],
                                            settingsEnabled: true, paused: false, accounts: [account], now: t0.addingTimeInterval(120), started: [started])
        XCTAssertTrue(result.auto.isEmpty && result.offers.isEmpty && result.queued.isEmpty)
        XCTAssertEqual(plan([event("IC_2", at: t0.addingTimeInterval(90))], [pr()], [a]).auto.count, 1, "without it, IC_2 would start a second run")
    }

    func testWaitingRunDropsWhenItRanAlreadyOrIsTooOld() {
        let a = rule(mode: .auto)
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "sess-1", since: t0.addingTimeInterval(120))
        // The user clicked the offer (or a later event ran it) after it started waiting.
        let clicked = RunRecord(automationID: a.id, prID: "PR_1", eventID: "manual:x", at: t0.addingTimeInterval(200), ok: true, detail: "")
        XCTAssertEqual(resume([w], automations: [a], runs: [clicked]).dropped.map(\.1), ["it ran on this pull request since"])
        // Already ran for this very event.
        let same = RunRecord(automationID: a.id, prID: "PR_1", eventID: "IC_1", at: t0, ok: true, detail: "")
        XCTAssertEqual(resume([w], automations: [a], runs: [same]).dropped.count, 1)
        // A day of waiting is enough, running or not.
        XCTAssertEqual(resume([w], running: ["sess-1"], automations: [a], now: w.since.addingTimeInterval(AutomationMatcher.waitLimit)).dropped.count, 1)
        // The rule was turned off.
        var off = a
        off.enabled = false
        XCTAssertEqual(resume([w], automations: [off]).dropped.count, 1)
    }

    func testWaitingRunKeepsInsideTheCooldown() {
        let a = rule(mode: .auto)
        let w = WaitingRun(automationID: a.id, event: event(), sessionID: "sess-1", since: t0.addingTimeInterval(120))
        let earlier = RunRecord(automationID: a.id, prID: "PR_1", eventID: "IC_0", at: t0.addingTimeInterval(100), ok: true, detail: "")
        let now = earlier.at.addingTimeInterval(AutomationMatcher.cooldown - 1)
        XCTAssertEqual(resume([w], automations: [a], runs: [earlier], now: now).keep.map(\.why), ["cooldown"])
        XCTAssertEqual(resume([w], automations: [a], runs: [earlier], now: now.addingTimeInterval(2)).start.count, 1)
    }

    func testWaitingRunsKeepTheNewestPerAutomationAndPullRequestAndSurviveSaveAndLoad() throws {
        let id = UUID()
        let first = WaitingRun(automationID: id, event: event("IC_1"), sessionID: "s", since: t0)
        let second = WaitingRun(automationID: id, event: event("IC_2"), sessionID: "s", since: t0.addingTimeInterval(60))
        let other = WaitingRun(automationID: id, event: event("IC_3", prID: "PR_2"), sessionID: "s", since: t0)
        XCTAssertEqual(WaitingRun.adding(second, to: [first, other]), [other, second])
        var file = AutomationFile()
        file.waitingRuns = [other, second]
        let decoded = try JSONDecoder().decode(AutomationFile.self, from: JSONEncoder().encode(file))
        XCTAssertEqual(decoded.waitingRuns, file.waitingRuns)
    }

    func testOneMatchPerAutomationAndPullRequest() {
        let result = plan([event("IC_1"), event("IC_2", at: t0.addingTimeInterval(90))], [pr()], [rule(mode: .auto)])
        XCTAssertEqual(result.auto.map(\.event.id), ["IC_2"])  // the newest
        XCTAssertTrue(result.offers.isEmpty)
    }

    func testAskModeOffersAndSkipsCooldown() {
        let a = rule()
        let recent = RunRecord(automationID: a.id, prID: "PR_1", eventID: "old", at: t0.addingTimeInterval(100), ok: true, detail: "")
        let result = plan([event()], [pr()], [a], runs: [recent])
        XCTAssertEqual(result.offers.count, 1)
        XCTAssertTrue(result.auto.isEmpty)
    }

    func testGatesSkip() {
        let a = rule(mode: .auto), e = [event()]
        XCTAssertEqual(plan(e, [pr()], [a]).auto.count, 1)
        XCTAssertTrue(plan(e, [pr()], [a], enabled: false).auto.isEmpty)
        XCTAssertTrue(plan(e, [pr()], [a], paused: true).auto.isEmpty)
        var muted = pr(), hidden = pr(), snoozed = pr()
        muted.muted = true
        hidden.hidden = true
        snoozed.snoozedUntil = t0.addingTimeInterval(3600)
        for p in [muted, hidden, snoozed] { XCTAssertTrue(plan(e, [p], [a]).auto.isEmpty) }
        var disabledAccount = account
        disabledAccount.enabled = false
        XCTAssertTrue(plan(e, [pr()], [a], accounts: [disabledAccount]).auto.isEmpty)
        XCTAssertTrue(plan(e, [pr()], [a], accounts: []).auto.isEmpty)
        var expired = hook()
        expired.mode = .auto
        expired.expiresAt = t0
        XCTAssertTrue(plan(e, [pr()], [expired]).auto.isEmpty)
    }

    /// A muted repository's items are muted items: no automatic run and no offer, rules and hooks alike.
    func testMutedRepositoryStartsNothing() {
        var state = TrackedState()
        state.prs["PR_1"] = pr()
        RepoMute.mute(["octo-org/widgets"], in: &state)
        let muted = state.prs["PR_1"]!, e = [event()]
        var hookAuto = hook()
        hookAuto.mode = .auto
        for a in [rule(mode: .auto), rule(mode: .ask), hookAuto, hook()] {
            let result = plan(e, [muted], [a])
            XCTAssertTrue(result.auto.isEmpty && result.offers.isEmpty)
            XCTAssertFalse(plan(e, [pr()], [a]).auto.isEmpty && plan(e, [pr()], [a]).offers.isEmpty, "unmuted: it would")
        }
    }

    // MARK: Linked sessions

    func testLinkedSessionNeedsALink() {
        var linkedRule = rule(), linkedHook = hook()
        linkedRule.sessionID = Automation.linkedSession
        linkedHook.sessionID = Automation.linkedSession
        let plain = rule()
        let link = SessionLink(pr: PRRef(repo: "Octo-Org/Widgets", number: 12), agent: .claude, sessionID: "s1", cwd: "/tmp", setAt: t0, source: "cli", by: "")
        let all = [linkedRule, linkedHook, plain]
        XCTAssertEqual(plan([event()], [pr()], all).offers.map(\.automation.id), [plain.id])  // no link: only the plain rule
        XCTAssertEqual(AutomationMatcher.applicable(all, pr: pr()).map(\.id), [plain.id])
        let linked = AutomationMatcher.plan(events: [event()], prs: ["PR_1": pr()], automations: all, runs: [], settingsEnabled: true, paused: false,
                                            accounts: [account], now: t0.addingTimeInterval(120), sessions: [link])
        XCTAssertEqual(Set(linked.offers.map(\.automation.id)), Set(all.map(\.id)))
        XCTAssertEqual(AutomationMatcher.applicable(all, pr: pr(), sessions: [link]).count, 3)
        XCTAssertEqual(AutomationMatcher.applicable(all, pr: pr(number: 13), sessions: [link]).map(\.id), [plain.id])  // another pull request's link
    }

    /// Handle with Agent's buttons: a panel with one event of the handler's kinds; [] = every kind (files from before the choice).
    func testHandlerEvent() {
        var handler = Automation.defaultHandler()
        XCTAssertEqual(handler.handlerEvent(in: [event("a", .comment)])?.kind, .comment)
        XCTAssertNil(handler.handlerEvent(in: [event("a", .ciPassed)]))
        XCTAssertNil(handler.handlerEvent(in: []))
        XCTAssertEqual(handler.handlerEvent(in: [event("a", .comment), event("b", .ciPassed), event("c", .merged)])?.id, "a")  // the matching one
        XCTAssertEqual(handler.handlerEvent(in: [event("a", .comment), event("b", .ciFailed)])?.id, "b")  // the last matching one
        XCTAssertEqual(handler.handlerEvent(in: [event("a", .reviewReminder)])?.kind, .reviewReminder)  // follows reviewRequested
        handler.kinds = [.ciFailed]
        XCTAssertNil(handler.handlerEvent(in: [event("a", .comment), event("b", .reviewReminder)]))
        handler.kinds = []
        XCTAssertEqual(handler.handlerEvent(in: [event("a", .ciPassed), event("b", .merged)])?.id, "b")
    }
}
