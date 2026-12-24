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
