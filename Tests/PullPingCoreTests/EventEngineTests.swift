import XCTest
@testable import PullPingCore

final class EventEngineTests: XCTestCase {
    let account = UUID()

    func diff(_ old: TrackedPR?, _ s: PRSnapshot, requestedSearch: Bool = false, reviewedSearch: Bool = false, now: Date = t0) -> (pr: TrackedPR, events: [PREvent]) {
        EventEngine.diff(old: old, snapshot: s, me: me, accountID: account, inRequestedSearch: requestedSearch, inReviewedSearch: reviewedSearch, now: now)
    }

    /// A PR tracked before `t0`.
    func tracked(_ s: PRSnapshot = snap()) -> TrackedPR { diff(nil, s, now: t0.addingTimeInterval(-3600)).pr }

    func loud(_ events: [PREvent]) -> [PREvent] { events.filter { !$0.isOwn } }

    func testNewPRSeededTimelineIsSilent() {
        let s = snap(timeline: [node("IC_1", by: "alice", at: t0.addingTimeInterval(-600), body: "Nice"),
                                node("PRR_1", "PullRequestReview", by: "carol", at: t0.addingTimeInterval(-300), review: "APPROVED")])
        let (pr, events) = diff(nil, s)
        XCTAssertEqual(events.map(\.kind), [.comment, .reviewApproved])
        XCTAssertTrue(loud(events).isEmpty)
        XCTAssertEqual(pr.firstTrackedAt, t0)
        XCTAssertEqual(pr.roles, [])
    }

    /// Session discovery needs it; a refresh that does not say keeps it.
    func testKeepsWhenTheItemWasOpened() {
        var s = snap()
        s.createdAt = t0.addingTimeInterval(-7200)
        let pr = tracked(s)
        XCTAssertEqual(pr.createdAt, s.createdAt)
        s.createdAt = nil
        XCTAssertEqual(diff(pr, s).pr.createdAt, t0.addingTimeInterval(-7200))
    }

    func testNewPRWithMeRequestedEmitsOneReviewRequested() {
        let (pr, events) = diff(nil, snap(requested: [me]), requestedSearch: true)
        XCTAssertEqual(loud(events).map(\.kind), [.reviewRequested])
        XCTAssertEqual(events.first?.actor, "bob")
        XCTAssertEqual(events.first?.id, "rr:dana:\(iso(t0))")
        XCTAssertTrue(pr.roles.contains(.reviewRequested))
    }

    func testNewPRAssignedAndMentioned() {
        let s = snap(assignees: [me], timeline: [
            node("IC_1", by: "alice", at: t0.addingTimeInterval(-600), body: "@dana can you look?"),
            node("IC_2", by: "carol", at: t0.addingTimeInterval(-90_000), body: "old ping @dana"),
        ], body: "Fixes it. cc @DANA")
        let (pr, events) = diff(nil, s)
        XCTAssertEqual(loud(events).map(\.id), ["IC_1", "assign:dana:\(iso(t0))", "body:PR_1"])
        XCTAssertEqual(loud(events).map(\.kind), [.mentioned, .assigned, .mentioned])
        XCTAssertTrue(events.first { $0.id == "IC_2" }!.isOwn)  // older than 24 h: seeded, silent
        XCTAssertTrue(pr.roles.isSuperset(of: [.assigned, .mentioned]))
    }

    func testMyNewPRNeverNotifiesMe() {
        let (pr, events) = diff(nil, snap(author: me, assignees: [me], body: "@dana self note"))
        XCTAssertTrue(loud(events).isEmpty)
        XCTAssertTrue(pr.roles.contains(.author))
    }

    func testOwnCommentIsOwn() {
        let (pr, events) = diff(tracked(), snap(timeline: [node("IC_1", by: "Dana", at: t0, body: "Fixed")]))
        XCTAssertEqual(events.map(\.isOwn), [true])
        XCTAssertTrue(pr.roles.contains(.commenter))
    }

