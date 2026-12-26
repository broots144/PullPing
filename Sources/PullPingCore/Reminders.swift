import Foundation

/// Local review reminders: repeat while an open, unmuted, unsnoozed, not dismissed pull request waits on my review or re-review (bucket
/// `review` / `reReview`), or on my team's while the Team review style isn't Off.
public enum Reminders {
    /// Between reminders while an automatic review covers the pull request. A run only says that its session started, not that the
    /// review finished, so it slows reminders down and never stops them: a review that died still comes back.
    public static let reviewedInterval: TimeInterval = 24 * 3600
    /// What makes me look again after an automatic review, besides a push.
    static let asks: Set<EventKind> = [.reviewRequested, .readyForReview, .reviewDismissed, .comment, .mentioned, .reviewCommented]

    /// What I last wrote on it (a review or a comment), and the first thing since then that makes it my move: a commit, a review
    /// request (also a draft marked ready, or my review dismissed), the author's comment, review or thread reply. No `answer`: it is
    /// the author's turn. nil: I wrote nothing, or the stored events don't reach back that far. Not `Attention.bucket`, which the
    /// lists and counts use: the pull request stays in Needs Me while GitHub still asks for my review.
    static func lastWord(_ pr: TrackedPR, me: String) -> (at: Date, answer: Date?)? {
        let words: Set<EventKind> = [.comment, .mentioned, .reviewApproved, .reviewChangesRequested, .reviewCommented]
        func wrote(_ e: PREvent, _ login: String) -> Bool { words.contains(e.kind) && e.actor.lowercased() == login.lowercased() }
        let known = pr.events.count < EventEngine.eventCap ? pr.firstTrackedAt : max(pr.firstTrackedAt, pr.events.first?.at ?? .distantPast)
        guard let mine = (pr.events.filter { wrote($0, me) }.map(\.at) + [pr.myReview?.submittedAt].compactMap { $0 }).max(), mine >= known else { return nil }
        let asks: Set<EventKind> = [.newCommits, .reviewRequested, .readyForReview, .reviewDismissed]
        return (mine, pr.events.filter { $0.at >= mine && (asks.contains($0.kind) || (wrote($0, pr.authorLogin) && $0.bot != true)) }.map(\.at).min())
    }

    /// None while it is the author's turn (`lastWord`; `me`: my login on its account, nil = not known).
    /// The first reminder comes `reminderMinutes` after the request (the request itself already notified). When a review rule's
    /// newest run started at the current head commit and nobody asked again since, the next one comes `reviewedInterval` after it.
    public static func nextReminder(pr: TrackedPR, settings: AppSettings, now: Date, automations: [Automation] = [], runs: [RunRecord] = [], me: String? = nil) -> Date? {
        guard settings.reminderMinutes > 0, !pr.muted, !pr.hidden, (pr.snoozedUntil ?? .distantPast) <= now, let reason = reason(pr),
              reason != .teamToReview || settings.needStyle(.teamToReview) != .off else { return nil }
        let word = me.flatMap { lastWord(pr, me: $0) }
        if let word, word.answer == nil { return nil }
        let requestedAt = requested(pr, reason)
        let every = Double(settings.reminderMinutes) * 60
        // A re-request after the last reminder restarts the interval: no reminder right behind the new request.
        // So does the author's answer: it notified by itself.
        var from = max(pr.lastReminderAt ?? requestedAt, requestedAt, pr.firstTrackedAt, word?.answer ?? .distantPast)
        let rules = Set(automations.filter(Stacks.reviews).map(\.id))
        if !rules.isEmpty, let review = runs.filter({ $0.ok && $0.prID == pr.id && rules.contains($0.automationID) }).max(by: { $0.at < $1.at }) {
            // A bot's comment asks nothing of me.
            func newest(_ kinds: Set<EventKind>) -> Date {
                pr.events.filter { kinds.contains($0.kind) && !$0.isOwn && ($0.bot != true || $0.kind == .reviewRequested) }.map(\.at).max() ?? .distantPast
            }
            // A run from before records kept the head: covered while no push followed it.
            let atHead = review.head.map { !$0.isEmpty && $0 == pr.headOID } ?? !pr.events.contains { $0.kind == .newCommits && $0.at > review.at }
            if atHead, newest(asks) <= review.at {
                return max(pr.lastReminderAt ?? review.at, review.at).addingTimeInterval(max(every, reviewedInterval))
            }
            // After a quiet day the last reminder is long ago: what ended the quiet restarts the interval, like a re-request.
            from = max(from, newest(asks.union([.newCommits])))
        }
        return from.addingTimeInterval(every)
    }

    /// How old the stored state may be for a reminder to fire: 3 ticks of the 30 s clock after a poll.
    public static let freshness: TimeInterval = 90

