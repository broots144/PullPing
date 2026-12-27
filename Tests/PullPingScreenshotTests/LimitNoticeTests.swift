import XCTest
@testable import PullPing
@testable import PullPingCore

/// The notice for an automatic run that its rule's runs per pull request stopped, and the head commit on run records.
@MainActor
final class LimitNoticeTests: StoreQACase {
    func report(_ store: Store, _ id: String) -> PollReport {
        let event = PREvent(id: id, prID: Self.prID, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        return PollReport(results: [:], events: [event], startedAt: Date(), finishedAt: Date(), offline: false)
    }

    func testTwoStoppedRunsGiveOneNoticeAndRunAnywayStartsOne() async {
        var a = rule("Review")
        a.maxRunsPerPR = 1
        let store = makeStore { file in
            file.automations = [a]
            file.runs = [RunRecord(automationID: a.id, prID: Self.prID, eventID: "old", at: Date(timeIntervalSinceNow: -3600), ok: true, detail: "")]
        }
        var notices: [(title: String, text: String, actions: [PanelAction])] = []
        store.limitSink = { notices.append(($0, $1, $2)) }
        store.mutate { $0.prs[Self.prID]?.headOID = "a1" }
        // A review offer panel of the event itself is not under test.
        store.settings.needStyles[.toReview] = .off
        await store.handle(report(store, "rr1"))
        await store.handle(report(store, "rr2"))
        XCTAssertEqual(notices.map(\.title), ["Review reached its limit"])
        XCTAssertTrue(notices[0].text.contains("already ran 1 time on this pull request"), notices[0].text)
        XCTAssertEqual(notices[0].actions.map(\.title), ["Run Anyway", "Open Settings"])
        XCTAssertTrue(notices[0].text.contains("the limit of this rule. Change Runs per pull request in Settings › Rules."), notices[0].text)
        XCTAssertEqual(captured.plans.count, 0)

        let plans = await capture(store) { notices[0].actions[0].run() }
        XCTAssertEqual(plans.count, 1)
        let run = store.automationStore.load().runs.last
        XCTAssertEqual(run?.eventID, "rr1")
        XCTAssertEqual(run?.head, "a1")
        assertNoFailures()
        await store.handle(report(store, "rr3"))
        XCTAssertEqual(notices.count, 1, "no second notice after Run Anyway")
    }

    /// The rule follows the default: the notice and the Activity line say so, and its button goes to Automations › Limits.
    func testTheNoticeSaysWhenTheDefaultStoppedIt() async {
        let a = rule("Review")
        let store = makeStore { file in
            file.automations = [a]
            file.setLimit(.maxRunsPerPR, 2)
            file.runs = [1, 2].map { RunRecord(automationID: a.id, prID: Self.prID, eventID: "old\($0)", at: Date(timeIntervalSinceNow: -3600), ok: true, detail: "") }
        }
        var notices: [String] = []
        store.limitSink = { _, text, _ in notices.append(text) }
        store.settings.needStyles[.toReview] = .off
        await store.handle(report(store, "rr1"))
        XCTAssertEqual(notices.count, 1)
        XCTAssertTrue(notices[0].contains("already ran 2 times on this pull request, the default for all rules. Change Runs per pull request in Settings › Automations."), notices.first ?? "")
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.activity.compactMap(\.error).filter { $0.contains("not started") }, ["not started: it already ran 2 times on this pull request (Runs per pull request: the default)"])
        XCTAssertEqual(captured.plans.count, 0)
        // A higher default lets the next one start; no rule was touched.
        store.mutateAutomationFile { $0.setLimit(.maxRunsPerPR, 5) }
        let plans = await capture(store) { Task { await store.handle(self.report(store, "rr2")) } }
        XCTAssertEqual(plans.count, 1)
        XCTAssertNil(store.automationStore.load().automations[0].maxRunsPerPR)
    }

