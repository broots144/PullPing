import Foundation
import PullPingCore

/// Generic sample data for `PULLPING_DEMO=1` and the README screenshots. Memory only: never saved.
@MainActor
enum Fixtures {
    static let personal = Account(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, login: "dana", label: "Personal")
    static let work = Account(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!, login: "dana-work", label: "Work")

    static func sampleStore(now: Date = Date()) -> Store {
        var settings = AppSettings()
        settings.excludedIssueRepos = ["octo-org/legacy"]
        settings.trackDiscussions = true
        let store = Store(state: StateStore(url: nil), accounts: [personal, work], settings: settings, persist: false)
        store.setTracked { state in
            for pr in samplePRs(now: now) { state.prs[pr.id] = pr }
            state.mutedRepos = ["octo-org/playground"]  // for Settings → Repositories; PR_6 is its only item, so the lists stay full
            state.lastPollAt = [personal.id: now.addingTimeInterval(-120), work.id: now.addingTimeInterval(-120)]
            state.baselinedAccounts = [personal.id, work.id]
        }
        store.statuses = [personal.id: .ok, work.id: .ok]
        store.record(sampleActivity(store, now: now))
        store.activitySeenAt = now.addingTimeInterval(-20 * 60)  // the last few entries are New
        return store
    }

    /// The sample store with 60 open items, for density checks: made-up repeats of the samples under other titles and numbers.
    static func longStore(now: Date = Date()) -> Store {
        let store = sampleStore(now: now)
        let titles = ["Sort the export by date", "Cache avatars on disk", "Explain the release steps", "Drop the old export path", "Show the queue length",
                      "Keep the session alive after sleep", "Let teams rename a workspace", "Log slow queries", "Trim long file names", "Warn before a full disk"]
        let base = samplePRs(now: now).filter { $0.state == .open && !$0.hidden && !$0.muted }
        store.setTracked { state in
            for i in 0..<(60 - base.count) {
                var pr = base[i % base.count]
                let id = "\(pr.id)-\(i)"
                pr.events = pr.events.map {
                    PREvent(id: "\($0.id)-\(i)", prID: id, kind: $0.kind, actor: $0.actor, at: $0.at.addingTimeInterval(-Double(i) * 1900), summary: $0.summary,
                            url: nil, isOwn: $0.isOwn)
                }
                var copy = TrackedPR(id: id, accountID: pr.accountID, firstTrackedAt: pr.firstTrackedAt)
                (copy.isIssue, copy.isDiscussion, copy.category, copy.answered, copy.watched, copy.lastWord) = (pr.isIssue, pr.isDiscussion, pr.category, pr.answered, pr.watched, pr.lastWord)
                (copy.repo, copy.number, copy.title, copy.url, copy.authorLogin) = (pr.repo, 200 + i, titles[i % titles.count], pr.url, pr.authorLogin)
                (copy.roles, copy.isDraft, copy.ci, copy.mergeState, copy.reviewDecision, copy.autoMerge) = (pr.roles, pr.isDraft, pr.ci, pr.mergeState, pr.reviewDecision, pr.autoMerge)
                (copy.checks, copy.reviewers, copy.requestedTeams, copy.headOID, copy.myReview) = (pr.checks, pr.reviewers, pr.requestedTeams, pr.headOID, pr.myReview)
                (copy.headRef, copy.events) = (branch(copy.title), pr.events)
                // Half of what can be read is read, so the list mixes both.
                copy.lastReadAt = i % 2 == 0 ? now : pr.lastReadAt
                copy.updatedAt = pr.events.last?.at ?? now
                state.prs[id] = copy
            }
        }
        return store
    }

