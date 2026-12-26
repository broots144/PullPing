import Foundation

public enum NotificationStyle: String, Codable, Sendable, CaseIterable { case off, banner, alert }

/// Unified: All Accounts first, then each account. Per account: each account on its own.
public enum InboxLayout: String, Codable, Sendable, CaseIterable { case unified, perAccount }

/// The menu-bar number: pull requests that need me (`Attention.needsMe`), every attention one, or none.
public enum BadgeMode: String, Codable, Sendable, CaseIterable { case needsMe, allUnread, off }

/// How a notification panel looks (Settings › Pop-ups), one per `PopupCase`. Shared vocabulary with MeetAlert.
public enum AlertStyle: String, Codable, Sendable, CaseIterable {
    case hairline, capsule, island
    /// Two or more notifications at once, as one card (the group block, `AppSettings.groupRows`); never a per-case choice.
    case digest

    /// The styles a case can take (Settings › Pop-ups).
    public static var perCase: [AlertStyle] { allCases.filter { $0 != .digest } }
}

/// Which kind of notification a panel is, for its style. Precedence: `note` > the lead reason's case > `update`.
/// (0.10.0 dropped `more`, the "N more" summary: the group block counts the rest; a saved style for it is ignored.)
public enum PopupCase: String, Codable, Sendable, CaseIterable, CodingKeyRepresentable {
    case review, fix, direct, ready, comments, update, note

    /// The Island for every case (0.11.0; before: Hairline for reviews, fixes and notes, Capsule for mentions and ready, Island
    /// for the rest). Settings › Pop-ups can still pick Hairline or Capsule per case.
    public var defaultStyle: AlertStyle { .island }

    /// A panel's lead reason; nil (an event shown only for its Run offer) is `update`.
    public static func of(_ reason: NeedReason?) -> PopupCase {
        switch reason {
        case .toReview, .reReview, .teamToReview: .review
        case .changesRequested, .ciFailed, .conflicts: .fix
        case .mentioned, .assigned, .toTriage, .reminder: .direct
        case .readyToMerge: .ready
        case .newComments: .comments
        case .waitingReply, .update, nil: .update
        }
    }
}

/// Settings › Pop-ups › Updates in a group.
public enum GroupRows: String, Codable, Sendable, CaseIterable { case clickToExpand, alwaysExpanded }

public struct AppSettings: Codable, Sendable, Equatable {
    public static let pollIntervalOptions = [1, 2, 3, 5, 10, 15]
    public static let retentionOptions = [1, 3, 7, 14]
    public static let reminderOptions = [0, 15, 30, 60, 120, 240]
    public static let autoHideOptions = [5, 8, 12, 20]
    public static let activityOptions = [7, 30, 90]
    /// Seconds a row stays selected in the window before it is marked read; -1 = never.
    public static let markReadOptions = [0, 1, 2, 5, -1]
    /// Days after merge or close a linked session is dropped (`sessionCleanupDays`).
    public static let sessionCleanupOptions = [3, 7, 14, 30, 60]
    public static let autoRunsPerPollOptions = [1, 2, 3, 5, 10]

    public static let defaultStyles: [EventKind: NotificationStyle] = Dictionary(uniqueKeysWithValues: EventKind.allCases.map {
        ($0, [.reviewChangesRequested, .ciFailed, .merged].contains($0) ? .alert : .banner)
    })
    public static let defaultOtherStyles: [EventKind: NotificationStyle] = Dictionary(uniqueKeysWithValues: EventKind.allCases.map {
        let style: NotificationStyle = [.reviewRequested, .assigned, .mentioned].contains($0) ? .alert
            : [.comment, .reviewApproved, .reviewChangesRequested, .reviewCommented, .merged, .closed].contains($0) ? .banner : .off
        return ($0, style)
    })
    /// Settings > Notifications, one row per reason.
    public static let defaultNeedStyles: [NeedReason: NotificationStyle] = [
        .toReview: .alert, .reReview: .alert, .teamToReview: .banner, .changesRequested: .alert, .ciFailed: .alert, .conflicts: .banner,
        .toTriage: .alert, .mentioned: .alert, .assigned: .alert, .newComments: .banner, .readyToMerge: .banner, .update: .banner,
        .reminder: .alert,  // not a setting: a reminder I set always stays until dismissed
    ]