    /// Clicks have no limit until Handle with Agent gets one; then the click says so and starts nothing.
    func testHandleWithAgentsOwnLimit() async {
        let store = makeStore { file in
            file.handler.enabled = true
            file.setLimit(.maxRunsPerPR, 1)
            file.runs = [1, 2].map { RunRecord(automationID: Automation.handlerID, prID: Self.prID, eventID: "manual:\($0)", at: Date(timeIntervalSinceNow: -3600), ok: true, detail: "") }
        }
        let plans = await capture(store) { store.runHandler(prID: Self.prID, mode: .new, event: nil) }
        XCTAssertEqual(plans.count, 1)
        store.clickedRuns = [:]
        store.mutateAutomationFile { $0.handler.setOwn(.maxRunsPerPR, 2) }
        var failures: [String] = []
        store.failureSink = { failures.append("\($0): \($1)") }
        store.runHandler(prID: Self.prID, mode: .new, event: nil)
        XCTAssertEqual(failures, ["Handle with Agent didn't run: Already ran 2 times on this pull request (Runs per pull request: Handle with Agent)"])
        XCTAssertEqual(captured.plans.count, 1)
    }

    /// The editor: a new rule follows the default, a changed default is no conflict, and a number out of range is not saved.
    func testTheRuleEditorFollowsTheDefaultOrKeepsItsOwn() throws {
        let store = makeStore { _ in }, editing = RuleEditing()
        editing.add()
        let id = try XCTUnwrap(editing.selected)
        var draft = try XCTUnwrap(editing.draft(id, in: store))
        (draft.rule.name, draft.rule.kinds) = ("New", [.comment])
        editing.edit(draft)
        XCTAssertTrue(editing.save(id, in: store))
        XCTAssertNil(store.rules[0].maxRunsPerPR)
        XCTAssertEqual(store.rules[0].limit(.maxRunsPerPR), 10)

        draft = try XCTUnwrap(editing.draft(id, in: store))
        draft.rule.setOwn(.minutesBetweenRuns, 0)
        XCTAssertFalse(draft.valid)
        draft.rule.setOwn(.minutesBetweenRuns, 7)
        XCTAssertTrue(draft.valid)
        editing.edit(draft)
        store.mutateAutomationFile { $0.setLimit(.maxRunsPerPR, 4) }
        XCTAssertTrue(editing.save(id, in: store), "the default changed, the rule did not")
        XCTAssertEqual([store.rules[0].limit(.maxRunsPerPR), store.rules[0].limit(.minutesBetweenRuns)], [4, 7])
        XCTAssertEqual(store.rules[0].shownLimits, [.maxRunsPerPR, .minutesBetweenRuns, .hoursWaiting])
        XCTAssertEqual(store.handler.shownLimits, [.maxRunsPerPR, .hoursWaiting, .backgroundMinutes])
    }

    /// A push minutes after a run: one Activity line that says until when it waits, then one run, once.
    func testARunHeldByTheCooldownSaysSoAndStartsOnce() async {
        let a = rule("Review"), ran = Date(timeIntervalSinceNow: -300)
        let store = makeStore { file in
            file.automations = [a]
            file.runs = [RunRecord(automationID: a.id, prID: Self.prID, eventID: "old", at: ran, ok: true, detail: "", head: "a1")]
        }
        store.mutate { $0.prs[Self.prID]?.headOID = "b2" }
        store.settings.needStyles[.toReview] = .off
        func lines() async -> [String] {
            store.activityLog.flush()
            try? await Task.sleep(for: .milliseconds(50))  // the log hands its entries back on the main queue
            return store.activity.compactMap(\.error).filter { $0.contains("waits until") || $0.contains("dropped") || $0.contains("not started") }
        }
        let nothing = PollReport(results: [:], events: [], startedAt: Date(), finishedAt: Date(), offline: false)
        await store.handle(report(store, "rr1"))
        await store.handle(report(store, "rr2"))
        await store.handle(nothing)
        let until = ran.addingTimeInterval(600).formatted(date: .omitted, time: .shortened)
        let line = "waits until \(until): this rule ran here less than 10 minutes ago"
        let held = await lines()
        XCTAssertEqual(held, [line, line], "one per event, none dropped")
        XCTAssertEqual(store.automationStore.load().queuedRuns.map(\.event.id), ["rr2"])
        XCTAssertEqual(captured.plans.count, 0)

        store.mutateAutomationFile { $0.runs[0].at = Date(timeIntervalSinceNow: -660) }
        let plans = await capture(store) { Task { await store.handle(nothing) } }
        XCTAssertEqual(plans.count, 1)
        await store.handle(nothing)
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertTrue(store.automationStore.load().queuedRuns.isEmpty)
        let after = await lines()
        XCTAssertEqual(after.count, 2, "no dropped line for the one that started")
        assertNoFailures()
    }

