import PadinaDesignSystem
import XCTest
@testable import PullPing
@testable import PullPingCore

final class ButtonsQATests: StoreQACase {
    // MARK: U-01

    func test_U01_eyeButtonFollowsOnlyTheFirstRunButtonAndRunsItsKeepTwin() throws {
        final class Ran { var log: [String] = [] }
        let ran = Ran()
        func action(_ title: String, quiet: Bool) -> PanelAction {
            var a = PanelAction(id: UUID(), title: title, run: { ran.log.append("\(title).run") })
            if quiet { a.quiet = { ran.log.append("\(title).quiet") } }
            return a
        }
        let chevron = PanelAction(id: Automation.handlerMenuActionID, title: "More agent options", run: {}, menu: { NSMenu() })
        let store = Fixtures.sampleStore()
        let p = store.tracked.prs[Self.prID]!
        func buttons(_ actions: [PanelAction]) -> [PDNoticeAction] {
            let model = PanelModel(pr: p, events: Array(p.events.suffix(1)), alert: true, account: "@dana", actions: actions)
            let content = NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
            return [content.primary].compactMap { $0 } + content.actions  // the row as drawn: the agent's button leads
        }
        let cases: [(String, [PanelAction])] = [("A(quiet) B(quiet) chevron", [action("A", quiet: true), action("B", quiet: true), chevron]),
                                                ("A(no quiet) B(quiet)", [action("A", quiet: false), action("B", quiet: true)]),
                                                ("A(quiet)", [action("A", quiet: true)])]
        let built = cases.map { ($0.0, buttons($0.1)) }
        evidence("given-models.txt", cases.map(\.0).joined(separator: "\n"))
        evidence("then-buttons.txt", built.map { "\($0.0): " + $0.1.map { "\($0.title)[\($0.symbol ?? "")]" }.joined(separator: " | ") }.joined(separator: "\n"))
        let eyes = built.map { $0.1.filter { $0.symbol == "eye.slash" } }
        XCTAssertEqual(eyes.map(\.count), [1, 0, 1])
        XCTAssertEqual(eyes[0].first?.title, "A Without Showing")
        XCTAssertEqual(built[0].1.firstIndex { $0.symbol == "eye.slash" }, (built[0].1.firstIndex { $0.title == "A" } ?? -2) + 1, "the eye sits right after A")
        eyes[0].first?.run?()
        evidence("when-eye-pressed.txt", ran.log.joined(separator: "\n"))
        XCTAssertEqual(ran.log, ["A.quiet"])
    }

    // MARK: U-02

    func test_U02_everyOpenWithoutShowingMenuItemKeepsAndTheSameItemAboveShows() async throws {
        let store = makeStore(handler: true) { file in file.targets = [Self.target("ghostex", .ghostex), Self.target("terminal", .terminal)] }
        store.mutateAutomationFile { $0.setLink(self.link(store)) }
        let sections = store.handlerSections(pr(store))
        evidence("given-menu.txt", sections.map { ($0.title ?? "-") + ": " + $0.items.map { "\($0.title) [\($0.focus.rawValue)]" }.joined(separator: ", ") }.joined(separator: "\n"))
        let keepSection = try XCTUnwrap(sections.first { $0.title == OpenFocus.keep.title }, "HARNESS: no Open Without Showing section")
        XCTAssertFalse(keepSection.items.isEmpty)
        var lines: [String] = []
        for section in sections {
            for item in section.items {
                // Two clicks in one second on one session are one delivery, and a click while a run goes on starts nothing.
                store.mutateAutomationFile { $0.deliveries = [] }
                store.clickedRuns = [:]
                let plans = await capture(store) { store.perform(item.choice, prID: Self.prID, event: nil, focus: item.focus) }
                XCTAssertEqual(plans.count, 1, "HARNESS: \(section.title ?? "-") / \(item.title): no plan captured")
                guard let plan = plans.first else { continue }
                let inKeep = section.title == OpenFocus.keep.title
                lines.append("\(section.title ?? "-") / \(item.title): \(describe(plan))")
                XCTAssertEqual(plan.focus, inKeep ? .keep : .show, "\(section.title ?? "-") / \(item.title)")
                if inKeep { XCTAssertTrue(plan.launchLine.contains("ghostex"), "Open Without Showing items open on the default target (ghostex): \(item.title)") }
            }
        }
        evidence("then-plans.txt", lines.joined(separator: "\n"))
        XCTAssertEqual(lines.count, sections.flatMap(\.items).count)
        assertNoFailures()
    }