    public var pollIntervalMinutes = 3
    public var retentionDays = 3
    public var reminderMinutes = 60  // 0 = off
    public var autoHideSeconds = 8
    public var playSound = true
    public var notificationsEnabled = true
    public var showMenuBarIcon = true
    /// Panel style per reason (`Notify.reason`); events without a reason are Activity only. Replaces `styles` / `otherStyles`.
    public var needStyles = AppSettings.defaultNeedStyles
    /// Per event kind, pull requests I authored. Panels used these before 0.7.0; kept in the file so a downgrade keeps them.
    public var styles = AppSettings.defaultStyles
    /// Per event kind, everything else (as `styles`).
    public var otherStyles = AppSettings.defaultOtherStyles
    public var inboxLayout = InboxLayout.unified
    public var badgeMode = BadgeMode.needsMe
    /// What "Pull requests that need me" counts (Settings > Menu Bar); all reasons by default.
    public var badgeReasons = Set(NeedReason.counted)
    /// The menu-bar icon shows a dot while something is new (`Attention.isNew`); not with the All unread count.
    public var menuBarDot = true
    /// Panels, phone pushes and reminders stay quiet until then.
    public var pausedUntil: Date?
    /// ntfy server and topic; the access token and the fallback topic URL live in the keychain.
    public var ntfyServer = "https://ntfy.sh"
    public var ntfyTopic = ""
    /// Kinds pushed to the phone, for my pull requests and for others. Empty until the user opts in.
    public var phoneMine: Set<EventKind> = []
    public var phoneOthers: Set<EventKind> = []
    /// Open issues I'm involved in are tracked alongside pull requests (Settings > Repositories).
    public var trackIssues = true
    /// My Repositories are watched: the open issues (with `trackIssues`), pull requests (`trackPullRequests`) and discussions
    /// (`trackDiscussions`) in what the account owns (`IssueWatch`).
    public var watchOwnedIssues = true
    /// With `trackIssues`: more repositories, `owner/name` or `owner/*` (`IssueWatch.parse`d patterns).
    public var watchedIssueRepos: [String] = []
    /// With `trackIssues`: repositories left out of the watched search (`IssueWatch.parse(_, wildcards: false)`).
    public var excludedIssueRepos: [String] = []
    /// The entries of `watchedIssueRepos` at level Everything: every event the checklist has alerts there, not only what is new
    /// (`IssueWatch.everything`). One that is not in that list means nothing.
    public var everythingRepos: [String] = []
    /// The same for the repositories my accounts own, with `watchOwnedIssues`.
    public var everythingInMine = false
    /// Open pull requests in the watched repositories (the same list as the watched issues), whether or not issues are on (`TrackedPR.isListOnly`).
    public var trackPullRequests = false
    /// Discussions in the watched repositories (`DiscussionWatch`): the same list as the watched issues, whether or not those are on.
    public var trackDiscussions = false
    /// An issue in my own repositories that a bot opened and no person answered waits for my reply (`LastWord.botOnly`).
    public var countBotIssues = false
    /// Settings > Notifications > Updates: the kinds that alert though nobody waits for me (`UpdateRules`).
    public var updateKinds = UpdateRules.defaults
    /// `owner/name` or `owner/*` → its own list instead of `updateKinds` (`UpdateRules.kinds(for:)`).
    public var updateKindsByRepo: [String: Set<EventKind>] = [:]
    /// Days the activity log keeps (`ActivityLog`, also capped at 5000 entries).
    public var activityDays = 30
    /// Settings > General > Mark as read when selected (`markReadOptions`).
    public var markReadSeconds = 0
    /// Settings > Shortcuts: O, U, M, H, R on a focused pull request list.
    public var singleKeyShortcuts = true
    /// Settings › Pop-ups: the user's choices only; a missing case uses its default (`alertStyle(for:)`).
    public var alertStyles: [PopupCase: AlertStyle] = [:]
    /// Settings › Pop-ups › Updates in a group: the group block's rows open on a click, one at a time, or are all open.
    public var groupRows = GroupRows.clickToExpand
    /// Bots and CI stay quiet: comments, reviews and mentions by a GitHub App, an issue or pull request a bot opened, and CI
    /// passed/failed neither notify (panel, phone, unread) nor start or offer automations; they still show in the list and the
    /// activity log ("not shown: a bot"). Conflicts and Ready to merge still notify: they are the pull request's state, not bot
    /// chatter. Applies to events from the next poll on, not to earlier ones. Off by default.
    public var ignoreBots = false
    /// Settings → Automations → Linked Sessions: once a day, drop the session links of pull requests and issues merged or closed
    /// `sessionCleanupDays` ago, looking up on GitHub the ones PullPing no longer tracks (`SessionCleanup`).
    public var sessionCleanup = true
    public var sessionCleanupDays = 14
    /// Automatic runs started per poll at most (`pullping settings set autoRunsPerPoll`); the rest queue for later polls.
    public var autoRunsPerPoll = AutomationMatcher.autoBudget

