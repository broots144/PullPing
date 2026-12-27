import XCTest
@testable import PullPing
import PullPingCore

final class FeedbackPromptTests: XCTestCase {
    private let day: TimeInterval = 86400
    private let install = Date(timeIntervalSince1970: 1_800_000_000)

    private func may(_ s: FeedbackPromptState, days: Double, uses: Int = 20, other: Date? = nil) -> Bool {
        s.mayAsk(now: install.addingTimeInterval(days * day), installDate: install, uses: uses, otherCardShownAt: other)
    }

    func testFirstAskNeedsSevenDaysAndTenUses() {
        let s = FeedbackPromptState()
        XCTAssertFalse(may(s, days: 6.9))
        XCTAssertFalse(may(s, days: 8, uses: 9))
        XCTAssertTrue(may(s, days: 7, uses: 10))
    }

    func testSentBugHoldsTipAskUntilNewVersionOrThirtyDays() throws {
        var s = FeedbackPromptState()
        XCTAssertFalse(s.holdsSupportAsk(now: install, appVersion: "0.12.0"))
        s.recordBugSent(now: install, appVersion: "0.12.0")
        XCTAssertTrue(s.holdsSupportAsk(now: install.addingTimeInterval(29 * day), appVersion: "0.12.0"))
        XCTAssertFalse(s.holdsSupportAsk(now: install.addingTimeInterval(30 * day), appVersion: "0.12.0"))
        XCTAssertFalse(s.holdsSupportAsk(now: install.addingTimeInterval(day), appVersion: "0.12.1"))
        let decoded = try JSONDecoder().decode(FeedbackPromptState.self, from: JSONEncoder().encode(s))
        XCTAssertEqual(decoded, s)
        XCTAssertNil(try JSONDecoder().decode(FeedbackPromptState.self, from: Data("{}".utf8)).bugSentAt)
    }

    func testSixtyDaysBetweenAsksAndQuietAfterAnswers() {
        var s = FeedbackPromptState()
        let shown = install.addingTimeInterval(8 * day)
        s.recordShown(shown)
        s.record(.notNow, now: shown)
        XCTAssertFalse(may(s, days: 8 + 59))
        XCTAssertTrue(may(s, days: 8 + 60))
        s.record(.report(.bug), now: shown)
        XCTAssertFalse(may(s, days: 8 + 119))
        XCTAssertTrue(may(s, days: 8 + 120))
    }

    func testNeverIsForeverAndThreeAsksPerInstall() {
        var s = FeedbackPromptState()
        s.record(.never, now: install)
        XCTAssertFalse(may(s, days: 5000))
        s = FeedbackPromptState()
        for i in 0..<3 { s.recordShown(install.addingTimeInterval(Double(10 + i * 100) * day)) }
        XCTAssertFalse(may(s, days: 1000))
    }

    /// The feedback card and the Ko-fi card (`SupportPromptState`) stay 14 days apart, in both directions.
    func testFourteenDaysAwayFromTheKofiCard() {
        let kofi = install.addingTimeInterval(10 * day)
        XCTAssertFalse(may(FeedbackPromptState(), days: 23.9, other: kofi))
        XCTAssertTrue(may(FeedbackPromptState(), days: 24, other: kofi))
    }

    /// PullPing's "uses" are the updates its pop-ups pinged (`SupportPromptState.updatesNeeded` is 50 for Ko-fi, 10 here).
    func testGitHubFallbackStaysShortForHebrewAndEmoji() {
        let app = FeedbackApp(name: "PullPing", slug: "pullping", repo: "roypadina/PullPing")
        let url = FeedbackClient.githubURL(app, kind: .bug, title: "באג", details: String(repeating: "התראה 🔔 ", count: 600), diagnostics: ["v1"])
        XCTAssertLessThanOrEqual(url.absoluteString.utf8.count, 6000)
        XCTAssertTrue(url.absoluteString.contains("what-happened="))
    }

    func testGitHubFallbackPrefillsTheTemplateField() {
        let app = FeedbackApp(name: "PullPing", slug: "pullping", repo: "roypadina/PullPing")
        let url = FeedbackClient.githubURL(app, kind: .feature, title: "Slack & Teams", details: "x", diagnostics: ["v1"])
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!
        XCTAssertEqual(items.first { $0.name == "template" }?.value, "feature_request.yml")
        XCTAssertEqual(items.first { $0.name == "title" }?.value, "Slack & Teams")
        XCTAssertEqual(items.first { $0.name == "problem" }?.value, "x\n\nv1")
    }

