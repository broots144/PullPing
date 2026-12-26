import Foundation

/// Ko-fi ask bookkeeping (UserDefaults → `supportPrompt`). The rules live here, pure, so tests can drive them with any
/// clock and version. The card itself is the app's SupportPrompt.swift.
public struct SupportPromptState: Codable, Equatable, Sendable {
    public enum Answer: Sendable { case support, snooze, never }
    /// What an event means for the ask: a pull request of yours merged or approved (the moment), or trouble on yours.
    public enum Moment: Sendable { case success, stress }

    public var shownAt: [Date] = []  // asks in the last 365 days (older ones are dropped)
    public var snoozedUntil: Date?
    public var neverVersion: String?  // app version when the user said "Nope, don't ask again"
    public var neverAt: Date?
    public var supportedAt: Date?

    public static let day: TimeInterval = 24 * 3600
    /// Panels pinged (Settings > Notifications decides which); with the 7-day gate, a first ask after about 3 weeks of normal use.
    public static let updatesNeeded = 50

    public init() {}

    // Tolerant decode, same reasoning as Settings: a missing key must not wipe the rest.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        shownAt = try c.decodeIfPresent([Date].self, forKey: .shownAt) ?? []
        snoozedUntil = try c.decodeIfPresent(Date.self, forKey: .snoozedUntil)
        neverVersion = try c.decodeIfPresent(String.self, forKey: .neverVersion)
        neverAt = try c.decodeIfPresent(Date.self, forKey: .neverAt)
        supportedAt = try c.decodeIfPresent(Date.self, forKey: .supportedAt)
    }

    /// First ask: ≥ 7 days installed and more than `updatesNeeded` updates pinged. Then: snooze = 14 days, support = 180 days
    /// quiet, "never" = until the next major version AND ≥ 90 days, max 3 asks / 365 days.
    public func mayAsk(now: Date, installDate: Date, updates: Int, appVersion: String) -> Bool {
        guard now >= installDate.addingTimeInterval(7 * Self.day), updates > Self.updatesNeeded else { return false }
        if let snoozedUntil, now < snoozedUntil { return false }
        if let supportedAt, now < supportedAt.addingTimeInterval(180 * Self.day) { return false }
        if let neverAt, let neverVersion,
           Self.major(appVersion) <= Self.major(neverVersion) || now < neverAt.addingTimeInterval(90 * Self.day) {
            return false
        }
        return shownAt.filter { $0 > now.addingTimeInterval(-365 * Self.day) }.count < 3
    }

    public mutating func recordShown(_ now: Date) {
        shownAt = shownAt.filter { $0 > now.addingTimeInterval(-365 * Self.day) } + [now]
        snoozedUntil = now.addingTimeInterval(14 * Self.day)  // a quit or shutdown with the card open saves no answer: count it as a snooze
    }

    /// A card the app closed within `unseenSeconds` of showing it (a new pop-up, a window, sleep or lock): it was barely seen,
    /// so it gives back its ask; the snooze still applies.
    public static let unseenSeconds: TimeInterval = 10
    public mutating func closedByApp(shownAt shown: Date, now: Date) {
        guard now.timeIntervalSince(shown) < Self.unseenSeconds else { return }
        shownAt.removeAll { abs($0.timeIntervalSince(shown)) < 0.001 }  // the state round-trips through JSON
    }

    public mutating func record(_ answer: Answer, now: Date, appVersion: String) {
        switch answer {
        case .support: supportedAt = now
        case .snooze: snoozedUntil = now.addingTimeInterval(14 * Self.day)
        case .never: neverVersion = appVersion; neverAt = now
        }
    }

    /// Trouble on yours: what notifies you to fix your pull request.
    static let trouble: Set<NeedReason> = [.changesRequested, .ciFailed, .conflicts]

    /// Your pull request merged (by anyone, you too) or approved = success; changes requested, CI failed or conflicts on
    /// yours = stress. Seeded history is neither.
    public static func moment(_ event: PREvent, pr: TrackedPR) -> Moment? {
        guard event.seeded != true, pr.isPullRequest, pr.roles.contains(.author) else { return nil }
        if event.kind == .merged || (event.kind == .reviewApproved && !event.isOwn) { return .success }
        return Notify.reason(event, pr: pr, updates: UpdateRules(kinds: [])).map(trouble.contains) == true ? .stress : nil
    }

    /// The receipt's "Kept quiet": others' updates, and bot or CI events `ignoreBots` silenced, that asked nothing of you and
    /// had no panel. Seeded history is neither.
    public static func keptQuiet(_ events: [PREvent], pr: TrackedPR, pinged: [PREvent]) -> Int {
        events.filter { e in (!e.isOwn || e.bot == true) && e.seeded != true && Notify.reason(e, pr: pr, updates: UpdateRules(kinds: [])) == nil && !pinged.contains { $0.id == e.id } }.count
    }

    /// The receipt's "Agent runs started": rule and agent runs that started, one per run (a background run's first step;
    /// not its later steps, nor setting switches or session-link removals, which carry no pull request).
    public static func agentRunsStarted(_ entries: [ActivityEntry]) -> Int {
        entries.filter { $0.kind == .run && $0.ok == true && $0.prID != nil && ($0.stage == nil || $0.stage == .started) }.count
    }

    /// Nothing waits on you that weighs: no review or re-review asked of you, nothing to fix on yours, no reminder of yours
    /// due. Team requests, mentions and comments don't count.
    public static func calm(_ prs: [TrackedPR]) -> Bool {
        prs.allSatisfy { Attention.needReason($0, counting: trouble.union([.toReview, .reReview, .reminder])) == nil }
    }

    static func major(_ version: String) -> Int { Int(version.split(separator: ".").first ?? "") ?? 0 }
}