    public init() {}

    public func alertStyle(for c: PopupCase) -> AlertStyle { alertStyles[c] ?? c.defaultStyle }

    /// Every key is optional: settings saved by an older build keep their values, newer keys take the defaults.
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func value<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? fallback }
        pollIntervalMinutes = try value(.pollIntervalMinutes, pollIntervalMinutes)
        retentionDays = try value(.retentionDays, retentionDays)
        reminderMinutes = try value(.reminderMinutes, reminderMinutes)
        autoHideSeconds = try value(.autoHideSeconds, autoHideSeconds)
        playSound = try value(.playSound, playSound)
        notificationsEnabled = try value(.notificationsEnabled, notificationsEnabled)
        showMenuBarIcon = try value(.showMenuBarIcon, showMenuBarIcon)
        styles = try value(.styles, styles)
        otherStyles = try value(.otherStyles, otherStyles)
        inboxLayout = try value(.inboxLayout, inboxLayout)
        badgeMode = try value(.badgeMode, badgeMode)
        badgeReasons = try value(.badgeReasons, badgeReasons)
        menuBarDot = try value(.menuBarDot, menuBarDot)
        pausedUntil = try c.decodeIfPresent(Date.self, forKey: .pausedUntil)
        ntfyServer = try value(.ntfyServer, ntfyServer)
        ntfyTopic = try value(.ntfyTopic, ntfyTopic)
        phoneMine = try value(.phoneMine, phoneMine)
        phoneOthers = try value(.phoneOthers, phoneOthers)
        trackIssues = try value(.trackIssues, trackIssues)
        watchOwnedIssues = try value(.watchOwnedIssues, watchOwnedIssues)
        watchedIssueRepos = try value(.watchedIssueRepos, watchedIssueRepos)
        excludedIssueRepos = try value(.excludedIssueRepos, excludedIssueRepos)
        everythingRepos = try value(.everythingRepos, everythingRepos)
        everythingInMine = try value(.everythingInMine, everythingInMine)
        trackPullRequests = try value(.trackPullRequests, trackPullRequests)
        trackDiscussions = try value(.trackDiscussions, trackDiscussions)
        countBotIssues = try value(.countBotIssues, countBotIssues)
        // A kind this build doesn't know (a newer one's) is left out instead of failing every setting.
        func kinds(_ raw: [String]) -> Set<EventKind> { Set(raw.compactMap(EventKind.init)) }
        updateKinds = try c.decodeIfPresent([String].self, forKey: .updateKinds).map(kinds) ?? updateKinds
        updateKindsByRepo = try c.decodeIfPresent([String: [String]].self, forKey: .updateKindsByRepo)?.mapValues(kinds) ?? [:]
        activityDays = try value(.activityDays, activityDays)
        markReadSeconds = try value(.markReadSeconds, markReadSeconds)
        singleKeyShortcuts = try value(.singleKeyShortcuts, singleKeyShortcuts)
        ignoreBots = try value(.ignoreBots, ignoreBots)
        sessionCleanup = try value(.sessionCleanup, sessionCleanup)
        sessionCleanupDays = try value(.sessionCleanupDays, sessionCleanupDays)
        autoRunsPerPoll = try value(.autoRunsPerPoll, autoRunsPerPoll)
        // Never throws: an unknown case or style is dropped (that case keeps its default).
        // shortcut: one non-string value drops the whole map (all defaults); per-entry decode if it ever matters.
        let raw = (try? c.decodeIfPresent([String: String].self, forKey: .alertStyles)) ?? nil
        alertStyles = Dictionary(uniqueKeysWithValues: (raw ?? [:]).compactMap { key, value in
            PopupCase(rawValue: key).flatMap { c in AlertStyle(rawValue: value).flatMap { AlertStyle.perCase.contains($0) ? (c, $0) : nil } }
        })
        // Never throws: an unknown value keeps the default. The 0.9 `groupBursts` switch is gone (two or more is always a group).
        groupRows = ((try? c.decodeIfPresent(GroupRows.self, forKey: .groupRows)) ?? nil) ?? groupRows
        // Saved before issue tracking (no trackIssues key): the newer `assigned` reason starts on, like the rest.
        if !c.contains(.trackIssues) { badgeReasons.insert(.assigned) }
        // Saved before issues in my repositories: the new `toTriage` reason starts counted.
        if !c.contains(.watchOwnedIssues) { badgeReasons.insert(.toTriage) }
        // Saved before 0.7.0 (no needStyles key): styles come from the per-kind ones, the new reasons start counted.
        if let saved = try c.decodeIfPresent([NeedReason: NotificationStyle].self, forKey: .needStyles) {
            needStyles = saved
        } else {
            needStyles = Self.needStyles(mine: styles, others: otherStyles)
            badgeReasons.formUnion([.reReview, .conflicts])
        }
        // Saved before 0.15.0: items waiting for my reply start counted. `update` never counts.
        if !c.contains(.updateKinds) { badgeReasons.insert(.waitingReply) }
        badgeReasons.remove(.update)
        // Saved before Track Pull Requests: the new kind starts ticked.
        if !c.contains(.trackPullRequests) { updateKinds.insert(.pullOpened) }
        // Not a setting: a reminder I set always counts (also fixes files saved by 0.7.0 dev builds).
        badgeReasons.insert(.reminder)
    }

    /// 0.6 per-kind styles to per-reason ones: each reason takes the stronger style of the kinds that raised it, so a kind
    /// switched Off stays Off. Team review keeps its Banner default unless review requests were Off.
    static func needStyles(mine: [EventKind: NotificationStyle], others: [EventKind: NotificationStyle]) -> [NeedReason: NotificationStyle] {
        func m(_ kind: EventKind) -> NotificationStyle { mine[kind] ?? defaultStyles[kind] ?? .off }
        func o(_ kind: EventKind) -> NotificationStyle { others[kind] ?? defaultOtherStyles[kind] ?? .off }
        func stronger(_ a: NotificationStyle, _ b: NotificationStyle) -> NotificationStyle {
            [a, b].contains(.alert) ? .alert : [a, b].contains(.banner) ? .banner : .off
        }
        var result = defaultNeedStyles
        result[.toReview] = o(.reviewRequested)
        result[.reReview] = o(.reviewRequested)
        result[.teamToReview] = o(.reviewRequested) == .off ? .off : .banner
        result[.changesRequested] = m(.reviewChangesRequested)
        result[.ciFailed] = m(.ciFailed)
        result[.mentioned] = stronger(m(.mentioned), o(.mentioned))
        result[.assigned] = stronger(m(.assigned), o(.assigned))
        result[.newComments] = stronger(m(.comment), m(.reviewCommented))  // fires on my pull requests only (`Notify.reason`)
        result[.readyToMerge] = stronger(m(.reviewApproved), m(.ciPassed))
        return result
    }

    /// The panel style of a reason (Settings > Notifications).
    public func needStyle(_ reason: NeedReason) -> NotificationStyle { needStyles[reason] ?? Self.defaultNeedStyles[reason] ?? .off }

    public var updates: UpdateRules { UpdateRules(kinds: updateKinds, byRepo: updateKindsByRepo) }

    public func isPaused(_ now: Date) -> Bool { (pausedUntil ?? .distantPast) > now }

    /// Panels, phone pushes and reminders alike: master switch, Pause, and the pull request's mute, snooze and Dismiss.
    public func allowsNotifications(for pr: TrackedPR, now: Date) -> Bool {
        notificationsEnabled && !isPaused(now) && !pr.muted && !pr.hidden && (pr.snoozedUntil ?? .distantPast) <= now
    }

    /// One push per opted-in event, whatever its panel style (Off included). `reviewReminder` follows `reviewRequested`.
    /// A discussion or pull request I only watch: only what also has a reason on the Mac, or a busy one would ring for every comment.
    public func pushesToPhone(_ event: PREvent, pr: TrackedPR, now: Date) -> Bool {
        let kind = event.kind == .reviewReminder ? .reviewRequested : event.kind
        return !ntfyTopic.isEmpty && !event.isOwn && allowsNotifications(for: pr, now: now)
            && (pr.roles.contains(.author) ? phoneMine : phoneOthers).contains(kind)
            && ((!pr.isListOnly && (!pr.isDiscussion || !pr.roles.isEmpty)) || Notify.reason(event, pr: pr, updates: updates) != nil)
    }

    /// The 0.6.x per-kind style, kept for a downgrade; `reviewReminder` follows `reviewRequested`. Panels and phone priority
    /// use `needStyle` since 0.7.0.
    public func style(for kind: EventKind, mine: Bool) -> NotificationStyle {
        let kind = kind == .reviewReminder ? .reviewRequested : kind
        return (mine ? styles : otherStyles)[kind] ?? (mine ? Self.defaultStyles : Self.defaultOtherStyles)[kind] ?? .off
    }

    public static func load(_ defaults: UserDefaults = .standard) -> AppSettings {
        defaults.data(forKey: DefaultsKey.settings).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings()
    }
}