    /// Every pull request fails for the same reason: a line for each, one notice.
    func testFailedStartsGiveOneNoticeForOneErrorAndRunAnywayStartsOne() async {
        let a = rule("Review")
        let store = makeStore { $0.automations = [a] }
        var other = pr(store)
        other = TrackedPR(id: "PR_other", accountID: other.accountID, firstTrackedAt: Date())
        (other.repo, other.number, other.headOID, other.roles) = (pr(store).repo, 999, "a1", pr(store).roles)
        store.mutate { $0.prs[Self.prID]?.headOID = "a1"; $0.prs[other.id] = other }
        store.mutateAutomationFile { file in
            file.runs = [Self.prID, other.id].flatMap { id in
                (1...3).map { RunRecord(automationID: a.id, prID: id, eventID: "f\($0)", at: Date(timeIntervalSinceNow: -3600), ok: false, detail: "Ghostex did not answer", head: "a1") }
            }
        }
        var notices: [(title: String, text: String, actions: [PanelAction])] = []
        store.limitSink = { notices.append(($0, $1, $2)) }
        store.settings.needStyles[.toReview] = .off
        let events = [Self.prID, other.id].map { PREvent(id: "rr", prID: $0, kind: .reviewRequested, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false) }
        await store.handle(PollReport(results: [:], events: events, startedAt: Date(), finishedAt: Date(), offline: false))
        await store.handle(report(store, "rr2"))
        XCTAssertEqual(notices.map(\.title), ["Review can't start"])
        XCTAssertTrue(notices[0].text.contains("3 starts failed, the last with: Ghostex did not answer"), notices[0].text)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.activity.compactMap(\.error).filter { $0.hasPrefix("not started: 3 starts failed here") }.count, 3)
        XCTAssertEqual(captured.plans.count, 0)
        let plans = await capture(store) { notices[0].actions[0].run() }
        XCTAssertEqual(plans.count, 1)
        assertNoFailures()
    }

    /// The push waits for the first review; nothing posted 30 minutes later, its rule runs again once.
    func testAPushDuringTheFirstReviewWaitsThirtyMinutes() async {
        let review = rule("Review")
        var again = rule("Re-review", linked: true)
        (again.kinds, again.myReview) = ([.newCommits], .notApproved)
        let ran = Date(timeIntervalSinceNow: -1200)
        let store = makeStore { file in
            file.automations = [review, again]
            file.runs = [RunRecord(automationID: review.id, prID: Self.prID, eventID: "old", at: ran, ok: true, detail: "", head: "a1")]
        }
        store.mutateAutomationFile { $0.setLink(self.link(store)) }
        store.mutate { state in
            guard var p = state.prs[Self.prID] else { return }
            (p.headOID, p.myReview, p.roles, p.isDraft, p.state) = ("b2", nil, [.reviewRequested], false, .open)
            state.prs[Self.prID] = p
        }
        let push = PREvent(id: "head:b2", prID: Self.prID, kind: .newCommits, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        func poll(_ events: [PREvent] = []) async { await store.handle(PollReport(results: [:], events: events, startedAt: Date(), finishedAt: Date(), offline: false)) }
        await poll([push])
        await poll()
        XCTAssertEqual(store.automationStore.load().queuedRuns.map(\.event.id), ["head:b2"])
        XCTAssertNotNil(store.automationStore.load().queuedRuns.first?.headsUp)
        XCTAssertEqual(captured.plans.count, 0)
        store.mutateAutomationFile {
            ($0.queuedRuns[0].firstReview, $0.queuedRuns[0].headsUp) = (Date(timeIntervalSinceNow: -1900), Date(timeIntervalSinceNow: -1850))
        }
        let plans = await capture(store) { Task { await poll() } }
        XCTAssertEqual(plans.count, 1)
        await poll()
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(store.automationStore.load().runs.last?.automationID, review.id)
        XCTAssertTrue(store.automationStore.load().queuedRuns.isEmpty)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        let lines = store.activity.compactMap(\.error).filter { $0.contains("waits") || $0.contains("dropped") || $0.contains("not started") }
        XCTAssertEqual(lines, ["waits for the first review here to end, 24 hours at most"])
        assertNoFailures()
    }

    /// A push nobody handled, 31 minutes ago: one line, one run, once.
    func testAMissedRunIsCaughtUpOnce() async {
        let a = rule("Review")
        let store = makeStore { $0.automations = [a] }
        store.mutate { state in
            state.prs = state.prs.filter { $0.key == Self.prID }
            guard var p = state.prs[Self.prID] else { return }
            (p.headOID, p.myReview, p.roles, p.isDraft, p.state, p.muted, p.hidden, p.snoozedUntil) = ("b2", nil, [.reviewRequested], false, .open, false, false, nil)
            state.prs[Self.prID] = p
        }
        let nothing = PollReport(results: [:], events: [], startedAt: Date(), finishedAt: Date(), offline: false)
        await store.handle(nothing)
        XCTAssertEqual(store.automationStore.load().heads?[Self.prID]?.done, true, "the first check starts nothing old")
        store.mutateAutomationFile { $0.heads?[Self.prID] = SeenHead(oid: "b2", since: Date(timeIntervalSinceNow: -1860), done: false) }
        let plans = await capture(store) { Task { await store.handle(nothing) } }
        XCTAssertEqual(plans.count, 1)
        await store.handle(nothing)
        XCTAssertEqual(captured.plans.count, 1)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(store.activity.compactMap(\.error).filter { $0.contains("missed earlier") }, ["missed earlier, starting now"])
        assertNoFailures()
    }

    func testAStackRunRecordsEachPullRequestsHead() async {
        let a = rule("Review")
        let store = makeStore { $0.automations = [a] }
        var other = TrackedPR(id: "PR_other", accountID: pr(store).accountID, firstTrackedAt: Date())
        (other.repo, other.number, other.headOID) = (pr(store).repo, 999, "b2")
        store.mutate { $0.prs[Self.prID]?.headOID = "a1"; $0.prs[other.id] = other }
        let event = report(store, "rr1").events[0]
        _ = await capture(store, runs: 2) {
            store.run(a, prID: Self.prID, event: event, auto: true, also: [AutomationMatcher.Match(automation: a, pr: other, event: event)])
        }
        XCTAssertEqual(store.automationStore.load().runs.suffix(2).map(\.head), ["a1", "b2"])
        // Both pull requests count as reviewed at their head: the next reminder is a day away.
        for id in [Self.prID, other.id] {
            var pr = store.tracked.prs[id]!
            (pr.roles, pr.events, pr.isDraft, pr.state, pr.muted, pr.snoozedUntil) = ([.reviewRequested], [], false, .open, false, nil)
            let file = store.automationStore.load(), now = Date()
            let next = Reminders.nextReminder(pr: pr, settings: AppSettings(), now: now, automations: file.automations, runs: file.runs)
            XCTAssertGreaterThan(next ?? now, now.addingTimeInterval(23 * 3600), id)
        }
    }
}
