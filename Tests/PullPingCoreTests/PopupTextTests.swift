import XCTest
@testable import PullPingCore

/// A pop-up's words: cleaned markdown, the mention first, who/where, a sentence per type.
final class PopupTextTests: XCTestCase {
    let bot = """
        **Claude finished @dana's task in 18s** —— [View job](https://github.com/octo-org/widgets/actions/runs/1)

        ---
        ### Summary
        Added `RateLimiter` and a migration for `limits`.

        @dana the migration touches live data — needs your OK before merge.
        """

    func testCleanMarkdown() {
        XCTAssertEqual(PopupText.clean(bot), """
            Claude finished @dana's task in 18s
            Summary
            Added RateLimiter and a migration for limits.
            @dana the migration touches live data — needs your OK before merge.
            """)
        XCTAssertEqual(PopupText.clean("See [#12](https://x/12) and ![shot](https://x/a.png)<!-- meta --> <details>hi</details>"), "See #12 and  hi")
        XCTAssertEqual(PopupText.clean("> quoted\n***\n```swift\nlet a = 1\n```"), "quoted\nlet a = 1")
        XCTAssertEqual(PopupText.clean("Use `Array<String>` when x < 5 and y > 3"), "Use Array<String> when x < 5 and y > 3", "not HTML")
    }

    /// A mention: the paragraph naming me comes first (not a bot's "finished @me's task" opener); ≤ 400 characters.
    func testExcerpt() {
        XCTAssertEqual(PopupText.excerpt(bot, me: "dana"),
                       "@dana the migration touches live data — needs your OK before merge. Claude finished @dana's task in 18s Summary Added RateLimiter and a migration for limits.")
        XCTAssertEqual(PopupText.excerpt("first\n\nsecond"), "first second")
        XCTAssertNil(PopupText.excerpt("---\n<!-- x -->"))
        let long = PopupText.excerpt(String(repeating: "word ", count: 200))!
        XCTAssertEqual(long.count, 400)
        XCTAssertTrue(long.hasSuffix("…"))
    }

    /// EventEngine keeps the cleaned body (`excerpt`) and a review comment's file (`path`); `summary` is unchanged.
    func testEngineFillsExcerptAndPath() {
        let old = EventEngine.diff(old: nil, snapshot: snap(), me: me, accountID: UUID(), inRequestedSearch: false, inReviewedSearch: false, now: t0).pr
        var review = node("R1", "PullRequestReview", by: "sam", at: t0.addingTimeInterval(60), review: "COMMENTED")
        (review.commentPath, review.commentBody, review.commentCount) = ("api/limits.go", "@dana is **this** the limit we agreed?", 3)
        let comment = node("C1", by: "claude", at: t0.addingTimeInterval(70), body: bot)
        let events = EventEngine.diff(old: old, snapshot: snap(timeline: [review, comment]), me: me, accountID: UUID(),
                                      inRequestedSearch: false, inReviewedSearch: false, now: t0.addingTimeInterval(80)).events
        let mention = events.first { $0.id == "mention:R1" }
        XCTAssertEqual(mention?.path, "api/limits.go")
        XCTAssertEqual(mention?.excerpt, "@dana is this the limit we agreed? (+2 more)")
        XCTAssertEqual(mention?.summary, "api/limits.go: @dana is **this** the limit we agreed? (+2 more)", "summary as before")
        XCTAssertEqual(events.first { $0.id == "C1" }?.excerpt?.hasPrefix("@dana the migration"), true)
    }

    func event(_ kind: EventKind, _ id: String = "E", actor: String = "sam", summary: String = "", path: String? = nil) -> PREvent {
        var e = PREvent(id: id, prID: "P", kind: kind, actor: actor, at: t0, summary: summary, url: nil, isOwn: false)
        e.path = path
        return e
    }

    func testContext() {
        let pull = TrackedPR(id: "P", accountID: UUID(), firstTrackedAt: t0)
        var issue = pull
        issue.isIssue = true
        XCTAssertEqual(PopupText.context(event(.mentioned, "C1", actor: "claude"), pr: pull), "claude mentioned you in a comment")
        XCTAssertEqual(PopupText.context(event(.mentioned, "mention:R1", path: "api/limits.go"), pr: pull),
                       "sam mentioned you in a review on api/limits.go")
        XCTAssertEqual(PopupText.context(event(.mentioned, "body:P"), pr: pull), "sam mentioned you in the PR description")
        XCTAssertEqual(PopupText.context(event(.reviewChangesRequested), pr: pull), "sam requested changes in a review")
        XCTAssertEqual(PopupText.context(event(.comment), pr: issue), "sam commented")
        XCTAssertNil(PopupText.context(event(.ciFailed, actor: "CI"), pr: pull))
        XCTAssertNil(PopupText.context(event(.reviewRequested), pr: pull))
    }