public enum DefaultsKey {
    public static let settings = "settings"
    public static let accounts = "accounts"  // [Account] JSON, no secrets
    public static let didShowWelcome = "didShowWelcome"
    public static let settingsTab = "settingsTab"
    public static let showMenuBarIcon = "showMenuBarIcon"
    /// Whether macOS opens PullPing at login, as the app last saw it: only the app can ask or change it (`StateRequest.Action.openAtLogin`).
    public static let openAtLogin = "openAtLogin"
    /// Status panel: last filter and account (empty = All Accounts).
    public static let panelFilter = "panelFilter"
    public static let panelAccount = "panelAccount"
    /// Main window › Activity: entries after this date are new (sidebar dot, New section).
    public static let activitySeenAt = "activitySeenAt"
    /// The one-time "what changed in 0.7" note was shown (or the welcome window was).
    public static let didShowWhatsNew070 = "didShowWhatsNew070"
    /// Logins PullPing has posted a review as, after the one-time "PullPing will post this as @login" question.
    public static let postConfirmedLogins = "postConfirmedLogins"
}

extension Account {
    public static func load(_ defaults: UserDefaults = .standard) -> [Account] {
        defaults.data(forKey: DefaultsKey.accounts).flatMap { try? JSONDecoder().decode([Account].self, from: $0) } ?? []
    }
}