    /// Main window › Activity: notified events, phone, activity-only and muted ones, a run, a launch, one pull request no longer tracked.
    private static func sampleActivity(_ store: Store, now: Date) -> [ActivityEntry] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func login(_ pr: TrackedPR) -> String { store.account(pr.accountID)?.login ?? "" }
        func shown(_ minutes: Double, _ prID: String, _ eventID: String, _ panel: ActivityEntry.Panel, quiet: ActivityEntry.Quiet? = nil,
                   phone: Bool = false) -> ActivityEntry? {
            guard let pr = store.tracked.prs[prID], let event = pr.events.first(where: { $0.id == eventID }) else { return nil }
            return ActivityEntry(event: event, pr: pr, account: login(pr), panel: panel, quiet: quiet, phone: phone, updates: .everything, at: ago(minutes))
        }
        func ran(_ minutes: Double, _ prID: String, _ automation: Automation, event: EventKind) -> ActivityEntry? {
            store.tracked.prs[prID].map { ActivityEntry(run: automation, pr: $0, account: login($0), event: event, error: nil, at: ago(minutes)) }
        }
        var gone = TrackedPR(id: "PR_GONE", accountID: personal.id, firstTrackedAt: now)
        gone.repo = "octo-org/widgets"
        gone.number = 101
        gone.title = "Drop the old config format"
        gone.url = URL(string: "https://github.com/octo-org/widgets/pull/101")!
        let merged = PREvent(id: "E0", prID: gone.id, kind: .merged, actor: "alice", at: ago(1560), summary: "", url: nil, isOwn: false)
        let fixCI = Automation(name: "Fix failing CI", kinds: [.ciFailed], workingDirectory: "{worktree_dir}")
        let entries = [ActivityEntry(event: merged, pr: gone, account: personal.login, panel: .notShown, quiet: .activityOnly, phone: true, updates: .everything, at: ago(1560)),
                       shown(1500, "PR_7", "E10", .notShown, quiet: .own), shown(240, "PR_1", "E1", .notShown, quiet: .own),
                       shown(180, "PR_5", "E8", .notShown, quiet: .activityOnly), ran(170, "PR_5", Automation.defaultHandler(), event: .comment),
                       shown(90, "PR_1", "E2", .banner), shown(40, "PR_2", "E4", .alert, phone: true),
                       shown(30, "I_1", "E12", .notShown, quiet: .activityOnly), shown(25, "PR_9", "E19", .alert),
                       shown(12, "PR_6", "E9", .notShown, quiet: .muted), shown(8, "PR_15", "E25", .alert),
                       shown(5, "PR_1", "E3", .banner), shown(3, "I_1", "E13", .banner), shown(2, "PR_2", "E5", .alert, phone: true),
                       ran(1.5, "PR_2", fixCI, event: .ciFailed), shown(1, "PR_3", "E6", .alert, phone: true)]
        return entries.compactMap { $0 }
    }

    /// "feature/add-retry-with-backoff": a made-up head branch from a title's first four words.
    static func branch(_ title: String) -> String {
        "feature/" + title.lowercased().split { !$0.isLetter && !$0.isNumber }.prefix(4).joined(separator: "-")
    }

    /// One banner (approved, mine), one alert (CI failed, mine), one review request (someone else's).
    static func demoEvents(_ store: Store) -> [PREvent] {
        ["PR_1", "PR_2", "PR_3"].compactMap { store.tracked.prs[$0]?.events.last }
    }

    private static func samplePRs(now: Date) -> [TrackedPR] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func pr(_ id: String, _ account: Account, _ repo: String, _ number: Int, _ title: String, author: String,
                roles: Set<Role>, edit: (inout TrackedPR) -> Void) -> TrackedPR {
            var pr = TrackedPR(id: id, accountID: account.id, firstTrackedAt: ago(3000))
            pr.repo = repo
            pr.number = number
            pr.title = title
            pr.url = URL(string: "https://github.com/\(repo)/pull/\(number)")!
            pr.authorLogin = author
            pr.roles = roles
            pr.mergeState = "CLEAN"
            pr.lastReadAt = ago(600)
            edit(&pr)
            if pr.isPullRequest { pr.headRef = branch(title) }
            pr.updatedAt = pr.events.last?.at ?? ago(900)
            return pr
        }
        func event(_ id: String, _ prID: String, _ kind: EventKind, _ actor: String, _ minutes: Double, _ summary: String, own: Bool = false) -> PREvent {
            PREvent(id: id, prID: prID, kind: kind, actor: actor, at: ago(minutes), summary: summary, url: nil, isOwn: own)
        }
        return [
            pr("PR_1", personal, "octo-org/widgets", 123, "Add retry with backoff to the sync worker", author: "dana", roles: [.author]) {
                $0.reviewDecision = "APPROVED"
                $0.ci = .success
                $0.checks = [CheckSummary(name: "build", state: .success, url: nil), CheckSummary(name: "test (macos-14)", state: .success, url: nil)]
                $0.reviewers = [ReviewSummary(login: "alice", state: "APPROVED", submittedAt: ago(5), requested: false),
                                ReviewSummary(login: "bob", state: "COMMENTED", submittedAt: ago(90), requested: false)]
                $0.events = [event("E1", "PR_1", .newCommits, "dana", 240, "", own: true),
                             event("E2", "PR_1", .reviewCommented, "bob", 90, "left 2 comments"),
                             event("E3", "PR_1", .reviewApproved, "alice", 5, "Looks good, thanks for the tests.")]
            },
            pr("PR_2", personal, "octo-org/widgets", 128, "Fix flaky date parsing test on time zone change", author: "dana", roles: [.author]) {
                $0.reviewDecision = "CHANGES_REQUESTED"
                $0.ci = .failure
                $0.mergeState = "BLOCKED"
                $0.checks = [CheckSummary(name: "build", state: .success, url: nil), CheckSummary(name: "test (macos-14)", state: .failure, url: nil)]
                $0.reviewers = [ReviewSummary(login: "carol", state: "CHANGES_REQUESTED", submittedAt: ago(40), requested: false)]
                $0.events = [event("E4", "PR_2", .reviewChangesRequested, "carol", 40, "Please cover the DST edge case too."),
                             event("E5", "PR_2", .ciFailed, "CI", 2, "test (macos-14) failed")]
            },
            pr("PR_3", work, "octo-org/gadgets", 57, "Bump build tools to 2.4", author: "carol", roles: [.reviewRequested]) {
                $0.reviewDecision = "REVIEW_REQUIRED"
                $0.ci = .pending
                $0.mergeState = "BLOCKED"
                $0.checks = [CheckSummary(name: "build", state: .pending, url: nil)]
                $0.reviewers = [ReviewSummary(login: "dana-work", state: "", submittedAt: nil, requested: true)]
                $0.requestedTeams = ["platform"]
                $0.events = [event("E6", "PR_3", .reviewRequested, "carol", 1, "")]
            },
            pr("PR_4", personal, "octo-org/widgets", 131, "New settings layout", author: "dana", roles: [.author]) {
                $0.isDraft = true
                $0.ci = .pending
                $0.mergeState = "DRAFT"
                $0.events = [event("E7", "PR_4", .convertedToDraft, "dana", 300, "", own: true)]
            },
            pr("PR_5", work, "octo-org/docs", 12, "Clarify the install steps", author: "bob", roles: [.commenter]) {
                $0.reviewDecision = "REVIEW_REQUIRED"
                $0.ci = .success
                $0.events = [event("E8", "PR_5", .comment, "bob", 180, "Moved the Homebrew section up.")]
            },
            pr("PR_6", work, "octo-org/playground", 49, "Cache parsed manifests between runs", author: "alice", roles: [.commenter]) {
                $0.muted = true
                $0.mutedByRepo = true
                $0.ci = .success
                $0.events = [event("E9", "PR_6", .comment, "alice", 700, "Rebased on main.")]
            },
            pr("PR_7", personal, "octo-org/widgets", 119, "Remove the legacy cache", author: "dana", roles: [.author]) {
                $0.state = .merged
                $0.closedAt = ago(1500)
                $0.reviewDecision = "APPROVED"
                $0.ci = .success
                $0.events = [event("E10", "PR_7", .merged, "dana", 1500, "", own: true)]
            },
            pr("PR_8", work, "octo-org/docs", 15, "Fix typos in the FAQ", author: "erin", roles: [.reviewer]) {  // reviewed, nothing unread
                $0.reviewDecision = "APPROVED"
                $0.ci = .success
                $0.headOID = "f00d001"
                $0.myReview = MyReview(state: "APPROVED", commitOID: "f00d001", submittedAt: ago(400))
                $0.reviewers = [ReviewSummary(login: "dana-work", state: "APPROVED", submittedAt: ago(400), requested: false, commitOID: "f00d001")]
                $0.events = [event("E11", "PR_8", .reviewApproved, "dana-work", 400, "", own: true)]
            },
            // One per remaining bucket: re-review after pushes, waiting on reviewers, on CI, on auto-merge, a team request, changes
            // I requested, an unread mention, an issue assigned to me, a hidden one.
            pr("PR_9", personal, "octo-org/widgets", 125, "Stream large uploads in chunks", author: "alice", roles: [.reviewer]) {
                $0.reviewDecision = "CHANGES_REQUESTED"
                $0.ci = .success
                $0.headOID = "c0ffee2"
                $0.myReview = MyReview(state: "CHANGES_REQUESTED", commitOID: "c0ffee1", submittedAt: ago(1400))
                $0.reviewers = [ReviewSummary(login: "dana", state: "CHANGES_REQUESTED", submittedAt: ago(1400), requested: false, commitOID: "c0ffee1")]
                $0.events = [event("E17", "PR_9", .reviewChangesRequested, "dana", 1400, "The retry loop never gives up.", own: true),
                             event("E18", "PR_9", .newCommits, "alice", 300, "pushed c0ffee0"),
                             event("E19", "PR_9", .newCommits, "alice", 25, "pushed c0ffee2")]
            },
            pr("PR_10", personal, "octo-org/widgets", 130, "Show sync progress in the menu", author: "dana", roles: [.author]) {
                $0.reviewDecision = "REVIEW_REQUIRED"
                $0.ci = .success
                $0.mergeState = "BLOCKED"
                $0.reviewers = [ReviewSummary(login: "alice", state: "", submittedAt: nil, requested: true),
                                ReviewSummary(login: "bob", state: "", submittedAt: nil, requested: true)]
                $0.events = [event("E20", "PR_10", .newCommits, "dana", 2800, "", own: true)]
            },
            pr("PR_11", work, "octo-org/gadgets", 63, "Retry flaky uploads once", author: "dana-work", roles: [.author]) {
                $0.reviewDecision = "APPROVED"
                $0.ci = .pending
                $0.mergeState = "BLOCKED"
                $0.reviewers = [ReviewSummary(login: "carol", state: "APPROVED", submittedAt: ago(120), requested: false)]
                $0.events = [event("E21", "PR_11", .reviewApproved, "carol", 120, "")]
                $0.lastReadAt = ago(60)
            },
            pr("PR_12", personal, "octo-org/widgets", 127, "Bump dependencies", author: "dana", roles: [.author]) {
                $0.reviewDecision = "APPROVED"
                $0.ci = .pending
                $0.autoMerge = true
                $0.events = [event("E22", "PR_12", .reviewApproved, "bob", 1000, "")]
            },
            pr("PR_13", work, "octo-org/docs", 18, "Rewrite the billing page copy", author: "erin", roles: [.teamReviewRequested]) {
                $0.reviewDecision = "REVIEW_REQUIRED"
                $0.ci = .success
                $0.requestedTeams = ["docs-team"]
                $0.events = [event("E23", "PR_13", .reviewRequested, "erin", 700, "via team docs-team")]
            },
            pr("PR_14", personal, "octo-org/widgets", 121, "Add search filters", author: "bob", roles: [.reviewer]) {
                $0.reviewDecision = "CHANGES_REQUESTED"
                $0.ci = .success
                $0.headOID = "beef001"
                $0.myReview = MyReview(state: "CHANGES_REQUESTED", commitOID: "beef001", submittedAt: ago(2000))
                $0.reviewers = [ReviewSummary(login: "dana", state: "CHANGES_REQUESTED", submittedAt: ago(2000), requested: false, commitOID: "beef001")]
                $0.events = [event("E24", "PR_14", .reviewChangesRequested, "dana", 2000, "", own: true)]
            },
            pr("PR_15", work, "octo-org/gadgets", 52, "Plan the 3.0 release", author: "carol", roles: [.commenter, .mentioned]) {
                $0.ci = .success
                $0.events = [event("E25", "PR_15", .mentioned, "carol", 8, "@dana-work can you check the migration notes?")]
            },
            pr("PR_16", personal, "octo-org/widgets", 110, "Experiment: new icon set", author: "erin", roles: [.commenter]) {
                $0.hidden = true
                $0.events = [event("E26", "PR_16", .comment, "erin", 2500, "Parking this for now.")]
            },
            // Issues: mine with an unread comment (needs me), one assigned and completed, one closed as not planned.
            pr("I_1", personal, "octo-org/widgets", 134, "Crash when the sync folder is renamed", author: "dana", roles: [.author]) {
                $0.isIssue = true
                $0.url = URL(string: "https://github.com/octo-org/widgets/issues/134")!
                $0.mergeState = ""
                $0.events = [event("E12", "I_1", .labeled, "alice", 30, "added bug"),
                             event("E13", "I_1", .comment, "erin", 3, "Same here on macOS 14.6, logs attached.")]
            },
            pr("I_2", work, "octo-org/gadgets", 61, "Upload stalls on slow networks", author: "carol", roles: [.assigned]) {
                $0.isIssue = true
                $0.url = URL(string: "https://github.com/octo-org/gadgets/issues/61")!
                $0.mergeState = ""
                $0.state = .closed
                $0.stateReason = "COMPLETED"
                $0.closedAt = ago(240)
                $0.events = [event("E14", "I_2", .assigned, "carol", 2000, ""),
                             event("E15", "I_2", .closed, "carol", 240, "as completed")]
            },
            pr("I_4", work, "octo-org/gadgets", 66, "Document the retry settings", author: "carol", roles: [.assigned]) {
                $0.isIssue = true
                $0.url = URL(string: "https://github.com/octo-org/gadgets/issues/66")!
                $0.mergeState = ""
                $0.events = [event("E27", "I_4", .assigned, "carol", 1200, "")]
            },
            // Issues in a watched repository: a new one to triage, one already read.
            pr("I_5", personal, "octo-org/widgets", 140, "Crash when the list is empty", author: "dave", roles: []) {
                $0.isIssue = true
                $0.watched = true
                $0.url = URL(string: "https://github.com/octo-org/widgets/issues/140")!
                $0.mergeState = ""
                $0.events = [event("E28", "I_5", .issueOpened, "dave", 6, "The app crashes on launch when the widget list is empty.")]
            },
            pr("I_6", personal, "octo-org/widgets", 128, "Support custom date formats", author: "dave", roles: []) {
                $0.isIssue = true
                $0.watched = true
                $0.url = URL(string: "https://github.com/octo-org/widgets/issues/128")!
                $0.mergeState = ""
                $0.events = [event("E29", "I_6", .issueOpened, "dave", 2600, "Dates always use the system format.")]
                $0.lastWord = LastWord(login: "dave", at: ago(2600), waits: true, seen: ago(2600))  // read, still unanswered
            },
            pr("I_3", work, "octo-org/docs", 20, "Add a dark mode screenshot to the README", author: "erin", roles: [.commenter]) {
                $0.isIssue = true
                $0.url = URL(string: "https://github.com/octo-org/docs/issues/20")!
                $0.mergeState = ""
                $0.state = .closed
                $0.stateReason = "NOT_PLANNED"
                $0.closedAt = ago(900)
                $0.events = [event("E16", "I_3", .closed, "bob", 900, "as not planned")]
            },
            // Discussions: my question with a new reply, a new one in a watched repository, an answered one I take part in.
            pr("D_1", personal, "octo-org/widgets", 142, "How do I sync only one folder?", author: "dana", roles: [.author]) {
                $0.isDiscussion = true
                $0.category = "Q&A"
                $0.answered = false
                $0.url = URL(string: "https://github.com/octo-org/widgets/discussions/142")!
                $0.mergeState = ""
                $0.lastWord = LastWord(login: "alice", at: ago(12), waits: true, seen: ago(12))
                $0.events = [event("reply:E30", "D_1", .comment, "alice", 12, "Add the folder under Include, then turn Sync All off.")]
            },
            pr("D_2", personal, "octo-org/widgets", 143, "Show the sync queue in the menu bar", author: "bob", roles: []) {
                $0.isDiscussion = true
                $0.category = "Ideas"
                $0.watched = true
                $0.url = URL(string: "https://github.com/octo-org/widgets/discussions/143")!
                $0.mergeState = ""
                $0.events = [event("E31", "D_2", .discussionOpened, "bob", 45, "A small list of what is still uploading would help.")]
            },
            pr("D_3", work, "octo-org/docs", 21, "Which Swift version builds the examples?", author: "erin", roles: [.commenter]) {
                $0.isDiscussion = true
                $0.category = "Q&A"
                $0.answered = true
                $0.watched = true
                $0.url = URL(string: "https://github.com/octo-org/docs/discussions/21")!
                $0.mergeState = ""
                $0.events = [event("E32", "D_3", .answered, "erin", 1300, "")]
            },
        ]
    }
}