    /// A dismissed item stays away until someone else does something new on it, and then asks only for that.
    func testDismissedComesBackOnSomethingNewByOthers() {
        var old = tracked(snap(requested: [me]))
        old.roles.insert(.reviewRequested)
        Attention.dismiss(&old, now: t0)
        XCTAssertNil(Attention.needReason(old))
        XCTAssertEqual(Attention.unread(old), 0)
        func hidden(_ s: PRSnapshot) -> Bool { diff(old, s).pr.hidden }
        XCTAssertTrue(hidden(snap(requested: [me])), "nothing new")
        XCTAssertTrue(hidden(snap(requested: [me], timeline: [node("IC_1", by: "Dana", at: t0, body: "Mine")])), "my own comment")
        XCTAssertTrue(hidden(snap(ci: .failure, requested: [me])), "checks on someone else's pull request")
        XCTAssertFalse(hidden(snap(requested: [me], timeline: [node("IC_1", by: "alice", at: t0, body: "Ping")])), "a comment")
        XCTAssertFalse(hidden(snap(head: "bbb2222", requested: [me])), "a push")

        old.roles = [.author]
        func back(_ kind: EventKind, own: Bool = false) -> Bool {
            Attention.bringsBack(PREvent(id: "E", prID: old.id, kind: kind, actor: "CI", at: t0, summary: "", url: nil, isOwn: own), old)
        }
        XCTAssertTrue(back(.ciFailed) && back(.conflicts) && back(.readyToMerge) && back(.merged), "my own pull request")
        XCTAssertFalse(back(.ciPassed) || back(.labeled) || back(.retitled) || back(.convertedToDraft) || back(.comment, own: true))
        old.reviewDecision = "APPROVED"
        (old.ci, old.mergeState) = (.success, "CLEAN")
        XCTAssertTrue(back(.ciPassed), "it can be merged now")
        old.remindAt = t0
        XCTAssertNotNil(Remind.fire(&old, now: t0))
        XCTAssertFalse(old.hidden, "a reminder I set comes back too")
    }

    func testCommentAndMention() {
        let (pr, events) = diff(tracked(), snap(timeline: [
            node("IC_1", by: "alice", at: t0, body: "Looks good\nmore"),
            node("IC_2", by: "bob", at: t0.addingTimeInterval(1), body: "ping @Dana!"),
        ]))
        XCTAssertEqual(events.map(\.kind), [.comment, .mentioned])
        XCTAssertEqual(events.first?.summary, "Looks good")
        XCTAssertTrue(loud(events).count == 2)
        XCTAssertTrue(pr.roles.contains(.mentioned))
    }

    func testMentionIsWholeWord() {
        XCTAssertTrue(EventEngine.mentions("hi @dana.", "dana"))
        XCTAssertTrue(EventEngine.mentions("(@DANA)", "dana"))
        XCTAssertFalse(EventEngine.mentions("hi @danax", "dana"))
        XCTAssertFalse(EventEngine.mentions("hi @dana-bot", "dana"))
        XCTAssertFalse(EventEngine.mentions("mail@dana", "dana"))
    }

    func testReviews() {
        var commented = node("PRR_3", "PullRequestReview", by: "carol", at: t0.addingTimeInterval(2), review: "COMMENTED")
        commented.commentCount = 3
        commented.commentPath = "Sources/Cache.swift"
        commented.commentBody = "Rename this\nplease"
        var reply = node("PRR_4", "PullRequestReview", by: "alice", at: t0.addingTimeInterval(3), review: "COMMENTED")
        reply.commentCount = 1
        reply.commentPath = "README.md"
        reply.commentBody = "Agreed"
        let (_, events) = diff(tracked(), snap(timeline: [
            node("PRR_1", "PullRequestReview", by: "alice", at: t0, body: "LGTM", review: "APPROVED"),
            node("PRR_2", "PullRequestReview", by: "bob", at: t0.addingTimeInterval(1), review: "CHANGES_REQUESTED"),
            commented, reply,
            node("PRR_5", "PullRequestReview", by: "bob", at: t0.addingTimeInterval(4), review: "DISMISSED"),
            node("PRR_6", "PullRequestReview", by: "bob", at: t0.addingTimeInterval(5), body: "@dana see inline", review: "COMMENTED"),
        ]))
        XCTAssertEqual(events.map(\.kind), [.reviewApproved, .reviewChangesRequested, .reviewCommented, .reviewCommented, .reviewCommented, .mentioned])
        XCTAssertEqual(events.map(\.summary), ["LGTM", "", "Sources/Cache.swift: Rename this (+2 more)", "README.md: Agreed", "@dana see inline", "@dana see inline"])
        XCTAssertEqual(events.last?.id, "mention:PRR_6")
    }