    // MARK: U-03

    func test_U03_runAutomationKeepSectionListsOnlyRulesThatOpenASupportedSession() throws {
        var bg = rule("Background rule", target: nil)
        bg.background = .review
        let rules = [rule("Ghostex rule"), rule("Terminal rule", target: "terminal"), bg, rule("Custom rule", target: "custom")]
        let store = makeStore { file in
            file.targets = [Self.target("ghostex", .ghostex), Self.target("terminal", .terminal), Self.target("custom", .custom)]
            file.automations = rules
        }
        let applicable = store.automations(for: pr(store))
        XCTAssertEqual(applicable.map(\.name), rules.map(\.name), "HARNESS: all four rules apply to the pull request")
        let kept = store.keepable(applicable).map(\.name)
        evidence("given-rules.txt", "Ghostex rule (ghostex), Terminal rule (terminal), Background rule (background review), Custom rule (custom command)")
        evidence("then-keep-list.txt", kept.joined(separator: "\n"))
        XCTAssertEqual(kept, ["Ghostex rule", "Terminal rule"])
        assertNoFailures()
    }

    // MARK: C-04

    func test_C04_guideFocusCommandsWorkAsWrittenAndGuideAndChangelogAnnounceTheChoice() throws {
        let guide = AgentSetup.guide
        let store = AutomationStore(url: sandbox.appendingPathComponent("automations.json"))
        let env = ["PWD": sandbox.path, "HOME": sandbox.path]
        func cli(_ args: [String]) -> (output: String, error: String, status: Int32) { AutomationCLI.run(args, store: store, env: env, now: Date()) }
        var commands = guide.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { $0.hasPrefix("pullping automations focus") }
            .map { String($0.split(separator: "#", maxSplits: 1).first ?? "").split(separator: " ").dropFirst().map(String.init) }
        XCTAssertEqual(commands.map { $0.last ?? "" }, ["keep", "show"], "HARNESS: the guide's two focus commands")
        XCTAssertTrue(guide.contains("`pullping automations focus` prints the choice"), "HARNESS: the guide's bare focus line")
        commands.append(["automations", "focus"])
        var lines: [String] = []
        for args in commands {
            let r = cli(args)
            lines.append("pullping \(args.joined(separator: " ")) -> status \(r.status) \(r.output) \(r.error)")
            XCTAssertEqual(r.status, 0, "\(args): \(r.error)")
        }
        let bare = cli(["automations", "focus"]).output
        evidence("when-guide-commands.txt", lines.joined(separator: "\n"))
        XCTAssertTrue(bare.hasPrefix("Automatic runs: "), bare)
        let page = GuideApp.news.first { $0.id == "open-without-showing" }
        let changelog = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../CHANGELOG.md").standardized, encoding: .utf8)
        evidence("then-announcements.txt", "guide names --focus: \(guide.contains("--focus"))\nnews page: \(page?.title ?? "none")\nchangelog names it: \(changelog.contains("Open Without Showing"))")
        XCTAssertTrue(guide.contains("--focus"), "the guide names --focus")
        XCTAssertNotNil(page)
        XCTAssertTrue(page?.text.contains("Open Without Showing") ?? false)
        XCTAssertTrue(changelog.contains("Open Without Showing"))
    }

    // MARK: C-05

    func test_C05_theSkillDocNamesTheFocusChoiceAndItsCommands() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../plugin/pullping/skills/pullping/SKILL.md").standardized
        let skill = try String(contentsOf: url, encoding: .utf8)
        evidence("then-skill-hits.txt", ["--focus show|keep", "pullping automations focus", "without showing", "wins when a run resumes that session"].map { "\($0): \(skill.contains($0))" }.joined(separator: "\n"))
        XCTAssertTrue(skill.contains("--focus show|keep"), "the skill names --focus show|keep")
        XCTAssertTrue(skill.contains("pullping automations focus"), "the skill names automations focus")
        XCTAssertTrue(skill.contains("without showing"), "the skill says a resume opens without showing")
        XCTAssertFalse(skill.contains("wins over its rule"), "a link's choice only wins when its session is resumed")
        assertNoFailures()
    }
}
