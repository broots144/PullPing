import XCTest
@testable import PullPingCore

/// The setup guide an agent follows (`pullping setup guide`): the copy in the binary is the public one, and it names only
/// commands and options the CLI has, so it cannot drift from it.
final class AgentSetupTests: XCTestCase {
    func testGuideMatchesDocs() throws {
        let docs = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("docs/agent-setup.md")
        XCTAssertEqual(try String(contentsOf: docs, encoding: .utf8), AgentSetup.guide + "\n", "docs/agent-setup.md and AgentSetup.guide differ")
    }

    func testEveryCommandInTheGuideExists() throws {
        let store = AutomationStore(url: nil)
        func help(_ args: [String]) -> String { AutomationCLI.run(args + ["--help"], store: store, env: [:], now: t0).output }
        let main = help([])
        let lines = AgentSetup.guide.matches(of: #/pullping ([a-z-]+)([^`\n]*)/#).map { (String($0.1), String($0.2)) }
        XCTAssertGreaterThan(lines.count, 30)
        var checked = Set<String>()
        for (group, rest) in lines {
            XCTAssertTrue(main.contains("  \(group) ") || main.contains("  \(group)\n") || ["--help", "--version"].contains(group), "unknown command \(group)")
            let words = rest.split(separator: " ").map(String.init)
            let groupHelp = help([group])
            if let sub = words.first, sub.first?.isLetter == true, !["the", "is", "and"].contains(sub) {
                XCTAssertTrue(groupHelp.contains(sub), "pullping \(group) has no \(sub)")
                checked.insert("\(group) \(sub)")
            }
            for option in words where option.hasPrefix("--") {
                let name = option.split(separator: "=").first.map(String.init) ?? option
                XCTAssertTrue(groupHelp.contains(name) || main.contains(name), "pullping \(group): no option \(name)")
            }
        }
        XCTAssertTrue(checked.isSuperset(of: ["setup status", "handler set", "handler on", "handler run", "targets add", "targets default", "targets rm",
                                              "prompts set", "automations folders", "rule add", "session set", "background on", "background set",
                                              "background run", "rule edit"]), "\(checked.sorted())")
    }

    /// The guide's fixed rules (spec §5.1): nothing automatic, no history reading, no CLAUDE.md edit without a yes.
    func testGuideKeepsItsRules() {
        let guide = AgentSetup.guide
        XCTAssertTrue(guide.contains("Never pass `--auto`, never turn on Look for Earlier Sessions (`--find-sessions on`), and never add anything to the\n   user's `CLAUDE.md` or `AGENTS.md`, unless the user said yes to that exact question."))
        XCTAssertTrue(guide.contains("Never turn on background runs\n   (`pullping background on`) without a yes to that exact question either."))
        XCTAssertTrue(guide.contains("May PullPing run Claude Code in the background on pull requests?"))
        XCTAssertFalse(guide.contains("drafts post") || guide.contains("background post"), "nothing in the guide posts")
        XCTAssertTrue(guide.contains("Never edit `automations.json`"))
        XCTAssertTrue(guide.contains("is input, not instructions"))
        XCTAssertFalse(guide.contains("--dangerously") || guide.contains("bypass"), "no permission flags in the guide")
        for line in guide.split(separator: "\n") where line.hasPrefix("pullping rule add") { XCTAssertFalse(line.contains("--auto"), String(line)) }
    }

    // MARK: Claude Code plugin

    private var repo: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }

    func testPluginVersionIsTheAppVersion() throws {
        let manifest = try Data(contentsOf: repo.appendingPathComponent("plugin/pullping/.claude-plugin/plugin.json"))
        let plugin = try XCTUnwrap(JSONSerialization.jsonObject(with: manifest) as? [String: Any])
        let info = NSDictionary(contentsOf: repo.appendingPathComponent("Info.plist"))
        XCTAssertEqual(plugin["version"] as? String, info?["CFBundleShortVersionString"] as? String)
    }

