import XCTest
@testable import PullPingCore

/// The 0.7.0 rule: an event pops a panel only when it puts (or keeps) the item in Needs Me.
final class NotifyTests: XCTestCase {
    func event(_ kind: EventKind, summary: String = "", own: Bool = false) -> PREvent {
        PREvent(id: "E", prID: "P", kind: kind, actor: own ? me : "alice", at: t0, summary: summary, url: nil, isOwn: own)
    }

    /// My open pull request on head h2: approved, CI green, clean.
    func mine(_ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var p = TrackedPR(id: "P", accountID: UUID(), firstTrackedAt: t0)
        p.roles = [.author]
        p.headOID = "h2"
        p.reviewDecision = "APPROVED"
        p.ci = .success
        p.mergeState = "CLEAN"
        p.autoMerge = false
        change(&p)
        return p
    }

    func theirs(_ roles: Set<Role>, review: String? = nil, on commit: String = "h1") -> TrackedPR {
        var p = TrackedPR(id: "P", accountID: UUID(), firstTrackedAt: t0)
        p.roles = roles
        p.authorLogin = "bob"
        p.headOID = "h2"
        p.myReview = review.map { MyReview(state: $0, commitOID: commit, submittedAt: t0) }
        return p
    }

    /// As an untouched installation decides it.
    func reason(_ e: PREvent, _ pr: TrackedPR) -> NeedReason? { Notify.reason(e, pr: pr, updates: AppSettings().updates) }

    /// A merged or closed pull request asks for no review, fix or merge; what people say on it still counts.
    func testClosedOrMergedAsksNothingButTalk() {
        for state in [PRState.closed, .merged] {
            let pr = mine { $0.state = state; $0.mergeState = "DIRTY"; $0.ci = .failure }
            for kind in [EventKind.conflicts, .ciFailed, .reviewChangesRequested, .readyToMerge, .reviewRequested, .reviewReminder, .newCommits] {
                XCTAssertNil(reason(event(kind), pr), "\(kind) on \(state)")
            }
            XCTAssertEqual(reason(event(.comment), pr), .newComments)
            XCTAssertEqual(reason(event(.mentioned), pr), .mentioned)
            XCTAssertEqual(reason(event(.closed), pr), .update, "someone else closed or merged mine: an update, no turn")
            XCTAssertEqual(reason(event(.merged), pr), .update)
        }
        XCTAssertEqual(reason(event(.conflicts), mine { $0.mergeState = "DIRTY" }), .conflicts, "open: still a fix")
    }

    /// The lead (most asking) event picks the case, not the latest one.
    func testPopupCaseUsesTheLead() {
        let ci = PREvent(id: "E2", prID: "P", kind: .ciFailed, actor: "CI", at: t0, summary: "", url: nil, isOwn: false)
        XCTAssertEqual(Notify.popupCase([event(.comment), ci], pr: mine()), .fix)
        XCTAssertEqual(Notify.popupCase([event(.merged)], pr: mine()), .update)
    }

    func testReviewRequests() {
        XCTAssertEqual(reason(event(.reviewRequested), theirs([.reviewRequested])), .toReview)
        XCTAssertEqual(reason(event(.reviewRequested), theirs([.reviewRequested], review: "APPROVED", on: "h2")), .reReview)
        XCTAssertEqual(reason(event(.reviewRequested, summary: "via team core"), theirs([.teamReviewRequested])), .teamToReview)
        XCTAssertEqual(reason(event(.reviewReminder), theirs([.reviewRequested])), .toReview)
        XCTAssertEqual(reason(event(.reviewReminder), theirs([.reviewer], review: "CHANGES_REQUESTED")), .reReview)
        XCTAssertEqual(reason(event(.reviewReminder), theirs([.teamReviewRequested])), .teamToReview)
        XCTAssertEqual(reason(event(.readyForReview), theirs([.reviewRequested])), .toReview)
        XCTAssertNil(reason(event(.readyForReview), theirs([.commenter])))
    }

