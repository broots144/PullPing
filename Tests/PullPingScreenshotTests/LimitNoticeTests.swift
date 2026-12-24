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
        let until = ran.addingTimeInterval(AutomationMatcher.cooldown).formatted(date: .omitted, time: .shortened)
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

    /// The push waits while the review's session works; the session gone and nothing posted, its rule runs again once.
    func testAPushDuringTheFirstReviewWaitsForItsSession() async {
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
        var state = SessionState.busy(.working)
        store.sessionStates = { ids in Dictionary(uniqueKeysWithValues: ids.map { ($0, state) }) }
        let push = PREvent(id: "head:b2", prID: Self.prID, kind: .newCommits, actor: "alice", at: Date(), summary: "", url: nil, isOwn: false)
        func poll(_ events: [PREvent] = []) async { await store.handle(PollReport(results: [:], events: events, startedAt: Date(), finishedAt: Date(), offline: false)) }
        await poll([push])
        await poll()
        XCTAssertEqual(store.automationStore.load().queuedRuns.map(\.event.id), ["head:b2"])
        XCTAssertNil(store.automationStore.load().queuedRuns.first?.idleSince)
        state = .closed
        await poll()
        XCTAssertNotNil(store.automationStore.load().queuedRuns.first?.idleSince)
        XCTAssertEqual(captured.plans.count, 0)
        store.mutateAutomationFile { $0.queuedRuns[0].idleSince = Date(timeIntervalSinceNow: -200) }
        let plans = await capture(store) { Task { await poll() } }
        XCTAssertEqual(plans.count, 1)
        await poll()
        XCTAssertEqual(captured.plans.count, 1)
        XCTAssertEqual(store.automationStore.load().runs.last?.automationID, review.id)
        XCTAssertTrue(store.automationStore.load().queuedRuns.isEmpty)
        store.activityLog.flush()
        try? await Task.sleep(for: .milliseconds(50))
        let lines = store.activity.compactMap(\.error).filter { $0.contains("waits") || $0.contains("dropped") || $0.contains("not started") }
        XCTAssertEqual(lines, ["waits for the first review here to end, a day at most"])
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