    /// The fallback's template files and field ids must exist in the repo's issue forms.
    func testIssueFormsHaveTheFieldsTheFallbackFills() throws {
        let app = FeedbackApp(name: "PullPing", slug: "pullping", repo: "roypadina/PullPing")
        let dir = FeedbackUsageTests.repo.appendingPathComponent(".github/ISSUE_TEMPLATE")
        let bug = try String(contentsOf: dir.appendingPathComponent(app.bugTemplate), encoding: .utf8)
        let feature = try String(contentsOf: dir.appendingPathComponent(app.featureTemplate), encoding: .utf8)
        XCTAssertTrue(bug.contains("id: \(app.bugField)"))
        XCTAssertTrue(feature.contains("id: \(app.featureField)"))
    }
}

@MainActor
final class FeedbackUsageTests: XCTestCase {
    nonisolated static let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    func testNeverSendsOrCountsUnderXCTest() {
        XCTAssertTrue(UsageData.blocked)
    }

    /// The report is the whole list of what is ever sent: this pins its keys and the settings snapshot's values.
    func testReportHoldsOnlyTheDocumentedKeys() throws {
        let store = Fixtures.sampleStore()
        store.settings.ntfyTopic = "secret-topic"
        store.settings.ntfyServer = "https://ntfy.example.org"
        store.settings.watchedIssueRepos = ["secret-org/private-repo"]
        store.settings.everythingRepos = ["secret-org/private-repo"]
        store.settings.excludedIssueRepos = ["secret-org/other-repo"]
        let settings = store.usageSettings()
        let report = UsageData.report(installDate: Date(timeIntervalSinceNow: -10 * 86400), settings: settings,
                                      counts: ["popupsShown": 3], now: Date())
        XCTAssertEqual(Set(report.keys), ["app", "install", "day", "version", "build", "os", "arch", "lang", "installAge", "settings", "counts", "otherApps"])
        XCTAssertEqual(Set(settings.keys), [
            "accounts", "pollMinutes", "notifications", "sound", "autoHide", "reminderMinutes", "inboxLayout", "badgeMode", "menuBarIcon",
            "menuBarDot", "phonePush", "phoneSelfHosted", "trackIssues", "watchOwnedIssues", "watchedRepos", "excludedRepos", "ignoreBots",
            "trackPullRequests", "everythingInMine", "everythingRepos", "trackDiscussions", "countBotIssues", "updateKinds", "updatesByRepo", "updatesStyle",
            "singleKeyShortcuts", "groupAlwaysExpanded", "sessionCleanup", "activityDays", "retentionDays", "automations", "rules", "launchAtLogin",
            "styleReview", "styleFix", "styleDirect", "styleReady", "styleComments", "styleUpdate", "styleNote",
            "markRead", "sessionDays", "autoRuns", "paused", "needDefault", "needAlerts", "needOff", "badgeReasons", "phoneMine",
            "phoneOthers", "phoneToken", "phoneFallback", "accountsOff", "accountsOAuth", "handlerOn", "handlerAgent", "handlerMode",
            "autoFocus", "findSessions", "background", "bgDailyCap", "openTargets", "openWith", "customPrompts", "repoFolders",
            "rulesAuto", "rulesBackground", "rulesDiscussions", "rulesWatched", "rulesDelay", "limitRuns", "limitsChanged", "limitsOwn", "limitsNone", "rulesCodex", "rulesOff", "hooks", "focusShowRules", "focusKeepRules", "handlerFocus"])
        XCTAssertEqual(report["installAge"] as? String, "8-30")
        let text = String(data: try JSONSerialization.data(withJSONObject: report), encoding: .utf8)!
        for secret in ["secret-topic", "example.org", "secret-org", "private-repo", "other-repo"] {
            XCTAssertFalse(text.contains(secret), secret)
        }
        XCTAssertEqual(settings["phoneSelfHosted"], "true")
        XCTAssertTrue(settings.values.allSatisfy { $0.count <= 12 }, "settings carry enums/bools/buckets only")
    }

    /// The relay rejects keys it does not know: `config/pullping.json` there must list exactly these.
    func testBuckets() {
        XCTAssertEqual(UsageData.bucket(0), "0")
        XCTAssertEqual(UsageData.bucket(4), "3-5")
        XCTAssertEqual(UsageData.bucket(50), "11+")
    }
}
