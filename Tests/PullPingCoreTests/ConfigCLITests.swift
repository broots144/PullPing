import XCTest
@testable import PullPingCore

final class ConfigCLITests: XCTestCase {
    var prefs = Prefs.memory()
    var dir: URL!

    override func setUpWithError() throws {
        prefs = Prefs.memory()
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    func run(_ line: [String], state: TrackedState = TrackedState(), running: Bool = true) -> (output: String, error: String, status: Int32) {
        AutomationCLI.run(line, store: AutomationStore(url: nil), env: ["PULLPING_REQUESTS": dir.path], now: t0, state: { state }, prefs: prefs,
                          appRunning: { running })
    }

    var saved: AppSettings { prefs.data(DefaultsKey.settings).flatMap { try? JSONDecoder().decode(AppSettings.self, from: $0) } ?? AppSettings() }

    /// Every stored key is reachable or deliberately left out, and each one survives get → set unchanged.
    func testEveryKeyRoundTrips() throws {
        var full = AppSettings()
        full.pausedUntil = t0  // optional: absent from a default encode
        let keys = Setting.all.filter { $0.covers == ["AppSettings.\($0.key)"] }.map(\.key)
        XCTAssertEqual(Set(full.jsonObject.keys), Set(keys).union(["showMenuBarIcon", "styles", "otherStyles"]), "the last three only for a downgrade")
        prefs.set(DefaultsKey.settings, try JSONEncoder().encode(full))
        for key in keys {
            let got = run(["settings", "get", key, "--json"])
            XCTAssertEqual(got.status, 0, "\(key): \(got.error)")
            let set = run(["settings", "set", key, got.output])
            XCTAssertEqual(set.status, 0, "\(key): \(set.error)")
            XCTAssertEqual(saved, full, key)
        }
        XCTAssertTrue(run(["settings", "list"]).output.contains("ignoreBots"))
        XCTAssertFalse(run(["settings", "list"]).output.contains("otherStyles"))
    }

    func testSetValidatesAndResets() throws {
        XCTAssertEqual(run(["settings", "set", "ignoreBots", "true"]).output, "ignoreBots = true")
        XCTAssertTrue(saved.ignoreBots)
        XCTAssertEqual(run(["settings", "set", "nope", "1"]).status, 1)
        XCTAssertEqual(run(["settings", "set", "styles", "{}"]).status, 1)  // downgrade-only key
        XCTAssertEqual(run(["settings", "set", "playSound", "loud"]).status, 1)  // not a Bool: doesn't decode
        XCTAssertEqual(run(["settings", "set", "groupRows", "sideways"]).status, 1)  // decodes leniently to the default: refused
        XCTAssertEqual(run(["settings", "set", "activityDays", "0"]).status, 1)  // only the Settings window's choices
        XCTAssertEqual(run(["settings", "set", "activityDays", "90"]).status, 0)
        XCTAssertEqual(run(["settings", "set", "ntfyTopic", "team-prs"]).status, 0)  // not JSON: a string
        XCTAssertEqual(run(["settings", "get", "ntfyTopic"]).output, "team-prs")
        XCTAssertTrue(run(["settings", "list"]).output.contains(#""team-…""#), "a list masks the topic")
        XCTAssertFalse(run(["settings", "list", "--json"]).output.contains("team-prs"))
        XCTAssertEqual(AutomationCLI.maskedTopic("abcdef"), "abc…")
        XCTAssertEqual(AutomationCLI.maskedTopic("longsecretname-x"), "lon…", "a late hyphen shows no more")
        XCTAssertEqual(run(["settings", "set", "needStyles", #"{"mentioned":"off"}"#, "--merge"]).status, 0)
        XCTAssertEqual(saved.needStyle(.mentioned), .off)
        XCTAssertEqual(saved.needStyle(.toReview), .alert, "merge keeps the rest")
        XCTAssertEqual(run(["settings", "set", "playSound", "true", "--merge"]).status, 2)
        XCTAssertEqual(run(["settings", "reset", "needStyles"]).status, 0)
        XCTAssertEqual(saved.needStyles, AppSettings().needStyles)
        XCTAssertTrue(saved.ignoreBots, "reset touches one key")
    }

    func testDatesAsISO() {
        XCTAssertEqual(run(["settings", "set", "pausedUntil", t0.ISO8601Format()]).status, 0)
        XCTAssertEqual(saved.pausedUntil, t0)
        XCTAssertEqual(run(["settings", "get", "pausedUntil"]).output, t0.ISO8601Format())
        XCTAssertEqual(run(["settings", "set", "pausedUntil", "soon"]).status, 1)
        XCTAssertEqual(run(["settings", "set", "pausedUntil", "null"]).status, 0)
        XCTAssertNil(saved.pausedUntil)
    }

    /// The app's save keeps a key the CLI changed meanwhile; a key both changed takes the app's.
    func testSettingsThreeWayMerge() throws {
        let old = AppSettings()
        var disk = old
        disk.ignoreBots = true
        disk.autoHideSeconds = 12
        var new = old
        new.playSound = false
        new.autoHideSeconds = 20
        let merged = AppSettings.merged(stored: try JSONEncoder().encode(disk), old: old, new: new)
        XCTAssertTrue(merged.ignoreBots)
        XCTAssertFalse(merged.playSound)
        XCTAssertEqual(merged.autoHideSeconds, 20)
        XCTAssertEqual(AppSettings.merged(stored: nil, old: old, new: new), new)
    }

    func testAccounts() throws {
        let a = Account(login: "dana"), b = Account(login: "dana-work", label: "Work", authKind: .oauth)
        prefs.set(DefaultsKey.accounts, try JSONEncoder().encode([a, b]))
        let list = run(["accounts", "list", "--json"]).output
        XCTAssertTrue(list.contains("dana-work"))
        XCTAssertFalse(list.contains(a.tokenService), "never the keychain items")
        XCTAssertEqual(run(["accounts", "disable", "DANA"]).output, "DANA: off")
        let stored = try JSONDecoder().decode([Account].self, from: XCTUnwrap(prefs.data(DefaultsKey.accounts)))
        XCTAssertEqual(stored.map(\.enabled), [false, true])
        XCTAssertEqual(run(["accounts", "enable", "nobody"]).status, 1)
        // The app's save keeps that change unless the app changed the same account.
        var renamed = [a, b]
        renamed[1].label = "Job"
        XCTAssertEqual(Account.merged(stored: prefs.data(DefaultsKey.accounts), old: [a, b], new: renamed).map(\.enabled), [false, true])
        XCTAssertEqual(Account.merged(stored: prefs.data(DefaultsKey.accounts), old: [a, b], new: renamed).map(\.label), ["", "Job"])
    }

    func testRequestsQueue() throws {
        var state = TrackedState()
        var pr = TrackedPR(id: "PR_1", accountID: UUID(), firstTrackedAt: t0)
        pr.repo = "octo-org/widgets"
        pr.number = 12
        state.prs[pr.id] = pr
        XCTAssertEqual(run(["pr", "mute", "https://github.com/octo-org/widgets/pull/12"], state: state).output,
                       "Queued: pr mute octo-org/widgets#12. PullPing applies it within 30 seconds.")
        XCTAssertTrue(run(["pr", "snooze", "octo-org/widgets#12", "1h"], state: state, running: false).output.hasSuffix("it applies this at its next launch."))
        XCTAssertEqual(run(["pr", "snooze", "octo-org/widgets#12", "2h"], state: state).status, 2)
        XCTAssertEqual(run(["dismiss", "octo-org/widgets#13"], state: state).status, 1)  // not tracked
        XCTAssertEqual(run(["dismiss", "https://github.com/octo-org/widgets/pull/12"], state: state).status, 0)
        XCTAssertEqual(run(["undismiss", "octo-org/widgets#12"], state: state).status, 0)
        XCTAssertEqual(run(["pr", "hide", "octo-org/widgets#12"], state: state).status, 0)  // its old name
        XCTAssertTrue(run(["dismiss", "--help"]).output.contains("undismiss"))
        XCTAssertEqual(run(["repos", "mute", "Octo-Org/Widgets"]).status, 0)
        let pending = StateRequest.pending(in: dir)
        XCTAssertEqual(pending.map(\.request.action), [.mute, .snooze, .dismiss, .undismiss, .dismiss, .muteRepo])
        XCTAssertEqual(pending.map(\.request.target), Array(repeating: "octo-org/widgets#12", count: 5) + ["octo-org/widgets"])
        XCTAssertEqual(pending[1].request.snooze, "1h")
        XCTAssertEqual(pending[0].request.ids(in: state), ["PR_1"])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: pending[0].url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(run(["repos", "exclude", "octo-org/legacy"]).status, 0)
        XCTAssertEqual(saved.excludedIssueRepos, ["octo-org/legacy"])
        XCTAssertEqual(run(["repos", "include", "OCTO-ORG/legacy"]).status, 0)
        XCTAssertEqual(saved.excludedIssueRepos, [])
    }
}