    func testNewCommitsByOthersNotifyMineAreSilent() {
        let old = tracked()
        let bob = diff(old, snap(head: "bbb2222")).events
        XCTAssertEqual(bob.map(\.kind), [.newCommits])
        XCTAssertEqual(bob.first?.id, "head:bbb2222")
        XCTAssertFalse(bob[0].isOwn)
        var mine = snap(head: "ccc3333")
        mine.headAuthorLogin = me
        XCTAssertEqual(diff(old, mine).events.map(\.isOwn), [true])
    }

    func testForcePushReplacesHeadEvent() {
        var push = node("HFP_1", "HeadRefForcePushedEvent", by: "bob", at: t0)
        push.detail = "bbb2222"
        let events = diff(tracked(), snap(head: "bbb2222", timeline: [push])).events
        XCTAssertEqual(events.map(\.id), ["HFP_1"])
        XCTAssertEqual(events.first?.summary, "force-pushed bbb2222")
    }

    func testCITransitionsAndHeadReset() {
        var pr = tracked(snap(ci: .pending))
        var events: [PREvent]
        (pr, events) = diff(pr, snap(ci: .success))
        XCTAssertEqual(events.map(\.kind), [.ciPassed])
        XCTAssertEqual(events.first?.actor, "CI")
        var failing = snap(ci: .failure)
        failing.checks = [CheckSummary(name: "build", state: .success, url: nil), CheckSummary(name: "lint", state: .failure, url: URL(string: "https://ci.example.com/lint"))]
        (pr, events) = diff(pr, failing)
        XCTAssertEqual(events.map(\.kind), [.ciFailed])
        XCTAssertEqual(events.first?.summary, "lint")
        XCTAssertEqual(events.first?.url, URL(string: "https://ci.example.com/lint"))
        (pr, events) = diff(pr, failing)
        XCTAssertTrue(events.isEmpty)  // no transition
        (pr, events) = diff(pr, snap(head: "bbb2222", ci: .pending))
        XCTAssertEqual(events.map(\.kind), [.newCommits])  // head change resets CI silently
        XCTAssertEqual(pr.ci, .pending)
        (pr, events) = diff(pr, snap(head: "bbb2222", ci: .success))
        XCTAssertEqual(events.map(\.id), ["ci:bbb2222:success"])
    }

    func testDuplicateNodeAcrossDiffsIsOneEvent() {
        let s = snap(timeline: [node("IC_1", by: "alice", at: t0, body: "Hi")])
        let first = diff(tracked(), s)
        XCTAssertEqual(first.events.count, 1)
        XCTAssertTrue(diff(first.pr, s).events.isEmpty)
    }

    func testMergedAndClosedSameMinuteIsOnlyMerged() {
        let (pr, events) = diff(tracked(), snap(timeline: [
            node("ME_1", "MergedEvent", by: "carol", at: t0),
            node("CE_1", "ClosedEvent", by: "carol", at: t0.addingTimeInterval(5)),
        ], state: .merged))
        XCTAssertEqual(events.map(\.kind), [.merged])
        XCTAssertTrue(pr.seenEventIDs.contains("CE_1"))
        XCTAssertEqual(pr.state, .merged)
    }

    func testOtherTimelineKinds() {
        var rename = node("RT_1", "RenamedTitleEvent", by: "bob", at: t0.addingTimeInterval(5))
        rename.detail = "New title"
        let kinds = diff(tracked(), snap(timeline: [
            node("RFR_1", "ReadyForReviewEvent", by: "bob", at: t0),
            node("CTD_1", "ConvertToDraftEvent", by: "bob", at: t0.addingTimeInterval(1)),
            node("CE_1", "ClosedEvent", by: "bob", at: t0.addingTimeInterval(2)),
            node("RE_1", "ReopenedEvent", by: "bob", at: t0.addingTimeInterval(3)),
            node("RD_1", "ReviewDismissedEvent", by: "bob", at: t0.addingTimeInterval(4)),
            rename,
        ])).events.map(\.kind)
        XCTAssertEqual(kinds, [.readyForReview, .convertedToDraft, .closed, .reopened, .reviewDismissed, .retitled])
    }

