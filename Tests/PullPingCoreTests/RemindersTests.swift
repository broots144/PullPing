import XCTest
@testable import PullPingCore

final class RemindersTests: XCTestCase {
    let settings = AppSettings()  // 60 min

    func requested(at: Date = t0) -> TrackedPR {
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0.addingTimeInterval(-7200))
        pr.roles = [.reviewRequested]
        pr.events = [PREvent(id: "rr", prID: "PR_1", kind: .reviewRequested, actor: "bob", at: at, summary: "", url: nil, isOwn: false)]
        return pr
    }

    func testFirstReminderComesOneIntervalAfterTheRequest() {
        XCTAssertEqual(Reminders.nextReminder(pr: requested(), settings: settings, now: t0), t0.addingTimeInterval(3600))
        var pr = requested()
        pr.events = []
        pr.firstTrackedAt = t0
        XCTAssertEqual(Reminders.nextReminder(pr: pr, settings: settings, now: t0), t0.addingTimeInterval(3600))  // no request event: from tracking start
    }

    func testRepeatsFromLastReminder() {
        var pr = requested()
        pr.lastReminderAt = t0.addingTimeInterval(3600)
        XCTAssertEqual(Reminders.nextReminder(pr: pr, settings: settings, now: t0), t0.addingTimeInterval(7200))
    }

    func testReRequestAfterLastReminderRestartsTheInterval() {
        var pr = requested(at: t0.addingTimeInterval(86_400))  // re-requested a day after the last reminder
        pr.lastReminderAt = t0
        let now = t0.addingTimeInterval(86_400 + 30)
        XCTAssertEqual(Reminders.nextReminder(pr: pr, settings: settings, now: now), t0.addingTimeInterval(86_400 + 3600))
    }

    // MARK: The author's turn

    func after(_ minutes: Double) -> Date { t0.addingTimeInterval(minutes * 60) }

    func said(_ kind: EventKind, by actor: String, at: Date, bot: Bool = false) -> PREvent {
        var e = PREvent(id: "\(kind)\(at)", prID: "PR_1", kind: kind, actor: actor, at: at, summary: "", url: nil, isOwn: actor == me)
        if bot { e.bot = true }
        return e
    }

    /// Requested at `t0` by the author bob; I asked a question 10 minutes later; then `events`.
    func asked(_ events: PREvent...) -> TrackedPR {
        var pr = requested()
        (pr.authorLogin, pr.headOID) = ("bob", "a1")
        pr.events += [said(.comment, by: me, at: after(10))] + events
        return pr
    }

    func reminder(_ pr: TrackedPR, _ r: (automations: [Automation], runs: [RunRecord]) = ([], [])) -> Date? {
        Reminders.nextReminder(pr: pr, settings: settings, now: t0, automations: r.automations, runs: r.runs, me: me.uppercased())
    }

    func testNoReminderWhileTheAuthorOwesAnAnswer() {
        XCTAssertNil(reminder(asked()), "a question, then silence")
        XCTAssertEqual(Attention.bucket(asked()), .review, "it stays in Needs Me")
        XCTAssertNil(reminder(asked(), review(at: after(5))), "no daily one either")
        XCTAssertFalse(Reminders.isDue(pr: asked(), settings: settings, polledAt: after(10_000), now: after(10_000), me: me))
        XCTAssertNil(reminder(asked(said(.comment, by: "carol", at: after(20)), said(.reviewApproved, by: "carol", at: after(21)))), "another reviewer")
        XCTAssertNil(reminder(asked(said(.comment, by: "helper", at: after(20), bot: true), said(.ciFailed, by: "CI", at: after(21), bot: true))), "a bot")
        var reviewed = requested()
        reviewed.authorLogin = "bob"
        reviewed.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: after(10))
        XCTAssertNil(reminder(reviewed), "a review counts like a comment")
    }

    func testRemindersComeBackOneIntervalAfterTheAuthorsMove() {
        for kind in [EventKind.comment, .mentioned, .reviewCommented] {
            XCTAssertEqual(reminder(asked(said(kind, by: "Bob", at: after(200)))), after(260), "\(kind)")
        }
        for kind in [EventKind.newCommits, .reviewRequested, .readyForReview] {
            XCTAssertEqual(reminder(asked(said(kind, by: "dave", at: after(200)))), after(260), "\(kind)")
        }
        // Several answers don't put it off; my own answer after them makes it the author's turn again.
        XCTAssertEqual(reminder(asked(said(.comment, by: "bob", at: after(200)), said(.newCommits, by: "bob", at: after(230)))), after(260))
        XCTAssertNil(reminder(asked(said(.comment, by: "bob", at: after(200)), said(.reviewCommented, by: me, at: after(230)))))
        // It repeats as usual from then on.
        var pr = asked(said(.comment, by: "bob", at: after(200)))
        pr.lastReminderAt = after(260)
        XCTAssertEqual(reminder(pr), after(320))
    }

    func testRemindersAreUnchangedWithoutTheDates() {
        let usual = t0.addingTimeInterval(3600)
        XCTAssertEqual(Reminders.nextReminder(pr: asked(), settings: settings, now: t0), usual, "no login")
        var pr = requested()
        pr.authorLogin = "bob"
        XCTAssertEqual(reminder(pr), usual, "I wrote nothing")
        pr.myReview = MyReview(state: "COMMENTED", commitOID: nil, submittedAt: nil)
        XCTAssertEqual(reminder(pr), usual, "a review without a date")
        // Written before tracking began: a commit in between is not stored.
        pr.myReview = MyReview(state: "COMMENTED", commitOID: "a1", submittedAt: pr.firstTrackedAt.addingTimeInterval(-60))
        pr.events = []
        XCTAssertEqual(reminder(pr), pr.firstTrackedAt.addingTimeInterval(3600))
        // The stored events are full and start after what I wrote: an answer may have been dropped.
        pr.myReview?.submittedAt = after(10)
        pr.events = (0..<EventEngine.eventCap).map { said(.ciPassed, by: "CI", at: after(20 + Double($0)), bot: true) }
        XCTAssertNotNil(reminder(pr))
    }

    // MARK: After an automatic review

    /// A review rule's run on `pr`, started `at` with `head`.
    func review(_ kinds: Set<EventKind> = [.newCommits], at: Date, head: String? = "a1", ok: Bool = true, action: BackgroundAction? = nil) -> (automations: [Automation], runs: [RunRecord]) {
        var rule = Automation(name: "Review", kinds: kinds, workingDirectory: "/tmp")
        rule.background = action
        return ([rule], [RunRecord(automationID: rule.id, prID: "PR_1", eventID: "e", at: at, ok: ok, detail: "", head: head)])
    }

    func next(_ pr: TrackedPR, _ r: (automations: [Automation], runs: [RunRecord])) -> Date? {
        Reminders.nextReminder(pr: pr, settings: settings, now: t0, automations: r.automations, runs: r.runs)
    }

    func testAReviewOfTheHeadSlowsRemindersToOneADay() {
        var pr = requested()
        pr.headOID = "a1"
        let ran = t0.addingTimeInterval(600), day = Reminders.reviewedInterval
        XCTAssertEqual(next(pr, review(at: ran)), ran.addingTimeInterval(day))
        // The run may have died: a reminder still comes, once a day.
        pr.lastReminderAt = ran.addingTimeInterval(day)
        XCTAssertEqual(next(pr, review(at: ran)), ran.addingTimeInterval(2 * day))
        pr.lastReminderAt = nil
        let hour = t0.addingTimeInterval(3600)
        for (what, r) in [("failed to start", review(at: ran, ok: false)), ("another head", review(at: ran, head: "b2")),
                          ("not a review rule", review([.comment], at: ran)), ("a background draft waits on me", review(at: ran, action: .review)),
                          ("the rule is gone", (automations: [], runs: review(at: ran).runs))] {
            XCTAssertEqual(next(pr, r), hour, what)
        }
    }

    /// Runs recorded before heads were kept have no head: any later push, also my own agent's or a bot's, ends the quiet.
    func testARunWithoutAHeadCoversUntilAPush() {
        var pr = requested()
        pr.headOID = "a1"
        let ran = t0.addingTimeInterval(600), old = review(at: ran, head: nil)
        XCTAssertEqual(next(pr, old), ran.addingTimeInterval(Reminders.reviewedInterval))
        pr.events.append(PREvent(id: "head", prID: "PR_1", kind: .newCommits, actor: "bot", at: ran.addingTimeInterval(60), summary: "", url: nil, isOwn: true))
        XCTAssertEqual(next(pr, old), t0.addingTimeInterval(3600))
    }

    func testAPushARequestOrACommentAfterTheReviewBringsRemindersBack() {
        var pr = requested()
        pr.headOID = "a1"
        pr.lastReminderAt = t0
        let r = review(at: t0.addingTimeInterval(600)), later = t0.addingTimeInterval(7200)
        func add(_ kind: EventKind, head: String = "a1", own: Bool = false, bot: Bool? = nil) -> TrackedPR {
            var pr = pr, e = PREvent(id: "new", prID: "PR_1", kind: kind, actor: "bob", at: later, summary: "", url: nil, isOwn: own)
            e.bot = bot
            pr.events.append(e)
            pr.headOID = head
            return pr
        }
        let back = later.addingTimeInterval(3600), quiet = t0.addingTimeInterval(600 + Reminders.reviewedInterval)
        XCTAssertEqual(next(add(.newCommits, head: "b2"), r), back)
        for kind: EventKind in [.reviewRequested, .comment, .mentioned, .reviewCommented] { XCTAssertEqual(next(add(kind), r), back, "\(kind)") }
        XCTAssertEqual(next(add(.comment, own: true), r), quiet, "my own (the agent's) comment")
        XCTAssertEqual(next(add(.comment, bot: true), r), quiet, "a bot's comment")
        XCTAssertEqual(next(add(.ciPassed), r), quiet)
    }

    func testStops() {
        var off = settings
        off.reminderMinutes = 0
        XCTAssertNil(Reminders.nextReminder(pr: requested(), settings: off, now: t0))
        var pr = requested()
        pr.roles = [.reviewer]
        XCTAssertNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0), "request gone")
        pr = requested(); pr.isDraft = true
        XCTAssertNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0), "draft")
        pr = requested(); pr.state = .closed
        XCTAssertNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0), "closed")
        pr = requested(); pr.muted = true
        XCTAssertNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0), "muted")
        pr = requested(); pr.snoozedUntil = t0.addingTimeInterval(60)
        XCTAssertNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0), "snoozed")
        XCTAssertNotNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0.addingTimeInterval(61)), "snooze over")
    }

    /// Approved 288 s before the reminder, on state from the poll before the approval. Due only right after a poll.
    func testDueOnlyOnFreshlyPolledState() {
        let now = t0.addingTimeInterval(3600)  // one interval after the request: due
        XCTAssertFalse(Reminders.isDue(pr: requested(), settings: settings, polledAt: now.addingTimeInterval(-288), now: now), "stale")
        XCTAssertFalse(Reminders.isDue(pr: requested(), settings: settings, polledAt: nil, now: now), "never polled")
        XCTAssertTrue(Reminders.isDue(pr: requested(), settings: settings, polledAt: now.addingTimeInterval(-20), now: now))
        XCTAssertFalse(Reminders.isDue(pr: requested(), settings: settings, polledAt: now, now: now.addingTimeInterval(-60)), "not due yet")
    }

    /// An open panel after the poll that saw my approval: the request, reminder and push ask nothing; a mention still does.
    func testStillAskingAfterApproval() {
        func event(_ id: String, _ kind: EventKind) -> PREvent { PREvent(id: id, prID: "PR_1", kind: kind, actor: "bob", at: t0, summary: "", url: nil, isOwn: false) }
        let panel = [event("rr", .reviewRequested), event("head:h2", .newCommits), event("reminder", .reviewReminder)]
        var pr = requested()
        XCTAssertEqual(Notify.stillAsking(panel, pr: pr).map(\.id), ["rr", "reminder"], "still requested: push asks nothing new")
        pr.roles = [.reviewer]
        pr.headOID = "h2"
        pr.myReview = MyReview(state: "APPROVED", commitOID: "h2", submittedAt: t0)
        XCTAssertEqual(Notify.stillAsking(panel, pr: pr), [], "approved")
        XCTAssertEqual(Notify.stillAsking(panel + [event("m", .mentioned)], pr: pr).map(\.id), ["m"])
        pr = requested()
        pr.state = .merged
        XCTAssertEqual(Notify.stillAsking(panel, pr: pr), [], "merged")
    }

    func testReminderEvent() {
        let event = Reminders.event(for: requested(), now: t0)
        XCTAssertEqual(event.id, "reminder:\(iso(t0))")
        XCTAssertEqual(event.kind, .reviewReminder)
        XCTAssertFalse(event.isOwn)
        XCTAssertEqual(event.summary, "Still waiting on your review (requested 0 min ago)")
        XCTAssertEqual(Reminders.event(for: requested(), now: t0.addingTimeInterval(3 * 3600 + 600)).summary,
                       "Still waiting on your review (requested 3 h ago)")
    }

    /// 0.7.0: also while a re-review waits (updated after my change request, no re-request), and team requests only while
    /// their style isn't Off.
    func testReReviewAndTeamScope() {
        var pr = requested()
        pr.roles = [.reviewer]
        pr.headOID = "h2"
        pr.myReview = MyReview(state: "CHANGES_REQUESTED", commitOID: "h1", submittedAt: t0.addingTimeInterval(-600))
        pr.events = [PREvent(id: "head:h2", prID: "PR_1", kind: .newCommits, actor: "bob", at: t0, summary: "", url: nil, isOwn: false)]
        XCTAssertEqual(Reminders.nextReminder(pr: pr, settings: settings, now: t0), t0.addingTimeInterval(3600))  // from the push
        XCTAssertEqual(Reminders.event(for: pr, now: t0).summary, "Still waiting on your re-review")
        pr.myReview?.state = "APPROVED"
        XCTAssertNil(Reminders.nextReminder(pr: pr, settings: settings, now: t0), "approved, they pushed: not my turn")

        var team = requested()
        team.roles = [.teamReviewRequested]
        XCTAssertEqual(Reminders.nextReminder(pr: team, settings: settings, now: t0), t0.addingTimeInterval(3600))
        var quiet = settings
        quiet.needStyles[.teamToReview] = .off
        XCTAssertNil(Reminders.nextReminder(pr: team, settings: quiet, now: t0))
    }

    // MARK: Remind Me

    var utc: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    func testRemindOptionDates() {
        let now = t0  // 2027-01-15 08:00 UTC
        XCTAssertEqual(Remind.Option.hour1.date(from: now, calendar: utc), now.addingTimeInterval(3600))
        XCTAssertEqual(Remind.Option.hours3.date(from: now, calendar: utc), now.addingTimeInterval(3 * 3600))
        XCTAssertEqual(iso(Remind.Option.tomorrow.date(from: now, calendar: utc)), "2027-01-16T09:00:00Z")
        XCTAssertEqual(iso(Remind.Option.week.date(from: now, calendar: utc)), "2027-01-22T09:00:00Z")
        XCTAssertEqual(Remind.Option.allCases.map(\.title), ["In 1 Hour", "In 3 Hours", "Tomorrow at 9:00", "Next Week at 9:00"])
    }

    func testRemindFire() {
        var pr = requested()
        XCTAssertNil(Remind.fire(&pr, now: t0))
        pr.remindAt = t0.addingTimeInterval(60)
        let before = pr
        XCTAssertNil(Remind.fire(&pr, now: t0), "not due")
        XCTAssertEqual(pr, before)
        pr.events = (0..<50).map { PREvent(id: "e\($0)", prID: "PR_1", kind: .comment, actor: "bob", at: t0, summary: "", url: nil, isOwn: false) }
        let event = try! XCTUnwrap(Remind.fire(&pr, now: t0.addingTimeInterval(90)))
        XCTAssertEqual(event.kind, .reminder)
        XCTAssertTrue(event.id.hasPrefix("remind:"))
        XCTAssertFalse(event.isOwn)
        XCTAssertEqual(event.at, t0.addingTimeInterval(90))
        XCTAssertNil(pr.remindAt)
        XCTAssertEqual(pr.events.count, 50, "event cap held")
        XCTAssertEqual(pr.events.last, event)
    }

    func testRemindLabel() {
        let now = t0, en = Locale(identifier: "en_US")
        func label(_ date: Date) -> String {
            Remind.label(date, now: now, calendar: utc, locale: en).replacingOccurrences(of: "\u{202F}", with: " ")
        }
        XCTAssertEqual(label(now.addingTimeInterval(7 * 3600)), "Today, 3:00 PM")
        XCTAssertEqual(label(Remind.Option.tomorrow.date(from: now, calendar: utc)), "Tomorrow, 9:00 AM")
        XCTAssertEqual(label(now.addingTimeInterval(3 * 86_400 + 3600)), "Mon, 9:00 AM")
        XCTAssertEqual(label(Remind.Option.week.date(from: now, calendar: utc)), "Jan 22, 9:00 AM")
    }

    /// A pop-up snoozed from the pop-up comes back once, with what it showed, when `snoozedUntil` passes; state files from
    /// before the field still load.
    func testSnoozeBack() throws {
        var pr = TrackedPR(id: "P", accountID: UUID(), firstTrackedAt: t0)
        XCTAssertNil(Remind.snoozeBack(&pr, now: t0), "none set")
        let shown = PREvent(id: "E1", prID: "P", kind: .mentioned, actor: "sam", at: t0, summary: "@dana look", url: nil, isOwn: false)
        pr.snoozedUntil = t0.addingTimeInterval(3600)
        pr.snoozedPopup = SnoozedPopup(at: t0, events: [shown])
        XCTAssertNil(Remind.snoozeBack(&pr, now: t0.addingTimeInterval(3599)), "not yet")
        let back = Remind.snoozeBack(&pr, now: t0.addingTimeInterval(3600))
        XCTAssertEqual(back?.events, [shown])
        XCTAssertEqual(back?.at, t0)
        XCTAssertNil(pr.snoozedPopup)
        XCTAssertNil(Remind.snoozeBack(&pr, now: t0.addingTimeInterval(7200)), "once")
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(pr)) as! [String: Any]
        json["snoozedPopup"] = nil
        XCTAssertNoThrow(try JSONDecoder().decode(TrackedPR.self, from: JSONSerialization.data(withJSONObject: json)))
    }
}
