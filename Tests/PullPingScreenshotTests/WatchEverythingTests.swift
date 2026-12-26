import AppKit
import PullPingCore
import SwiftUI
import XCTest
@testable import PullPing

/// Repositories at level Everything in the app: the dot, the list, the agent button and the Repositories settings.
@MainActor
final class WatchEverythingTests: XCTestCase {
    /// Someone else's pull request in a repository I only watch.
    private func watched(_ store: Store, _ id: String = "PR_90", _ number: Int = 90, _ title: String = "Add a dark theme", author: String = "sam", everything: Bool = true,
                         kind: EventKind = .comment, text: String = "Looks good on my side.", minutes: Double = 4) throws -> TrackedPR {
        var pr = TrackedPR(id: id, accountID: try XCTUnwrap(store.accounts.first).id, firstTrackedAt: store.now.addingTimeInterval(-86_400))
        (pr.repo, pr.number, pr.title, pr.authorLogin) = ("octo-org/website", number, title, author)
        (pr.foundByList, pr.everything, pr.ci) = (true, everything, .success)
        pr.url = URL(string: "https://github.com/octo-org/website/pull/\(number)")!
        pr.updatedAt = store.now.addingTimeInterval(-minutes * 60)
        var event = PREvent(id: "x-\(kind.rawValue)", prID: id, kind: kind, actor: kind == .pullOpened ? author : "erin", at: pr.updatedAt, summary: text, url: pr.url, isOwn: false)
        event.excerpt = text
        pr.events = [event]
        return pr
    }

    func test_theDotFollowsTheChecklist() throws {
        let store = Fixtures.agentStore()
        func dot(_ change: (inout TrackedPR) -> Void = { _ in }, _ kind: EventKind = .comment) throws -> Int {
            var pr = try watched(store, kind: kind)
            change(&pr)
            store.mutate { $0.prs = [pr.id: pr] }
            return store.newCount
        }
        store.settings.updateKinds = [.comment]
        XCTAssertEqual(try dot(), 1)
        XCTAssertEqual(try dot({ _ in }, .labeled), 0, "not ticked")
        XCTAssertEqual(try dot { $0.everything = false }, 0, "New Items")
        store.settings.updateKindsByRepo["octo-org/website"] = [.labeled]
        XCTAssertEqual(try dot(), 0, "the repository's own list")
        XCTAssertEqual(try dot({ _ in }, .labeled), 1)
    }

    /// The button of Handle with Agent comes with its target, and only then.
    func test_theAgentButtonNeedsTheTarget() throws {
        let store = Fixtures.agentStore(), pr = try watched(store, kind: .pullOpened)
        XCTAssertNil(store.agentStep(pr))
        XCTAssertTrue(store.agentButtons(pr, events: pr.events, offers: [], now: store.now).actions.isEmpty)
        store.mutateAutomationFile { $0.handler.appliesTo.insert(.watched) }
        XCTAssertNotNil(store.agentStep(pr))
        XCTAssertFalse(store.agentButtons(pr, events: pr.events, offers: [], now: store.now).actions.isEmpty)
    }

    func test_theirOwnSectionInWatching() throws {
        let store = Fixtures.sampleStore(), pr = try watched(store)
        store.mutate { $0.prs[pr.id] = pr }
        let sections = Filter.watching.sections(store.prs(.all, .watching))
        XCTAssertEqual(sections.map(\.title), ["", "In Watched Repositories"])
        XCTAssertEqual(sections.last?.prs.map(\.id), ["PR_90"])
        XCTAssertFalse(store.prs(.all, .needsMe).contains { $0.id == "PR_90" })
    }

    /// Settings stays open while `pullping` changes the lists: closing it writes nothing back.
    func test_closingSettingsKeepsAChangeFromTheCommandLine() throws {
        let store = Fixtures.sampleStore()
        store.settings.watchedIssueRepos = ["octo-org/website"]
        store.settings.excludedIssueRepos = ["octo-org/legacy"]
        let tabs = SettingsTabs(), host = NSHostingController(rootView: RepositoriesTab(store: store).frame(width: 650, height: 700))
        tabs.addTabViewItem(NSTabViewItem(viewController: host))
        let window = NSWindow(contentViewController: tabs)  // never shown
        window.isReleasedWhenClosed = false
        host.view.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        store.settings.watchedIssueRepos = ["octo-org/website", "octo-org/api"]
        store.settings.excludedIssueRepos = ["octo-org/legacy", "octo-org/old"]
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        XCTAssertEqual(store.settings.watchedIssueRepos, ["octo-org/website", "octo-org/api"])
        XCTAssertEqual(store.settings.excludedIssueRepos, ["octo-org/legacy", "octo-org/old"])
    }

    /// RENDER_WATCH=<dir>: Settings › Repositories, a repository's events, the Updates list, the Watching list and a notification.
    func test_renderWatchEverything() throws {
        guard let dir = ProcessInfo.processInfo.environment["RENDER_WATCH"] else { throw XCTSkip("set RENDER_WATCH=<dir> to render") }
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let store = Fixtures.sampleStore()
        store.settings.trackPullRequests = true
        store.settings.watchedIssueRepos = ["octo-org/website", "acme/*", "octo-org/docs"]
        store.settings.everythingRepos = ["octo-org/website", "acme/*"]
        store.settings.excludedIssueRepos = ["octo-org/legacy"]
        store.settings.updateKindsByRepo = ["acme/*": [.pullOpened, .merged, .closed, .reopened]]
        let items = [try watched(store), try watched(store, "PR_91", 91, "Move the build to the new runners", author: "lee", kind: .pullOpened, text: "The old ones are switched off next month.", minutes: 40),
                     try watched(store, "PR_92", 88, "Fix the broken links on the start page", author: "kim", kind: .reviewApproved, text: "", minutes: 95)]
        store.mutate { state in for pr in items { state.prs[pr.id] = pr } }
        for dark in [false, true] {
            func save(_ name: String, _ view: some View, _ size: NSSize) throws {
                try ScreenshotRenderTests().render(view, size: size, dark: dark, to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)\(dark ? "-dark" : "").png"))
            }
            try save("settings-repositories", RepositoriesTab(store: store), NSSize(width: 650, height: 860))
            try save("settings-repositories-live", RepositoriesTab(store: store), NSSize(width: 650, height: RepositoriesTab.height))
            try save("repository-events", RepoEvents(store: store, title: "acme/*", patterns: ["acme/*"]), NSSize(width: 320, height: 410))
            try save("repository-events-common", RepoEvents(store: store, title: "octo-org/website", patterns: ["octo-org/website"]), NSSize(width: 320, height: 410))
            try save("settings-notifications", NotificationsTab(store: store), NSSize(width: 650, height: 1500))
            store.selection = SidebarItem(scope: .all, filter: .watching)
            try save("list-watching", PRListView(store: store, query: .constant("")), NSSize(width: 460, height: 620))
            store.selection = nil
            let model = PanelModel(pr: items[0], events: items[0].events, alert: false, account: "@dana")
            try save("notification", ScreenshotRenderTests().panel(model), NSSize(width: Theme.panelWidth + 40, height: Theme.panelHeight + 40))
            var rule = Automation(name: "Look at new pull requests", kinds: [.pullOpened], workingDirectory: "{repo_dir}")
            rule.appliesTo = [.watched]
            try save("rule-editor", RuleEditorSheet(store: store, rule: rule), NSSize(width: 560, height: 1100))
        }
    }
}