    func testLabelEventsOnPullRequests() {
        var added = node("LE_1", "LabeledEvent", by: "alice", at: t0)
        added.detail = "bug"
        var removed = node("UNLE_1", "UnlabeledEvent", by: "alice", at: t0.addingTimeInterval(1))
        removed.detail = "needs-triage"
        let events = diff(tracked(), snap(timeline: [added, removed])).events
        XCTAssertEqual(events.map(\.kind), [.labeled, .labeled])
        XCTAssertEqual(events.map(\.summary), ["added bug", "removed needs-triage"])
        XCTAssertFalse(events.contains(where: \.isOwn))
    }

    func testIssueClosedReasonLabelsAndAssignment() {
        var s = snap(author: me)
        s.isIssue = true
        let old = tracked(s)
        XCTAssertTrue(old.isIssue)
        var closed = node("CE_1", "ClosedEvent", by: "alice", at: t0)
        closed.detail = "not planned"
        var label = node("LE_1", "LabeledEvent", by: "alice", at: t0.addingTimeInterval(1))
        label.detail = "wontfix"
        s.timeline = [closed, label]
        s.state = .closed
        s.stateReason = "NOT_PLANNED"
        s.assignees = [me]
        let (pr, events) = diff(old, s)
        XCTAssertEqual(events.map(\.kind), [.closed, .labeled, .assigned])
        XCTAssertEqual(events.map(\.summary), ["as not planned", "added wontfix", ""])
        XCTAssertTrue(pr.isIssue)
        XCTAssertEqual(pr.stateReason, "NOT_PLANNED")
        XCTAssertTrue(pr.roles.isSuperset(of: [.author, .assigned]))
        // A pull request's ClosedEvent carries no reason.
        let prClosed = diff(tracked(), snap(timeline: [node("CE_2", "ClosedEvent", by: "bob", at: t0)])).events
        XCTAssertEqual(prClosed.map(\.summary), [""])
    }

    /// A new issue in a repository I watch, opened by someone else after watching began: one `issueOpened`, its first event.
    func testIssueOpenedInAWatchedRepository() {
        let since = t0.addingTimeInterval(-3600)
        func issue(author: String = "alice", created: Date? = t0.addingTimeInterval(-60), isIssue: Bool = true) -> PRSnapshot {
            var s = snap("I_1", author: author, timeline: [node("IC_1", by: "carol", at: t0.addingTimeInterval(-30), body: "@dana fyi")],
                         body: "\n  The list crashes when empty.\nSteps: …")
            (s.isIssue, s.createdAt) = (isIssue, created)
            return s
        }
        func opened(_ s: PRSnapshot, old: TrackedPR? = nil, watchedSince: Date? = since) -> [PREvent] {
            EventEngine.diff(old: old, snapshot: s, me: me, accountID: account, inRequestedSearch: false, inReviewedSearch: false,
                             watchedSince: watchedSince, now: t0).events.filter { $0.kind == .issueOpened }
        }
        let (pr, events) = EventEngine.diff(old: nil, snapshot: issue(), me: me, accountID: account, inRequestedSearch: false, inReviewedSearch: false,
                                            watchedSince: since, now: t0)
        XCTAssertEqual(events.map(\.kind), [.issueOpened, .mentioned])
        let event = try! XCTUnwrap(events.first)
        XCTAssertEqual([event.id, event.actor, event.summary], ["opened:I_1", "alice", "The list crashes when empty."])
        XCTAssertEqual(event.at, t0.addingTimeInterval(-60))
        XCTAssertFalse(event.isOwn)
        XCTAssertNil(event.seeded)
        XCTAssertEqual(pr.events.first, event)
        XCTAssertEqual(opened(issue(created: since)).count, 1, "at the moment watching began")
        XCTAssertTrue(opened(issue(created: since.addingTimeInterval(-1))).isEmpty, "already open when watching began")
        XCTAssertTrue(opened(issue(author: "Dana")).isEmpty, "mine")
        XCTAssertTrue(EventEngine.diff(old: nil, snapshot: issue(author: "Dana-Work"), me: me, accountID: account, inRequestedSearch: false,
                                       inReviewedSearch: false, watchedSince: since, ownLogins: ["dana-work"], now: t0)
                        .events.filter { $0.kind == .issueOpened }.isEmpty, "opened from my other account")
        XCTAssertTrue(opened(issue(), old: pr).isEmpty, "not new")
        XCTAssertTrue(opened(issue(), watchedSince: nil).isEmpty, "not watched")
        XCTAssertTrue(opened(issue(created: nil)).isEmpty, "no creation date")
        XCTAssertTrue(opened(issue(isIssue: false)).isEmpty, "a pull request")
    }