    /// Due now, judged only on state the last poll refreshed ≤ `freshness` ago: older state can miss an approval made since
    /// (a reminder 5 min after approving). A failed or skipped poll waits for the next good one; nothing is lost.
    public static func isDue(pr: TrackedPR, settings: AppSettings, polledAt: Date?, now: Date, automations: [Automation] = [], runs: [RunRecord] = [], me: String? = nil) -> Bool {
        guard let polledAt, now.timeIntervalSince(polledAt) < freshness else { return false }
        return nextReminder(pr: pr, settings: settings, now: now, automations: automations, runs: runs, me: me).map { $0 <= now } ?? false
    }

    /// Not stored in `events`, never unread. The caller sets `lastReminderAt = now`.
    public static func event(for pr: TrackedPR, now: Date) -> PREvent {
        let reason = reason(pr) ?? .toReview
        let minutes = Int(now.timeIntervalSince(requested(pr, reason)) / 60)
        let summary = reason == .reReview ? "Still waiting on your re-review"
            : "Still waiting on your review (requested \(minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h") ago)"
        return PREvent(id: "reminder:\(now.ISO8601Format())", prID: pr.id, kind: .reviewReminder, actor: pr.authorLogin,
                       at: now, summary: summary, url: pr.url, isOwn: false)
    }

    public static func reason(_ pr: TrackedPR) -> NeedReason? {
        switch Attention.bucket(pr) {
        case .review: .toReview
        case .reReview: .reReview
        case .teamReview: .teamToReview
        default: nil
        }
    }

    /// The newest event that put it in the reason, else when tracking started.
    static func requested(_ pr: TrackedPR, _ reason: NeedReason) -> Date { Attention.causedAt(pr, reason) ?? pr.firstTrackedAt }
}

/// A reminder the user set on one item (Remind Me ▸, `TrackedPR.remindAt`). Not `Reminders` (automatic review reminders).
public enum Remind {
    public enum Option: CaseIterable, Sendable {
        case hour1, hours3, tomorrow, week

        public var title: String {
            switch self {
            case .hour1: "In 1 Hour"
            case .hours3: "In 3 Hours"
            case .tomorrow: "Tomorrow at 9:00"
            case .week: "Next Week at 9:00"
            }
        }

        /// Next Week = 7 days from today, 9:00.
        public func date(from now: Date, calendar: Calendar = .current) -> Date {
            func nine(_ days: Int) -> Date {
                calendar.date(bySettingHour: 9, minute: 0, second: 0, of: calendar.date(byAdding: .day, value: days, to: now) ?? now)
                    ?? now.addingTimeInterval(Double(days) * 86_400)
            }
            return switch self {
            case .hour1: now.addingTimeInterval(3600)
            case .hours3: now.addingTimeInterval(3 * 3600)
            case .tomorrow: nine(1)
            case .week: nine(7)
            }
        }
    }

    /// A due reminder becomes a stored unread event (cap `EventEngine.eventCap`) and `remindAt` is cleared. nil = not due.
    public static func fire(_ pr: inout TrackedPR, now: Date) -> PREvent? {
        guard let at = pr.remindAt, at <= now else { return nil }
        let event = PREvent(id: "remind:\(now.ISO8601Format())", prID: pr.id, kind: .reminder, actor: "PullPing", at: now,
                            summary: "You asked to be reminded", url: pr.url, isOwn: false)
        pr.events = Array((pr.events + [event]).suffix(EventEngine.eventCap))
        pr.remindAt = nil
        pr.hidden = false  // asked for: it comes back also when it was dismissed
        return event
    }

    /// A pop-up snoozed until a time comes back once `snoozedUntil` passed: what it showed, and the field is cleared (it comes
    /// back once). nil = not due. Whether it still asks is the pop-up's usual check (`Notify.reason`, muted, paused).
    public static func snoozeBack(_ pr: inout TrackedPR, now: Date) -> SnoozedPopup? {
        guard let back = pr.snoozedPopup, (pr.snoozedUntil ?? .distantPast) <= now else { return nil }
        pr.snoozedPopup = nil
        return back
    }

    /// "Today, 3:00 PM", "Tomorrow, 9:00 AM", "Mon, 9:00 AM" (within 7 days), "Nov 24, 9:00 AM".
    public static func label(_ date: Date, now: Date, calendar: Calendar = .current, locale: Locale = .current) -> String {
        var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
        let time = date.formatted(style.hour().minute())
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        switch days {
        case 0: return "Today, \(time)"
        case 1: return "Tomorrow, \(time)"
        case 2..<7: style = style.weekday(.abbreviated)
        default: style = style.month(.abbreviated).day()
        }
        return "\(date.formatted(style)), \(time)"
    }
}