extension PanelModel {
    /// A made-up burst for the group block's Preview, the Guide's pictures and the review renders: `count` items (≤ 6), newest first.
    static func sampleDigest(_ count: Int = 6, now: Date = Date()) -> PanelModel {
        let items: [(PopupCase, String, Int, String, Double)] = [
            (.review, "acme/api", 214, "Add rate limits to the export endpoint", 0),
            (.fix, "acme/web", 88, "Cache the avatar images", 1),
            (.direct, "acme/cli", 131, "Retry uploads on timeout", 4),
            (.ready, "acme/docs", 57, "Explain the new rate limits", 9),
            (.update, "acme/web", 92, "Lock the session on sleep", 15),
            (.comments, "acme/api", 40, "Log slow queries", 22)]
        let digest = PanelModel(pr: TrackedPR(id: NotificationPanels.digestID, accountID: Fixtures.personal.id, firstTrackedAt: now),
                                events: [], alert: true, account: nil)
        digest.style = .digest
        digest.rows = items.prefix(count).map { c, repo, number, title, minutes in
            let row = sample(c, id: "SAMPLE-\(number)")
            (row.pr.repo, row.pr.number, row.pr.title, row.pr.headRef) = (repo, number, title, Fixtures.branch(title))
            row.events = row.events.map { var event = $0; event.at = now.addingTimeInterval(-minutes * 60); return event }
            return row
        }
        return digest
    }