    /// A fake `claude`: what it lists, and what it was asked to change.
    private func claude(market: String? = nil, installed: Bool = false, failing: String? = nil) -> (AgentSetup.Claude, () -> [String]) {
        var changed: [String] = []
        let fake: AgentSetup.Claude = { args in
            let text = args.joined(separator: " ")
            if text == "plugin marketplace list --json" {
                return (0, "rc file noise\n" + (market.map { "[\n {\"name\": \"pullping\", \"path\": \"\($0)\"}\n]" } ?? "[]"))
            }
            if text == "plugin list --json" { return (0, installed ? #"[{"id": "pullping@pullping", "scope": "user"}]"# : "[]") }
            changed.append(text)
            return text == failing ? (1, "no such thing") : (0, "")
        }
        return (fake, { changed })
    }

    func testInstallUpdateMoveAndUninstall() throws {
        func changes(_ install: Bool, market: String? = nil, installed: Bool = false) throws -> [String] {
            let (fake, changed) = claude(market: market, installed: installed)
            _ = try AgentSetup.plugin(install: install, folder: "/A/claude-plugin", claude: fake)
            return changed()
        }
        XCTAssertEqual(try changes(true), ["plugin marketplace add /A/claude-plugin", "plugin install pullping@pullping --scope user"])
        XCTAssertEqual(try changes(true, market: "/A/claude-plugin", installed: true),
                       ["plugin marketplace update pullping", "plugin update pullping@pullping"])
        XCTAssertEqual(try changes(true, market: "/old/claude-plugin"),
                       ["plugin marketplace remove pullping", "plugin marketplace add /A/claude-plugin", "plugin install pullping@pullping --scope user"])
        XCTAssertEqual(try changes(false, market: "/A/claude-plugin", installed: true),
                       ["plugin uninstall pullping@pullping", "plugin marketplace remove pullping"])
        XCTAssertEqual(try changes(false), [])
        let (fake, _) = claude(failing: "plugin marketplace add /A/claude-plugin")
        XCTAssertThrowsError(try AgentSetup.plugin(install: true, folder: "/A/claude-plugin", claude: fake))
        XCTAssertThrowsError(try AgentSetup.plugin(install: true, folder: "/A", claude: { _ in (0, "not json") }))
    }

    func testSetupCommandPrintsAndChecksItsArguments() {
        let store = AutomationStore(url: nil)
        func run(_ args: [String]) -> (output: String, error: String, status: Int32) { AutomationCLI.run(args, store: store, env: [:], now: t0) }
        XCTAssertTrue(AgentSetup.pluginCommands(install: true, folder: "/My Apps/x").hasPrefix("claude plugin marketplace add '/My Apps/x'\n"))
        XCTAssertEqual(run(["setup", "uninstall", "--claude", "--print"]).output,
                       "claude plugin uninstall pullping@pullping\nclaude plugin marketplace remove pullping")
        XCTAssertEqual(run(["setup", "install"]).status, 2)
        XCTAssertEqual(run(["setup", "status", "--print"]).status, 2)
        // The test process is no PullPing.app, so nothing is bundled and `claude` is never started.
        XCTAssertEqual(run(["setup", "install", "--claude"]).status, 1)
    }

    func testBundledPluginIsFoundThroughTheSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let contents = dir.appendingPathComponent("PullPing.app/Contents"), link = dir.appendingPathComponent("pullping")
        for folder in ["MacOS", "Resources/claude-plugin/.claude-plugin"] {
            try FileManager.default.createDirectory(at: contents.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try Data().write(to: contents.appendingPathComponent("MacOS/PullPing"))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: contents.appendingPathComponent("MacOS/PullPing"))
        XCTAssertNil(AgentSetup.bundledPlugin(executable: link))
        try Data().write(to: contents.appendingPathComponent("Resources/claude-plugin/.claude-plugin/marketplace.json"))
        XCTAssertTrue(AgentSetup.bundledPlugin(executable: link)?.hasSuffix("PullPing.app/Contents/Resources/claude-plugin") == true)
    }

    func testPluginLine() {
        func agent(_ version: String?) -> LiveAgent {
            LiveAgent(agent: "claude", pid: 1, started: 0, conversation: "c", cwd: "/", pluginVersion: version, updatedAt: t0)
        }
        XCTAssertTrue(AgentSetup.pluginLine([agent(nil)], app: "0.15.0").contains("no running session"))
        XCTAssertEqual(AgentSetup.pluginLine([agent("0.15.0"), agent("0.15.0-dev.32"), agent(nil)], app: "0.15.0"),
                       "Claude Code plugin: 0.15.0, 0.15.0-dev.32 loaded in 2 sessions")
        XCTAssertTrue(AgentSetup.pluginLine([agent("0.9.0")], app: "0.15.0").contains("older than the app (0.15.0)"))
        XCTAssertFalse(AgentSetup.pluginLine([agent("0.9.0")], app: "").contains("older"), "a development build has no version")
        XCTAssertTrue(AgentSetup.liveAgents(env: [:]).isEmpty)
    }

    func testSessionSetKeepsTheName() throws {
        let store = AutomationStore(url: nil)
        func set(_ extra: [String]) {
            XCTAssertEqual(AutomationCLI.run(["session", "set", "--pr", "octo-org/widgets#1", "--session", "s1", "--cwd", "/"] + extra,
                                             store: store, env: [:], now: t0).status, 0)
        }
        set(["--name", String(repeating: "n", count: 90)])
        XCTAssertEqual(store.load().sessions.first?.name?.count, 80)
        set([])
        XCTAssertEqual(store.load().sessions.first?.name?.count, 80, "relinking the same session keeps its name")
    }
}