    /// A new issue in a repository I watch is to triage; comments on it are mine to answer, as on my own issues.
    func testIssuesInMyRepositories() {
        var watched = theirs([])
        (watched.isIssue, watched.watched) = (true, true)
        XCTAssertEqual(reason(event(.issueOpened), watched), .toTriage)
        XCTAssertEqual(reason(event(.comment), watched), .newComments)
        XCTAssertNil(reason(event(.issueOpened, own: true), watched))
        watched.watched = false
        XCTAssertNil(reason(event(.comment), watched), "an issue I only follow: Activity only")
    }

    func testPushesAndDismissalsOnlyForReReview() {
        XCTAssertEqual(reason(event(.newCommits), theirs([.reviewer], review: "CHANGES_REQUESTED")), .reReview)  // pushed since my review
        XCTAssertEqual(reason(event(.reviewDismissed), theirs([.reviewer], review: "DISMISSED")), .reReview)
        XCTAssertNil(reason(event(.newCommits), theirs([.reviewer], review: "APPROVED")), "approved, they pushed")
        XCTAssertNil(reason(event(.newCommits), theirs([.reviewer], review: "COMMENTED")), "commented only, they pushed")
        XCTAssertNil(reason(event(.newCommits), mine { $0.reviewDecision = "REVIEW_REQUIRED" }))
        XCTAssertNil(reason(event(.reviewDismissed), theirs([.commenter])), "a review dismissed elsewhere")
    }

    func testMyPullRequest() {
        XCTAssertEqual(reason(event(.reviewChangesRequested), mine { $0.reviewDecision = "CHANGES_REQUESTED" }), .changesRequested)
        XCTAssertEqual(reason(event(.ciFailed), mine { $0.ci = .failure }), .ciFailed)
        XCTAssertEqual(reason(event(.conflicts), mine { $0.mergeState = "DIRTY" }), .conflicts)
        XCTAssertEqual(reason(event(.comment), mine()), .newComments)
        XCTAssertEqual(reason(event(.reviewCommented), mine()), .newComments)
        XCTAssertEqual(reason(event(.ciPassed), mine()), .readyToMerge)
        XCTAssertEqual(reason(event(.reviewApproved), mine()), .readyToMerge)
        XCTAssertNil(reason(event(.reviewApproved), mine { $0.ci = .pending }), "approved while CI is still running")
        XCTAssertNil(reason(event(.ciPassed), mine { $0.reviewDecision = "REVIEW_REQUIRED" }), "CI passed, not mergeable yet")
        XCTAssertNil(reason(event(.ciPassed), mine { $0.autoMerge = true }), "auto-merge on")
        for kind in [EventKind.labeled, .retitled, .convertedToDraft, .newCommits] {
            XCTAssertNil(reason(event(kind), mine()), kind.rawValue)
        }
    }

    /// Every kind, on every item an existing user has: the update adds merged, closed and reopened by someone else on what is
    /// mine, and nothing else. (`UpdateRules(kinds: [])` is 0.14.1.)
    func testOnlyOutcomesOnMineAreNew() {
        var watched = theirs([]), assigned = theirs([.assigned]), opened = theirs([.author])
        (watched.isIssue, watched.watched, assigned.isIssue, opened.isIssue) = (true, true, true, true)
        let items: [(String, TrackedPR, mine: Bool)] = [
            ("my pull request", mine(), true), ("my draft", mine { $0.isDraft = true }, true), ("my issue", opened, true), ("assigned issue", assigned, true),
            ("watched issue", watched, false), ("to review", theirs([.reviewRequested]), false), ("reviewed", theirs([.reviewer], review: "APPROVED", on: "h2"), false),
            ("followed", theirs([.commenter]), false), ("no role", theirs([]), false),
        ]
        for (name, item, isMine) in items {
            for state in [PRState.open, .closed, .merged] {
                var item = item
                item.state = state
                for kind in EventKind.allCases where ![.discussionOpened, .pullOpened].contains(kind) {
                    let before = Notify.reason(event(kind), pr: item, updates: UpdateRules(kinds: []))
                    let added = before == nil && isMine && [.merged, .closed, .reopened, .answered].contains(kind)
                    XCTAssertEqual(reason(event(kind), item), added ? .update : before, "\(kind) on \(name), \(state)")
                    XCTAssertNil(reason(event(kind, own: true), item))
                }
            }
        }
    }