    func testRequestRemovedDropsRoleWithoutEvent() {
        let old = diff(tracked(), snap(requested: [me]), requestedSearch: true).pr
        XCTAssertTrue(old.roles.contains(.reviewRequested))
        let (pr, events) = diff(old, snap())
        XCTAssertTrue(events.isEmpty)
        XCTAssertFalse(pr.roles.contains(.reviewRequested))
    }

    func testTeamRequestNeedsRequestedSearch() {
        let old = tracked()
        let silent = diff(old, snap(teams: ["core"]), requestedSearch: false)
        XCTAssertTrue(silent.events.isEmpty)
        XCTAssertFalse(silent.pr.roles.contains(.teamReviewRequested))
        let (pr, events) = diff(old, snap(teams: ["core"]), requestedSearch: true)
        XCTAssertEqual(events.map(\.kind), [.reviewRequested])
        XCTAssertEqual(events.first?.summary, "via team core")
        XCTAssertTrue(pr.roles.contains(.teamReviewRequested))
    }

    func testReviewerRoleAndWatermark() {
        let (pr, _) = diff(tracked(), snap(timeline: [node("IC_1", by: "alice", at: t0.addingTimeInterval(500))], updatedAt: t0), reviewedSearch: true)
        XCTAssertTrue(pr.roles.contains(.reviewer))
        XCTAssertEqual(pr.lastSeenAt, t0.addingTimeInterval(500))
    }

    func testNodesOlderThanTheWatermarkStaySilentAfterSeenEviction() {
        var old = tracked()  // watermark t0
        old.seenEventIDs = (0..<300).map { "newer-\($0)" }  // IC_old was evicted from the 300 cap
        let s = snap(timeline: [node("IC_old", by: "alice", at: t0.addingTimeInterval(-7200)),
                                node("IC_new", by: "alice", at: t0.addingTimeInterval(-30))])
        XCTAssertEqual(diff(old, s).events.map(\.id), ["IC_new"])
    }

    func testCaps() {
        var old = tracked()
        old.seenEventIDs = (0..<300).map { "old-\($0)" }
        old.events = (0..<50).map { PREvent(id: "old-\($0)", prID: "PR_1", kind: .comment, actor: "alice", at: t0, summary: "", url: nil, isOwn: false) }
        let timeline = (0..<5).map { node("IC_new_\($0)", by: "bob", at: t0.addingTimeInterval(Double($0))) }
        let pr = diff(old, snap(timeline: timeline)).pr
        XCTAssertEqual(pr.seenEventIDs.count, 300)
        XCTAssertEqual(pr.seenEventIDs.last, "IC_new_4")
        XCTAssertEqual(pr.events.count, 50)
        XCTAssertEqual(pr.events.last?.id, "IC_new_4")
        XCTAssertEqual(pr.events.first?.id, "old-5")
    }

    func testConflictsOncePerHead() {
        func conflicted(_ head: String, _ mergeState: String = "DIRTY") -> PRSnapshot {
            var s = snap(author: me, head: head)
            s.mergeState = mergeState
            return s
        }
        var pr = tracked(conflicted("aaa1111", "CLEAN"))
        var events: [PREvent]
        (pr, events) = diff(pr, conflicted("aaa1111"))
        XCTAssertEqual(loud(events).map(\.id), ["conflict:aaa1111"])
        XCTAssertEqual(events.first.map { [$0.kind.label, $0.actor] }, ["Conflicts", "CI"])
        (pr, events) = diff(pr, conflicted("aaa1111", "UNKNOWN"))
        (pr, events) = diff(pr, conflicted("aaa1111"))
        XCTAssertEqual(events.filter { $0.kind == .conflicts }, [], "same head: once")
        (pr, events) = diff(pr, conflicted("bbb2222"))
        XCTAssertEqual(events.filter { $0.kind == .conflicts }.map(\.id), ["conflict:bbb2222"], "a push that still conflicts")
        // Already conflicted when last refreshed (e.g. before 0.7.0): no event.
        XCTAssertEqual(diff(tracked(conflicted("ccc3333")), conflicted("ccc3333")).events.filter { $0.kind == .conflicts }, [])
    }