    /// A made-up notification of each case for Settings › Pop-ups' Preview, the Guide's pictures and the review renders. Fixed,
    /// public-clean data; never saved, its buttons do nothing.
    static func sample(_ c: PopupCase, id: String = "SAMPLE") -> PanelModel {
        let now = Date(timeIntervalSince1970: 1_796_000_000)
        var pr = TrackedPR(id: id, accountID: Fixtures.personal.id, firstTrackedAt: now)
        pr.repo = "acme/api"
        pr.number = 214
        pr.title = "Add rate limits to the export endpoint"
        pr.url = URL(string: "https://example.com/acme/api/pull/214")!
        pr.authorLogin = "dana"
        pr.roles = [.author]
        pr.mergeState = "CLEAN"
        pr.headRef = "feature/export-rate-limits"
        func event(_ kind: EventKind, _ actor: String, _ summary: String = "") -> [PREvent] {
            // Now, so Preview reads "now", not the fixed date's age.
            [PREvent(id: "SAMPLE-\(c.rawValue)", prID: pr.id, kind: kind, actor: actor, at: Date(), summary: summary, url: nil, isOwn: false)]
        }
        var events: [PREvent] = []
        var actions: [PanelAction] = []
        switch c {
        case .review:
            (pr.authorLogin, pr.roles) = ("riley", [.reviewRequested])
            events = event(.reviewRequested, "riley")
        case .fix:
            pr.reviewDecision = "CHANGES_REQUESTED"
            events = event(.reviewChangesRequested, "sam", "Handle the expired session case too.")
        case .direct:
            (pr.authorLogin, pr.roles) = ("riley", [.commenter])
            events = event(.mentioned, "jordan", "@dana can you check the retry limit here?")
        case .ready:
            (pr.reviewDecision, pr.ci) = ("APPROVED", .success)
            events = event(.reviewApproved, "jordan", "Looks good.")
        case .comments:
            events = event(.comment, "sam", "One nit on the error message.")
        case .update:
            pr.ci = .success
            events = event(.ciPassed, "CI")
            actions = [PanelAction(id: UUID(), title: "Run Deploy Preview", run: {}, quiet: {})]
        case .note:
            break
        }
        let model = PanelModel(pr: pr, events: events, alert: true, account: "@dana", actions: actions)
        model.me = "dana"
        if c == .note {
            model.note = ("Example message", "PullPing's own messages look like this, for example when an automation changed.")
            model.actions = [PanelAction(id: UUID(), title: "Notification Settings") {}]
        }
        return model
    }

