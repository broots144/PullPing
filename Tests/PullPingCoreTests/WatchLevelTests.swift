import XCTest
@testable import PullPingCore

/// Level Everything (`IssueWatch.everything`): which repositories have it, what it lets alert, and what lights the menu-bar dot.
final class WatchLevelTests: XCTestCase {
    func settings(_ change: (inout AppSettings) -> Void = { _ in }) -> AppSettings {
        var s = AppSettings()
        change(&s)
        return s
    }

    /// "widgets": tracked only because it is watched.
    func pull(id: String = "P", _ change: (inout TrackedPR) -> Void = { _ in }) -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: UUID(), firstTrackedAt: t0)
        (pr.repo, pr.authorLogin, pr.foundByList) = ("octo-org/widgets", "alice", true)
        change(&pr)
        return pr
    }

    func event(_ kind: EventKind, _ change: (inout PREvent) -> Void = { _ in }) -> PREvent {
        var e = PREvent(id: "E-\(kind.rawValue)", prID: "P", kind: kind, actor: "bob", at: t0, summary: "", url: nil, isOwn: false)
        if [.ciPassed, .ciFailed].contains(kind) { (e.actor, e.bot) = ("CI", true) }
        change(&e)
        return e
    }

    // MARK: Which repositories

    func testTheMostSpecificEntryDecides() {
        let s = settings {
            $0.watchedIssueRepos = ["octo-org/*", "octo-org/quiet", "acme/loud", "acme/*", "dana/busy"]
            $0.everythingRepos = ["octo-org/*", "acme/loud", "gone/repo"]
            $0.everythingInMine = true
            $0.excludedIssueRepos = ["octo-org/legacy", "dana/old"]
        }
        for (repo, expected) in [("Octo-Org/Widgets", true), ("octo-org/quiet", false), ("acme/loud", true), ("acme/other", false), ("octo-org/legacy", false),
                                 ("dana/tools", true), ("Dana/busy", false), ("dana/old", false), ("dana-x/tools", false), ("gone/repo", false), ("else/where", false)] {
            XCTAssertEqual(IssueWatch.everything(repo, s, logins: ["Dana", "erin"]), expected, repo)
        }
        var off = s
        off.watchOwnedIssues = false
        XCTAssertFalse(IssueWatch.everything("dana/tools", off, logins: ["dana"]), "my repositories are not watched")
        XCTAssertFalse(IssueWatch.everything("octo-org/widgets", settings { $0.watchedIssueRepos = ["octo-org/*"] }, logins: []), "New Items is the default")
    }

    func testTheStoreFollowsAChange() {
        let store = StateStore(url: nil)
        store.update { state in
            for (id, repo) in [("A", "octo-org/widgets"), ("B", "dana/tools")] { state.prs[id] = self.pull(id: id) { $0.repo = repo } }
        }
        func marked() -> [String] { store.state.prs.filter(\.value.everything).map(\.key).sorted() }
        store.applyLevels(settings { $0.watchedIssueRepos = ["octo-org/*"]; $0.everythingRepos = ["octo-org/*"] }, logins: ["dana"])
        XCTAssertEqual(marked(), ["A"])
        store.applyLevels(settings { $0.everythingInMine = true }, logins: ["dana"])
        XCTAssertEqual(marked(), ["B"])
        store.applyLevels(settings(), logins: ["dana"])
        XCTAssertEqual(marked(), [])
    }

    // MARK: What alerts

    /// Every kind, on what I only watch: at New Items only the opening, at Everything what is ticked, never a bot's.
    func testKindByLevelByActor() {
        var issue = pull(), discussion = pull()
        (issue.isIssue, issue.watched, issue.foundByList) = (true, true, false)
        (discussion.isDiscussion, discussion.watched, discussion.foundByList) = (true, true, false)
        let ticked: Set<EventKind> = [.pullOpened, .discussionOpened, .comment, .reviewApproved, .merged, .newCommits, .ciFailed, .labeled]
        let updates = UpdateRules(kinds: ticked)
        for var item in [pull(), issue, discussion] {
            // What has a reason of its own aside; an issue or discussion has no reviews, pushes or CI.
            let kinds: [EventKind] = item.isPullRequest ? EventKind.allCases.filter { ![.mentioned, .assigned, .reminder, .reviewRequested, .reviewReminder, .issueOpened].contains($0) }
                : [.comment, .closed, .reopened, .retitled, .labeled, .answered, .discussionOpened]
            for kind in kinds {
                let comment = item.isIssue && kind == .comment  // on a watched issue: New comments, as before, at both levels
                for everything in [false, true] {
                    item.everything = everything
                    let opening = [.pullOpened, .discussionOpened].contains(kind)
                    let expected: NeedReason? = comment ? .newComments : ticked.contains(kind) && (opening || everything) ? .update : nil
                    XCTAssertEqual(Notify.reason(event(kind), pr: item, updates: updates), expected, "\(kind) on \(item.noun), \(everything)")
                    XCTAssertNil(Notify.reason(event(kind) { $0.isOwn = true }, pr: item, updates: updates), "mine")
                    XCTAssertEqual(Notify.reason(event(kind) { $0.app = true }, pr: item, updates: updates), comment ? .newComments : nil, "\(kind) by a bot")
                    if ![.ciPassed, .ciFailed].contains(kind) {
                        XCTAssertEqual(Notify.reason(event(kind) { $0.bot = true }, pr: item, updates: updates), comment ? .newComments : nil)
                    }
                    var withEvent = item
                    withEvent.events = [event(kind)]
                    if !comment { XCTAssertNil(Attention.needReason(withEvent), "an update never needs me") }
                }
            }
        }
    }

    /// The repository's own checklist, and an item I have a part in but is not mine.
    func testTheChecklistOfTheRepository() {
        let updates = UpdateRules(kinds: [.merged], byRepo: ["octo-org/widgets": [.comment]])
        let pr = pull { $0.everything = true }
        XCTAssertEqual(Notify.reason(event(.comment), pr: pr, updates: updates), .update)
        XCTAssertNil(Notify.reason(event(.merged), pr: pr, updates: updates))
        let followed = pull { ($0.everything, $0.foundByList, $0.roles) = (true, false, [.commenter]) }
        XCTAssertEqual(Notify.reason(event(.comment), pr: followed, updates: updates), .update, "every event there, also where I wrote")
        XCTAssertNil(Notify.reason(event(.comment), pr: pull { ($0.foundByList, $0.roles) = (false, [.commenter]) }, updates: updates), "New Items: as before")
        XCTAssertEqual(Notify.reason(event(.mentioned), pr: pr, updates: updates), .mentioned, "my turn comes first")
    }

    /// Who did it is read for pushes, merges and labels too, without Ignore Bots silencing them.
    func testBotsAreKnown() throws {
        let node = #"""
            { "__typename": "MergedEvent", "id": "M", "createdAt": "\#(iso(t0))", "actor": { "__typename": "Bot", "login": "merge-bot" } },
            { "__typename": "LabeledEvent", "id": "L", "createdAt": "\#(iso(t0))", "actor": { "__typename": "User", "login": "bob" }, "label": { "name": "x" } }
            """#
        let raw = try StateStore.decoder.decode(RawPR.self, from: Data(prNode("P", number: 1, author: "alice", updatedAt: t0, head: "new", timeline: node).utf8))
        var snapshot = GitHubClient.snapshot(raw)
        snapshot.headAuthorLogin = "dependabot[bot]"
        let old = pull { ($0.headOID, $0.lastSeenAt) = ("old", t0.addingTimeInterval(-60)) }
        let events = EventEngine.diff(old: old, snapshot: snapshot, me: me, accountID: old.accountID, inRequestedSearch: false, inReviewedSearch: false,
                                      ignoreBots: true, foundByList: true, now: t0).events
        XCTAssertEqual(Dictionary(uniqueKeysWithValues: events.map { ($0.kind, $0.app) }), [.merged: true, .labeled: nil, .newCommits: true])
        XCTAssertTrue(events.allSatisfy { !$0.isOwn && $0.bot == nil }, "rules on merges and pushes start as before")
    }

    // MARK: The dot

    func testWhatLightsTheDot() {
        let updates = UpdateRules(kinds: [.comment])
        func lights(_ kinds: [EventKind], _ change: (inout TrackedPR) -> Void) -> Bool {
            Attention.lightsDot(pull { $0.events = kinds.map { self.event($0) }; change(&$0) }, updates: updates, now: t0.addingTimeInterval(60))
        }
        XCTAssertFalse(lights([.comment, .pullOpened]) { _ in }, "New Items: never, as in 0.16.0's first change")
        XCTAssertTrue(lights([.comment]) { $0.everything = true })
        XCTAssertTrue(lights([.comment, .labeled]) { $0.everything = true })
        XCTAssertFalse(lights([.labeled, .merged]) { $0.everything = true }, "not ticked")
        XCTAssertFalse(lights([.comment]) { $0.everything = true; $0.lastReadAt = t0.addingTimeInterval(1) }, "read")
        XCTAssertFalse(lights([.comment]) { $0.everything = true; $0.muted = true })
        XCTAssertTrue(lights([.reminder]) { _ in }, "a reminder I set")
        XCTAssertTrue(lights([.labeled]) { $0.roles = [.commenter] }, "one I have a part in: anything new")
        let discussion: (inout TrackedPR) -> Void = { ($0.isDiscussion, $0.watched) = (true, true) }
        XCTAssertTrue(lights([.closed]) { discussion(&$0) }, "discussions and issues at New Items: as before")
        XCTAssertFalse(lights([.closed]) { discussion(&$0); $0.everything = true })
        XCTAssertTrue(lights([.issueOpened]) { ($0.isIssue, $0.watched, $0.everything) = (true, true, true) }, "a new issue has a reason of its own")
    }

    // MARK: Old files and the scenario

    /// Files from before have no level: nothing changes for anyone who picks none.
    func testOldFiles() throws {
        let old = try JSONDecoder().decode(AppSettings.self, from: Data(#"{"watchedIssueRepos":["octo-org/*"],"trackPullRequests":true}"#.utf8))
        XCTAssertEqual([old.everythingRepos.isEmpty, old.everythingInMine], [true, false])
        var state = TrackedState()
        state.prs["P"] = pull()
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: StateStore.encoder.encode(state)) as? [String: Any]), prs = json["prs"] as! [String: [String: Any]]
        prs["P"]!["everything"] = nil
        json["prs"] = prs
        XCTAssertEqual(try StateStore.decoder.decode(TrackedState.self, from: JSONSerialization.data(withJSONObject: json)), state)
    }

    func testTheScenario() {
        let pr = pull()
        XCTAssertEqual(Scenario.derive(events: [event(.pullOpened), event(.comment)], pr: pr), .newPullRequest)
        XCTAssertEqual(Scenario.derive(events: [], pr: pr), .newPullRequest, "a run by hand")
        XCTAssertEqual(Scenario.derive(events: [event(.comment)], pr: pr), .general)
        XCTAssertEqual(Scenario.derive(events: [event(.pullOpened), event(.mentioned)], pr: pull { $0.roles = [.mentioned] }), .comments)
        XCTAssertEqual(Scenario.derive(events: [], pr: pull { $0.foundByList = false }), .general)
        XCTAssertTrue(Scenario.newPullRequest.builtIn.contains("Do not post anything on GitHub."))
        XCTAssertLessThanOrEqual(Scenario.newPullRequest.builtIn.count, Scenario.maxTaskLength)
    }
}

/// `pullping repos watch|unwatch`.
final class ReposWatchTests: SettingsCase {
    func repos(_ line: String...) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(["repos"] + line, store: store, env: ["HOME": dir.path], now: t0, prefs: prefs)
    }

    func testWatchAndUnwatch() {
        XCTAssertEqual(repos("watch", "Octo-Org/Widgets").output, """
            Watching octo-org/widgets: what is new, on issues.
            note: pull requests are not followed (pullping settings set trackPullRequests true)
            note: discussions are not followed (pullping settings set trackDiscussions true)
            """)
        XCTAssertEqual([saved.watchedIssueRepos, saved.everythingRepos], [["octo-org/widgets"], []])
        XCTAssertTrue(prefs.changed, "the app is told")
        for key in ["trackPullRequests", "trackDiscussions"] { run("set", key, "true") }
        XCTAssertEqual(repos("watch", "acme/*", "--everything").output, "Watching acme/*: every event ticked for it, on issues and pull requests and discussions.")
        XCTAssertEqual([saved.watchedIssueRepos, saved.everythingRepos], [["octo-org/widgets", "acme/*"], ["acme/*"]])
        _ = repos("watch", "octo-org/widgets", "--everything")
        XCTAssertEqual(saved.everythingRepos, ["acme/*", "octo-org/widgets"])
        _ = repos("watch", "acme/*")
        XCTAssertEqual([saved.watchedIssueRepos, saved.everythingRepos], [["octo-org/widgets", "acme/*"], ["octo-org/widgets"]], "watch says the level")
        XCTAssertEqual(repos("unwatch", "OCTO-ORG/widgets").output, "No longer watching octo-org/widgets.")
        XCTAssertEqual([saved.watchedIssueRepos, saved.everythingRepos], [["acme/*"], []])
        XCTAssertEqual(repos("unwatch", "octo-org/widgets").output, "octo-org/widgets was not watched.")
    }

    func testRefusals() {
        for bad in [["watch"], ["unwatch"], ["watch", "octo-org"], ["watch", "a/b", "c/d"], ["watch", "a/b,c/d"], ["unwatch", "a/b", "--everything"]] {
            let result = AutomationCLI.run(["repos"] + bad, store: store, env: [:], now: t0, prefs: prefs)
            XCTAssertEqual(result.status, 2, "\(bad): \(result.output)")
        }
        run("set", "watchedIssueRepos", (1...IssueWatch.maxRepos).map { "octo-org/r\($0)" }.joined(separator: ","))
        let full = repos("watch", "octo-org/one-more", "--everything")
        XCTAssertEqual(full.status, 1)
        XCTAssertTrue(full.error.contains("at most 20 entries"), full.error)
        XCTAssertEqual(saved.everythingRepos, [], "all or nothing")
        _ = repos("exclude", "octo-org/r1")
        XCTAssertTrue(repos("watch", "octo-org/r1").output.contains("octo-org/r1 is in Excluded Repositories, which wins"))
    }
}