    func testSentences() {
        var pr = TrackedPR(id: "P", accountID: UUID(), firstTrackedAt: t0)
        pr.authorLogin = "riley"
        pr.checks = ["build", "lint", "e2e", "docs", "typecheck"].map { CheckSummary(name: $0, state: .failure, url: nil) }
        let now = t0.addingTimeInterval(2 * 86_400)
        func say(_ e: PREvent, _ reason: NeedReason?) -> String? { PopupText.sentence(e, reason: reason, pr: pr, now: now) }
        XCTAssertEqual(say(event(.ciFailed, actor: "CI"), .ciFailed), "5 checks failed: build · lint · e2e · +2")
        XCTAssertEqual(say(event(.reviewRequested, actor: "riley"), .toReview), "riley asked you to review")
        XCTAssertEqual(say(event(.reviewRequested, actor: "riley", summary: "via team core"), .teamToReview), "riley asked team core to review")
        XCTAssertEqual(say(event(.reviewRequested, actor: "riley", summary: PREvent.unknownTeam), .teamToReview), "riley asked your team to review")
        XCTAssertEqual(say(event(.conflicts, actor: "CI"), .conflicts), "Conflicts with the base branch")
        XCTAssertNil(say(event(.mentioned), .mentioned), "someone's words: the excerpt")
        pr.myReview = MyReview(state: "APPROVED", commitOID: "a", submittedAt: t0)
        XCTAssertEqual(say(event(.newCommits, actor: "riley", summary: "pushed 9f2c1ab"), .reReview),
                       "riley pushed 9f2c1ab after your review (you reviewed 2 d ago)")
        pr.checks = [CheckSummary(name: "build", state: .success, url: nil), CheckSummary(name: "test", state: .success, url: nil)]
        pr.reviewers = [ReviewSummary(login: "jordan", state: "APPROVED", submittedAt: t0, requested: false)]
        XCTAssertEqual(say(event(.readyToMerge, actor: "CI"), .readyToMerge), "Approved by jordan · 2 of 2 checks passed")
        XCTAssertNil(say(event(.reviewApproved), nil), "an approval that doesn't make it ready keeps its words")
        XCTAssertEqual(PopupText.age(t0, now: t0.addingTimeInterval(7200)), "2 h")
        XCTAssertEqual(say(event(.merged, actor: "riley"), nil), "riley merged it")
        XCTAssertEqual(say(event(.closed, actor: "riley"), nil), "riley closed it without merging")
        pr.isIssue = true
        XCTAssertEqual(say(event(.closed, actor: "riley", summary: "as not planned"), nil), "riley closed it as not planned")
    }

    /// Every reason has a next step; a merge or close shown without one says "Nothing to do"; a closed item says it is closed.
    func testNextStep() {
        var pr = TrackedPR(id: "P", accountID: UUID(), firstTrackedAt: t0)
        for reason in NeedReason.allCases {
            XCTAssertFalse(PopupText.next(event(.comment), reason: reason, pr: pr)?.isEmpty ?? true, "\(reason) has a next step")
        }
        XCTAssertEqual(PopupText.next(event(.conflicts, actor: "CI"), reason: .conflicts, pr: pr), "Update the branch and resolve the conflicts")
        XCTAssertEqual(PopupText.next(event(.reviewRequested), reason: .toReview, pr: pr), "Review it")
        XCTAssertNil(PopupText.next(event(.newCommits), reason: nil, pr: pr), "a reasonless update: its Run button is the step")
        pr.state = .merged
        XCTAssertEqual(PopupText.next(event(.merged), reason: nil, pr: pr), "Nothing to do")
        XCTAssertEqual(PopupText.next(event(.comment), reason: .newComments, pr: pr), "Read and reply (already merged)")
        pr.state = .closed
        XCTAssertEqual(PopupText.next(event(.closed), reason: nil, pr: pr), "Nothing to do; reopen it if the change is still needed")
        XCTAssertEqual(PopupText.kindTitle(event(.closed), pr: pr), "Closed without merging")
        XCTAssertEqual(PopupText.kindTitle(event(.merged), pr: pr), "Merged")
        pr.isIssue = true
        XCTAssertEqual(PopupText.next(event(.closed), reason: nil, pr: pr), "Nothing to do")
        XCTAssertEqual(PopupText.kindTitle(event(.closed), pr: pr), "Closed")
    }

    /// My own open question in a category that takes answers can be settled by marking one.
    func testNextStepForMyQuestion() {
        var pr = TrackedPR(id: "D", accountID: UUID(), firstTrackedAt: t0)
        pr.isDiscussion = true
        pr.roles = [.author]
        pr.answered = false
        XCTAssertEqual(PopupText.next(event(.comment), reason: .newComments, pr: pr), "Reply or mark an answer")
        pr.answered = nil  // the category takes no answers
        XCTAssertEqual(PopupText.next(event(.comment), reason: .newComments, pr: pr), "Read and reply")
        pr.answered = false
        pr.roles = [.commenter]
        XCTAssertEqual(PopupText.next(event(.comment), reason: .newComments, pr: pr), "Read and reply")
    }
}