    /// The checklist: off means off, a ticked kind alerts on mine, a repository's own list replaces the default one there.
    func testUpdateRules() {
        let pr = mine { $0.repo = "Octo-Org/widgets"; $0.reviewDecision = "REVIEW_REQUIRED" }
        XCTAssertNil(Notify.reason(event(.merged), pr: pr, updates: UpdateRules(kinds: [.closed])))
        XCTAssertEqual(Notify.reason(event(.newCommits), pr: pr, updates: UpdateRules(kinds: [.newCommits])), .update)
        XCTAssertEqual(Notify.reason(event(.comment), pr: pr, updates: UpdateRules(kinds: [])), .newComments, "my turn whatever the checklist says")
        XCTAssertNil(Notify.reason(event(.reviewApproved), pr: pr, updates: .everything), "not mergeable yet: quiet as before")
        let rules = UpdateRules(kinds: [.merged], byRepo: ["octo-org/*": [.closed], "octo-org/widgets": [.labeled]])
        XCTAssertEqual(rules.kinds(for: "octo-org/Widgets"), [.labeled], "the repository over its owner")
        XCTAssertEqual(rules.kinds(for: "octo-org/docs"), [.closed])
        XCTAssertEqual(rules.kinds(for: "octo-org-evil/docs"), [.merged])
        XCTAssertNil(Notify.reason(event(.merged), pr: pr, updates: rules))
        XCTAssertEqual(Notify.reason(event(.labeled), pr: pr, updates: rules), .update)
    }

    /// A discussion: new ones by a person are an update, talk counts where I wrote, the rest of a watched one is quiet.
    func testDiscussions() {
        var item = theirs([])
        (item.isDiscussion, item.watched) = (true, true)
        XCTAssertEqual(reason(event(.discussionOpened), item), .update)
        var bot = event(.discussionOpened)
        bot.bot = true
        XCTAssertNil(reason(bot, item), "a bot's is quiet, whatever Ignore Bots says")
        for kind in [EventKind.comment, .closed, .reopened, .answered] { XCTAssertNil(reason(event(kind), item), "\(kind), only watched") }
        XCTAssertEqual(reason(event(.mentioned), item), .mentioned)
        for role in [Role.author, .commenter] {
            item.roles = [role]
            XCTAssertEqual(reason(event(.comment), item), .newComments)
            for kind in [EventKind.closed, .reopened, .answered] { XCTAssertEqual(reason(event(kind), item), .update) }
        }
    }

    func testOthersPullRequestsAndMentions() {
        for kind in [EventKind.comment, .reviewCommented, .reviewChangesRequested, .ciFailed, .conflicts, .ciPassed, .merged] {
            XCTAssertNil(reason(event(kind), theirs([.reviewer], review: "APPROVED", on: "h2")), kind.rawValue)
        }
        XCTAssertEqual(reason(event(.mentioned), theirs([.commenter])), .mentioned)
        XCTAssertEqual(reason(event(.assigned), theirs([.assigned])), .assigned)
        var issue = theirs([.assigned])
        issue.isIssue = true
        XCTAssertEqual(reason(event(.comment), issue), .newComments, "an issue assigned to me")
    }

    func testOwnEventsNeverAsk() {
        XCTAssertNil(reason(event(.comment, own: true), mine()))
        XCTAssertNil(reason(event(.reviewRequested, own: true), theirs([.reviewRequested])))
    }

    /// A Remind Me reminder asks for me on any item; it never chooses an agent task of its own.
    func testReminder() {
        XCTAssertEqual(reason(event(.reminder), mine()), .reminder)
        XCTAssertEqual(reason(event(.reminder), theirs([.commenter])), .reminder)
        XCTAssertEqual(Scenario.derive(events: [event(.reminder)], pr: theirs([.commenter])), .general)
    }
}