    /// GitHub reports a closed or merged pull request as DIRTY once the base moves on: no conflict (or CI) event then, and one
    /// again when it is reopened still conflicted.
    func testNoConflictOrCIEventOnceClosedOrMerged() {
        func mine(_ state: PRState, _ mergeState: String, ci: CIState = .pending) -> PRSnapshot {
            var s = snap(author: me, ci: ci, state: state)
            s.mergeState = mergeState
            return s
        }
        for state in [PRState.closed, .merged] {
            let (_, events) = diff(tracked(mine(.open, "CLEAN")), mine(state, "DIRTY", ci: .failure))
            XCTAssertEqual(events.filter { [.conflicts, .ciFailed, .ciPassed].contains($0.kind) }, [], "\(state)")
        }
        let open = diff(tracked(mine(.open, "CLEAN")), mine(.open, "DIRTY")).events
        XCTAssertEqual(loud(open).map(\.kind), [.conflicts], "open and conflicted still fires")
        let closed = diff(tracked(mine(.open, "CLEAN")), mine(.closed, "DIRTY")).pr
        let reopened = diff(closed, mine(.open, "DIRTY"), now: t0.addingTimeInterval(60)).events
        XCTAssertEqual(reopened.filter { $0.kind == .conflicts }.map(\.id), ["conflict:aaa1111"], "reopened still conflicted")
    }

    /// CI passed (or the approval came) while mergeStateStatus was still UNKNOWN: Ready to merge fires once it resolves.
    func testReadyToMergeWhenMergeStateResolves() {
        func mine(_ ci: CIState, _ mergeState: String, head: String = "aaa1111") -> PRSnapshot {
            var s = snap(author: me, head: head, ci: ci)
            s.reviewDecision = "APPROVED"
            s.mergeState = mergeState
            s.autoMerge = false
            return s
        }
        var pr = tracked(mine(.pending, "UNKNOWN"))
        var events: [PREvent]
        (pr, events) = diff(pr, mine(.success, "UNKNOWN"))
        XCTAssertEqual(events.map(\.kind), [.ciPassed])
        XCTAssertNil(Notify.reason(events[0], pr: pr, updates: UpdateRules()), "not mergeable yet: Activity only")
        (pr, events) = diff(pr, mine(.success, "CLEAN"))
        XCTAssertEqual(events.map(\.id), ["ready:aaa1111"])
        XCTAssertEqual(events.first.map { [$0.kind.label, $0.actor] }, ["Ready to merge", "CI"])
        XCTAssertEqual(Notify.reason(events[0], pr: pr, updates: .everything), .readyToMerge)
        XCTAssertEqual(diff(pr, mine(.success, "CLEAN")).events, [], "once")
        // CI passing straight into a clean state says it itself: no second event.
        (pr, events) = diff(pr, mine(.pending, "UNKNOWN", head: "bbb2222"))
        (pr, events) = diff(pr, mine(.success, "CLEAN", head: "bbb2222"))
        XCTAssertEqual(events.map(\.kind), [.ciPassed])
        XCTAssertEqual(Notify.reason(events[0], pr: pr, updates: .everything), .readyToMerge)
    }

    // MARK: ignoreBots

    func botDiff(_ old: TrackedPR?, _ s: PRSnapshot, ignoreBots: Bool) -> (pr: TrackedPR, events: [PREvent]) {
        EventEngine.diff(old: old, snapshot: s, me: me, accountID: account, inRequestedSearch: false, inReviewedSearch: false,
                         ignoreBots: ignoreBots, now: t0)
    }

    func botNode(_ id: String, _ type: String = "IssueComment", body: String = "", review: String? = nil) -> TimelineNode {
        var n = node(id, type, by: "claude", at: t0, body: body, review: review)
        n.actorIsBot = true
        return n
    }