    /// One pop-up per kind of text, for the review renders (`test_renderStyles` › Pop-up text): a bot's markdown mention, a
    /// review-comment mention, review requested, re-review, changes requested, CI failed, conflicts, ready to merge, a new
    /// issue, three updates in one panel, a snoozed pop-up back, and a note. Public-clean, fixed data; never saved.
    static func textScenarios(now: Date = Date()) -> [(name: String, model: PanelModel)] {
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func model(_ name: String, number: Int, title: String, branch: String?, author: String = "riley", roles: Set<Role> = [.commenter],
                   _ events: [PREvent], edit: (inout TrackedPR) -> Void = { _ in }) -> (name: String, model: PanelModel) {
            var pr = TrackedPR(id: "TEXT-\(name)", accountID: Fixtures.personal.id, firstTrackedAt: ago(3000))
            (pr.repo, pr.number, pr.title, pr.headRef, pr.authorLogin, pr.roles) = ("acme/api", number, title, branch, author, roles)
            pr.url = URL(string: "https://example.com/acme/api/pull/\(number)")!
            pr.mergeState = "CLEAN"
            pr.checks = (1...9).map { CheckSummary(name: "check-\($0)", state: .success, url: nil) }
            pr.ci = .success
            edit(&pr)
            let model = PanelModel(pr: pr, events: events.map { var e = $0; e.prID = pr.id; return e }, alert: true, account: nil)
            model.me = "dana"
            return (name, model)
        }
        func event(_ id: String, _ kind: EventKind, _ actor: String, _ minutes: Double, _ summary: String = "", body: String? = nil,
                   path: String? = nil) -> PREvent {
            var e = PREvent(id: id, prID: "", kind: kind, actor: actor, at: ago(minutes), summary: summary, url: nil, isOwn: false)
            e.excerpt = body.flatMap { PopupText.excerpt($0, me: "dana") }
            e.path = path
            return e
        }
        let botBody = """
            **Claude finished @dana's task in 18s** —— [View job](https://example.com/acme/api/actions/runs/1)

            ---
            ### Summary
            Added `RateLimiter` and a migration for `export_limits`.

            @dana the migration touches live data — needs your OK before merge.
            """
        let issue = model("issue", number: 88, title: "Hidden rows come back after waking from sleep on a second display", branch: nil, author: "sam", roles: [],
                          [event("opened:I", .issueOpened, "sam", 60, "### Describe the bug",
                                 body: "### Describe the bug\nAfter waking from sleep with an external display connected, every hidden row shows again until I toggle twice.\n\n**Version:** 1.8.1")]) {
            $0.isIssue = true
            $0.watched = true
        }
        let review = "@dana is this the retry policy we agreed for the sync? I think we said max 5 with jitter\n(+2 more)"
        let snoozed = model("snoozed", number: 230, title: "Retry the sync forever on 429?", branch: "fix/sync-retry",
                            [event("mention:R2", .mentioned, "sam", 62, "src/sync/job.go: @dana is this…", body: review, path: "src/sync/job.go")])
        snoozed.1.snoozedAt = ago(60)
        return [
            model("mention-bot", number: 214, title: "Retry flaky uploads with backoff", branch: "fix/upload-retry",
                  [event("C1", .mentioned, "claude", 2, "**Claude finished @dana's task in 18s** —— [View job](…)", body: botBody)]),
            model("mention-review", number: 230, title: "Retry the sync forever on 429?", branch: "fix/sync-retry",
                  [event("mention:R1", .mentioned, "sam", 6, "src/sync/job.go: @dana is this…", body: review, path: "src/sync/job.go")]),
            model("review-requested", number: 812, title: "Add dark mode to the settings page", branch: "feat/settings-dark-mode",
                  roles: [.reviewRequested], [event("rr:1", .reviewRequested, "riley", 0)]) { $0.ci = .pending },
            model("re-review", number: 250, title: "Cache parsed config between runs", branch: "feat/config-cache", roles: [.reviewer],
                  [event("head:9f2c1ab", .newCommits, "riley", 15, "pushed 9f2c1ab")]) {
                $0.headOID = "9f2c1ab"
                $0.myReview = MyReview(state: "CHANGES_REQUESTED", commitOID: "1111111", submittedAt: ago(2 * 1440))
            },
            model("changes-requested", number: 25, title: "Pop-ups: show repo, branch and what a mention says", branch: "feat/popup-clarity",
                  author: "dana", roles: [.author],
                  [event("R3", .reviewChangesRequested, "jordan", 3, "**Please split the migration**…",
                         body: "**Please split the migration** into its own PR — it touches live data and I want it reviewed separately.")]) {
                $0.reviewDecision = "CHANGES_REQUESTED"
            },
            model("ci-failed", number: 290, title: "Batch the sync requests", branch: "feature/sync-batches", author: "dana", roles: [.author],
                  [event("ci:a:failure", .ciFailed, "CI", 0, "build, lint, test-unit, test-ui, docs")]) {
                $0.ci = .failure
                $0.checks = ["build", "lint", "test-unit", "test-ui", "docs"].map { CheckSummary(name: $0, state: .failure, url: nil) }
                    + (1...4).map { CheckSummary(name: "shard-\($0)", state: .success, url: nil) }
            },
            model("conflicts", number: 290, title: "Batch the sync requests", branch: "feature/sync-batches", author: "dana", roles: [.author],
                  [event("conflict:a", .conflicts, "CI", 4, "conflicts with the base branch")]) { $0.mergeState = "DIRTY" },
            model("ready", number: 61, title: "Group block: fix height when 2 rows open", branch: "fix/group-height", author: "dana", roles: [.author],
                  [event("ready:a", .readyToMerge, "CI", 0)]) {
                $0.reviewDecision = "APPROVED"
                $0.reviewers = [ReviewSummary(login: "jordan", state: "APPROVED", submittedAt: ago(5), requested: false)]
            },
            issue,
            model("coalesced", number: 214, title: "Retry flaky uploads with backoff", branch: "fix/upload-retry",
                  [event("head:4e1d0aa", .newCommits, "riley", 3, "pushed 4e1d0aa"),
                   event("C2", .mentioned, "jordan", 2, "@dana can you OK the migration?", body: "@dana can you OK the migration? It runs on live data tonight."),
                   event("ci:b:success", .ciPassed, "CI", 1)]),
            snoozed,
            ("note", sample(.note, id: "note:x")),
        ]
    }

    /// The group block of the renders: seven items, newest first, the first opened by a click and every other row closed.
    static func textDigest(now: Date = Date()) -> PanelModel {
        let all = textScenarios(now: now)
        let rows = ["mention-bot", "mention-review", "review-requested", "changes-requested", "ci-failed", "issue", "ready"]
            .compactMap { name in all.first { $0.name == name }?.model }
        let digest = PanelModel(pr: TrackedPR(id: NotificationPanels.digestID, accountID: Fixtures.personal.id, firstTrackedAt: now),
                                events: [], alert: true, account: nil)
        digest.style = .digest
        digest.rows = rows
        digest.block.expanded = rows[0].pr.id
        digest.block.closed = Set(rows.map(\.pr.id))  // urgent rows (fixes) start open: closed here so one row shows open
        digest.block.closed.remove(rows[0].pr.id)
        return digest
    }
}