    func testBotMentionSilentWithIgnoreBots() {
        let s = snap(author: me, timeline: [botNode("IC_1", body: "@dana done"), botNode("PRR_1", "PullRequestReview", body: "LGTM", review: "COMMENTED")])
        let (pr, events) = botDiff(tracked(snap(author: me)), s, ignoreBots: true)
        XCTAssertEqual(events.map(\.kind), [.mentioned, .reviewCommented])
        XCTAssertEqual(events.map(\.isOwn), [true, true])
        XCTAssertEqual(events.map(\.bot), [true, true])
        XCTAssertNil(events[0].seeded)
        XCTAssertFalse(pr.roles.contains(.mentioned), "a bot's mention doesn't make me mentioned")
        XCTAssertTrue(events.allSatisfy { Notify.reason($0, pr: pr, updates: .everything) == nil })
        XCTAssertEqual(Attention.unread(pr), 0)
        XCTAssertEqual(ActivityEntry.Quiet.reason(events[0], pr: pr, settings: AppSettings(), offered: false, now: t0), .bot)
        XCTAssertNil(ActivityEntry(event: events[0], pr: pr, account: me, panel: .notShown, quiet: .bot, phone: false, updates: .everything, at: t0).own)
    }

    func testBotMentionNotifiesWithoutIgnoreBots() {
        let (pr, events) = botDiff(tracked(snap(author: me)), snap(author: me, timeline: [botNode("IC_1", body: "@dana done")]), ignoreBots: false)
        XCTAssertEqual(events.map(\.isOwn), [false])
        XCTAssertEqual(events.first?.bot, true)
        XCTAssertTrue(pr.roles.contains(.mentioned))
        XCTAssertEqual(Notify.reason(events[0], pr: pr, updates: .everything), .mentioned)
    }

    func testPeopleStayLoudWithIgnoreBots() {
        let events = botDiff(tracked(), snap(timeline: [node("IC_1", by: "alice", at: t0, body: "@dana look")]), ignoreBots: true).events
        XCTAssertEqual(events.map(\.isOwn), [false])
        XCTAssertNil(events.first?.bot)
    }

    func testBotOpenedPRBodyMentionSilent() {
        var s = snap(author: "dependabot", body: "cc @dana")
        s.authorIsBot = true
        XCTAssertEqual(loud(botDiff(nil, s, ignoreBots: true).events), [])
        XCTAssertEqual(loud(botDiff(nil, s, ignoreBots: false).events).map(\.kind), [.mentioned])
    }

    /// CI results go quiet; Ready to merge still comes, since a silenced CI pass doesn't say it.
    func testCIQuietWithIgnoreBotsButReadyToMergeStays() {
        func mine(_ ci: CIState, _ mergeState: String) -> PRSnapshot {
            var s = snap(author: me, ci: ci)
            s.reviewDecision = "APPROVED"
            s.mergeState = mergeState
            s.autoMerge = false
            return s
        }
        var pr = botDiff(nil, mine(.pending, "BLOCKED"), ignoreBots: true).pr
        var events: [PREvent]
        (pr, events) = botDiff(pr, mine(.failure, "BLOCKED"), ignoreBots: true)
        XCTAssertEqual(events.map(\.kind), [.ciFailed])
        XCTAssertEqual(events.map(\.isOwn), [true])
        XCTAssertNil(Notify.reason(events[0], pr: pr, updates: .everything))
        (pr, events) = botDiff(pr, mine(.success, "CLEAN"), ignoreBots: true)
        XCTAssertEqual(events.map(\.kind), [.ciPassed, .readyToMerge])
        XCTAssertEqual(events.map(\.isOwn), [true, false])
        XCTAssertEqual(Notify.reason(events[1], pr: pr, updates: .everything), .readyToMerge)
        // Off: CI failed notifies as before.
        let loudFail = botDiff(botDiff(nil, mine(.pending, "BLOCKED"), ignoreBots: false).pr, mine(.failure, "BLOCKED"), ignoreBots: false)
        XCTAssertEqual(loudFail.events.map(\.isOwn), [false])
        XCTAssertEqual(Notify.reason(loudFail.events[0], pr: loudFail.pr, updates: .everything), .ciFailed)
    }

    func testReviewTurnFieldsAreCopied() {
        var s = snap()
        s.myReview = MyReview(state: "APPROVED", commitOID: "aaa1111", submittedAt: t0)
        s.autoMerge = true
        let pr = diff(tracked(), s).pr
        XCTAssertEqual(pr.myReview, s.myReview)
        XCTAssertEqual(pr.autoMerge, true)
    }
}
