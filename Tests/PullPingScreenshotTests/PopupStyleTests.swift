import AppKit
import PullPingCore
import SwiftUI
import XCTest
@testable import PullPing

/// Pop-up styles: the group block's geometry and accordion, and the themes' contrast. Pure, no windows.
@MainActor
final class PopupStyleTests: XCTestCase {
    /// One item: its own panel in its case's style. A second (pull request or note) folds both into the group block; later ones
    /// join it. The preview never counts (it steps aside). Only one panel is ever on screen, so none can move another.
    func test_placement() {
        typealias P = NotificationPanels
        XCTAssertEqual(P.placement(shown: nil), .own, "a single item uses the single panel")
        XCTAssertEqual(P.placement(shown: P.previewID), .own)
        XCTAssertEqual(P.placement(shown: "PR_1"), .newDigest)
        XCTAssertEqual(P.placement(shown: "note:x"), .newDigest, "a note beside a pill folds into the block")
        XCTAssertEqual(P.placement(shown: P.digestID), .intoDigest)
        XCTAssertTrue(P.isItemPanel("PR_1", note: false))
        for (id, note) in [(P.previewID, false), (P.digestID, false), ("note:x", true)] {
            XCTAssertFalse(P.isItemPanel(id, note: note), id)
        }
    }

    /// The panel's frame depends on its style and the screen only: its top edge sits `margin` under the visible frame's top
    /// whatever else happens (the 0.9 stack moved a hovered panel when one above it hid; there is no "above" now). A block
    /// on a small screen is capped to the visible frame and shows fewer rows.
    func test_frameFitsAndTopStays() {
        let screens = [NSRect(x: 0, y: 0, width: 1470, height: 919), NSRect(x: 0, y: 0, width: 1280, height: 520)]
        for visible in screens {
            for style in AlertStyle.allCases {
                let frame = NotificationPanels.frame(style, in: visible)
                XCTAssertEqual(frame.maxY, visible.maxY - 12, "\(style): top edge fixed")
                // The card; the transparent shadow inset around it may reach past the screen edge.
                let card = NSRect(x: frame.minX + style.inset, y: frame.minY + style.inset, width: frame.width - 2 * style.inset,
                                  height: frame.height - style.inset)
                XCTAssertTrue(visible.contains(card), "\(style) inside \(visible)")
                XCTAssertLessThanOrEqual(frame.height, visible.height - 24)
            }
            let frame = NotificationPanels.frame(.digest, in: visible)
            let block = PanelModel.sampleDigest(6)
            block.style = .digest
            block.block.room = frame.height - AlertStyle.digest.inset
            block.block.always = true
            let rows = content(block).rows
            XCTAssertLessThanOrEqual(block.block.height(rows), block.block.room, "every row open still fits \(visible)")
            XCTAssertGreaterThanOrEqual(block.block.shown(rows), 1)
        }
        let small = NotificationPanels.frame(.digest, in: screens[1])
        let state = PopupBlockState(always: true)
        state.room = small.height - AlertStyle.digest.inset
        XCTAssertLessThan(state.shown(content(PanelModel.sampleDigest(6)).rows), 5, "a small screen folds open rows into +N more")
    }

    /// At most five rows, the rest under "+N more"; the block grows a row at a time.
    func test_blockRowsAndOverflow() {
        typealias L = PopupBlockLayout
        XCTAssertEqual(L.shown(Array(repeating: L.row, count: 6), room: .greatestFiniteMagnitude), 5)
        XCTAssertEqual(L.shown(Array(repeating: L.row, count: 2), room: .greatestFiniteMagnitude), 2)
        XCTAssertEqual(L.row, 82, "state line, title, repository and branch")
        XCTAssertEqual(L.height([L.row, L.row], shown: 2), 36 + 2 * 82 + 44)
        XCTAssertEqual(L.shown([200, 200, 200], room: 36 + 2 * 200 + 44), 2, "only what fits")
        XCTAssertEqual(L.shown([200, 200], room: 10), 1, "at least one row")
        XCTAssertEqual(AlertStyle.digest.expandedHeight, L.maxHeight)
        // Open: the title's lines, who said it where, the quote's lines (≤ 5), "+N more", the buttons.
        var row = PopupContent(level: .needsYou, symbol: "at", state: "Mentioned", title: "Short", detail: "One line")
        XCTAssertEqual(L.openHeight(row), 141, "82 + 15 + 8 + 26 + 10")
        row.context = "sam mentioned you in a comment"
        row.others = ["CI passed"]
        row.title = String(repeating: "A long pull request title ", count: 4)
        row.detail = String(repeating: "word ", count: 300)
        XCTAssertEqual(L.titleLines(row), 2)
        XCTAssertEqual(L.quoteLines(row), 5, "the quote stops at 5 lines")
        XCTAssertEqual(L.openHeight(row), 255, "82 + 17 + 18 + 5 × 15 + 19 + 8 + 26 + 10")
        XCTAssertEqual(L.lines(nil, font: .systemFont(ofSize: 12), width: 300, max: 5), 0)
        let six = content(PanelModel.sampleDigest(6))
        XCTAssertEqual(six.rows.count, 6)
        XCTAssertEqual(six.state, "6 updates")
        XCTAssertEqual(PopupBlockState().shown(six.rows), 5, "+1 more")
        XCTAssertEqual(six.rows.first?.meta, "acme/api #214")
        XCTAssertEqual(six.rows.first?.who, "riley · now")
        XCTAssertEqual(six.rows[2].who, "jordan · 4 min")
        XCTAssertEqual(Set(six.rows.map(\.id)).count, 6, "rows keep their own identity")
        XCTAssertEqual(content(PanelModel.sampleDigest(1)).state, "1 update")
        XCTAssertEqual(NotificationContent.ago(Date(timeIntervalSince1970: 0), now: Date(timeIntervalSince1970: 3 * 3600)), "3 h")
    }

    /// Click to expand: a click opens a row and closes the row a click opened before; a second click closes it. An urgent row
    /// starts open and a click closes it. Only the block's height changes. Always expanded: every row is open.
    func test_accordion() {
        let rows = content(PanelModel.sampleDigest(4)).rows  // review, fix (urgent), direct, ready
        let state = PopupBlockState()
        let start = state.height(rows)
        XCTAssertEqual(rows.map(state.isOpen), [false, true, false, false])
        state.toggle(rows[0])
        XCTAssertEqual(rows.map(state.isOpen), [true, true, false, false])
        XCTAssertEqual(state.height(rows), start + PopupBlockLayout.openHeight(rows[0]) - PopupBlockLayout.row)
        state.toggle(rows[2])
        XCTAssertEqual(rows.map(state.isOpen), [false, true, true, false], "accordion: the open one closes")
        state.toggle(rows[2])
        XCTAssertEqual(rows.map(state.isOpen), [false, true, false, false])
        XCTAssertEqual(state.height(rows), start)
        state.toggle(rows[1])
        XCTAssertEqual(rows.map(state.isOpen), [false, false, false, false], "an urgent row closes on a click")
        state.toggle(rows[1])
        XCTAssertEqual(rows.map(state.isOpen), [false, true, false, false])
        state.always = true
        XCTAssertEqual(rows.map(state.isOpen), [true, true, true, true])
    }

    /// "Dismiss All" runs every row's ✕ (the rows under "+N more" too) and leaves a row without one alone.
    func test_dismissAllRunsEveryRowClose() {
        var dismissed: [String] = []
        let model = PanelModel.sampleDigest(6)
        var rows = NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {},
                                       dismissPR: { dismissed.append($0) }, onHover: { _ in }).content.rows
        XCTAssertEqual(rows.count, 6)
        XCTAssertTrue(rows.allSatisfy { $0.close?.run != nil }, "every row has its ✕")
        rows[2].close = nil
        PopupView.dismissAll(rows)
        XCTAssertEqual(dismissed, model.rows.map(\.pr.id).enumerated().filter { $0.offset != 2 }.map(\.element))
    }

    /// The detail card sits left of the pop-up, level with what is hovered, inside the screen; a tooltip or menu under its
    /// button, above it when there is no room below.
    func test_floatPlacement() {
        typealias F = PopupFloatPanels
        let visible = NSRect(x: 0, y: 0, width: 1470, height: 919)
        let popup = NSRect(x: 1026, y: 600, width: 420, height: 300)
        let card = F.beside(CGSize(width: 350, height: 200), popup, top: 880, in: visible)
        XCTAssertEqual(card.maxX, popup.minX - 8)
        XCTAssertEqual(card.maxY, 880)
        XCTAssertEqual(F.beside(CGSize(width: 350, height: 200), popup, top: 100, in: visible).minY, 8, "kept on screen")
        let button = NSRect(x: 1400, y: 620, width: 60, height: 26)
        let tip = F.below(CGSize(width: 200, height: 24), button, in: visible)
        XCTAssertEqual(tip.maxY, button.minY - 6)
        XCTAssertEqual(tip.maxX, visible.maxX - 8, "pulled in from the right edge")
        XCTAssertEqual(F.below(CGSize(width: 200, height: 24), NSRect(x: 100, y: 10, width: 60, height: 26), in: visible).minY, 36 + 6, "above when no room")
    }

    /// While the pointer is on the pop-up, changes wait for it to leave; the pop-up's own buttons act at once.
    func test_hoverHolds() {
        XCTAssertTrue(NotificationPanels.holds(hovering: true, acting: false))
        XCTAssertFalse(NotificationPanels.holds(hovering: true, acting: true))
        XCTAssertFalse(NotificationPanels.holds(hovering: false, acting: false))
    }

    /// The words come from the event the title is about (the lead), not the latest; the rest read "+N more".
    func test_textFollowsTheLead() throws {
        let model = try XCTUnwrap(PanelModel.textScenarios().first { $0.name == "coalesced" }?.model)
        XCTAssertEqual(model.events.last?.kind, .ciPassed, "the latest is not the lead")
        let c = content(model)
        XCTAssertEqual(c.state, "Mentioned")
        XCTAssertEqual(c.detail, "@dana can you OK the migration? It runs on live data tonight.")
        XCTAssertEqual(c.context, "jordan mentioned you in a comment")
        XCTAssertEqual(c.others, ["CI passed", "riley pushed 4e1d0aa"])
        XCTAssertEqual(c.who, "jordan · 2 min")
        XCTAssertEqual(c.stateDetail, "3 updates")
    }

    /// Urgent rows start (and stay) open: a fix, an offer to answer, a note. The rest wait for a click.
    func test_urgentStartsExpanded() {
        let block = PanelModel.sampleDigest(6)  // review, fix, direct, ready, update (Run offer), comments
        let note = PanelModel.sample(.note, id: "note:x")
        block.rows.insert(note, at: 0)
        XCTAssertEqual(content(block).rows.map(\.urgent), [true, false, true, false, false, true, false])
        XCTAssertEqual(content(block).rows.map(PopupBlockState().isOpen), [true, false, true, false, false, true, false])
        let row = content(block).rows[1]
        XCTAssertEqual(row.close?.title, "Dismiss", "every row can be dropped")
        XCTAssertFalse(row.actions.contains { $0.title == "Dismiss" }, "its ✕ is `close`, drawn in the row's top line")
        XCTAssertTrue(row.actions.contains { $0.title == "Snooze" && $0.menu != nil } && row.actions.contains { $0.title == "Mute PR" }, "the item's own actions")
    }

    /// A run started or failed on a pull request: its pop-up shows the run line instead of its buttons and opens to show it; a
    /// group row starts open and a failed row keeps the block up; a running line ends only if no newer line replaced it.
    func test_runLine() {
        let model = PanelModel.sample(.comments)
        model.actions = [PanelAction(id: Automation.handlerID, title: "Handle with Agent") {}]
        func content(_ m: PanelModel) -> PopupContent {
            NotificationContent(model: m, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
        }
        XCTAssertNil(content(model).run)
        let starting = RunLine(phase: .starting, text: "Starting Handle with Agent…")
        NotificationPanels.apply(starting, to: model)
        XCTAssertEqual(content(model).run, starting, "the line replaces the action row")
        XCTAssertTrue(model.pinned, "a Capsule or Island opens to show it")

        let running = RunLine(phase: .running, text: "Agent running · Handle with Agent in Ghostex")
        XCTAssertTrue(NotificationPanels.dismissesRun(scheduled: running, now: running))
        XCTAssertFalse(NotificationPanels.dismissesRun(scheduled: running, now: nil), "a failure cleared it: stays")
        XCTAssertFalse(NotificationPanels.dismissesRun(scheduled: running, now: RunLine(phase: .running, text: running.text)), "a newer run")

        let digest = PanelModel.sampleDigest(3)
        digest.alert = false
        digest.rows.forEach { $0.alert = false; $0.actions = [] }
        let row = digest.rows[2]
        XCTAssertFalse(NotificationPanels.isUrgent(row), "a plain row starts closed")
        XCTAssertTrue(NotificationPanels.apply(RunLine(phase: .running, text: "Agent running"), to: row))
        XCTAssertTrue(NotificationPanels.isUrgent(row), "its group row starts open")
        XCTAssertEqual(content(digest).rows.map { $0.run != nil }, [false, false, true], "only that pull request's row")
        XCTAssertFalse(NotificationPanels.staysUp(digest), "running: the hide timer may still take it")
        NotificationPanels.apply(RunLine(phase: .failed, text: "no terminal · Couldn't start Handle with Agent"), to: row)
        XCTAssertTrue(NotificationPanels.staysUp(digest), "a failure stays until closed")

        // An offer to answer keeps its Run button: a started run doesn't replace it, a failure does.
        let offer = PanelModel.sample(.update)
        XCTAssertTrue(NotificationPanels.hasOffer(offer))
        XCTAssertFalse(NotificationPanels.apply(RunLine(phase: .running, text: "Agent running"), to: offer))
        XCTAssertNil(offer.run)
        XCTAssertTrue(NotificationPanels.apply(RunLine(phase: .failed, text: "no terminal"), to: offer))
        // A click on the Run button answers the offer: it leaves the model, so the run's line can show.
        let asked = PanelModel.sample(.update)
        asked.run = nil
        let run = content(asked).actions.first { $0.title.hasPrefix("Run ") }
        XCTAssertNotNil(run)
        run?.run?()
        XCTAssertFalse(NotificationPanels.hasOffer(asked), "the clicked offer is gone")
    }

    /// The hide timer leaves alerts, pinned panels and a block with an alert or an offer row; a block of banners hides.
    func test_staysUp() {
        let digest = PanelModel.sampleDigest(6)
        digest.alert = false
        digest.rows.forEach { $0.alert = false }
        XCTAssertTrue(NotificationPanels.staysUp(digest), "the update row offers Run Deploy Preview")
        digest.rows.removeAll { !$0.actions.isEmpty }
        XCTAssertFalse(NotificationPanels.staysUp(digest), "banners only")
        digest.rows[0].alert = true
        XCTAssertTrue(NotificationPanels.staysUp(digest))
        let offer = PanelModel.sample(.update)
        offer.alert = false
        XCTAssertFalse(NotificationPanels.staysUp(offer), "a single panel relies on its pin")
        offer.pinned = true
        XCTAssertTrue(NotificationPanels.staysUp(offer))
        XCTAssertEqual(AlertStyle.perCase, [.hairline, .capsule, .island])
    }

    func content(_ model: PanelModel) -> PopupContent {
        NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }).content
    }

    /// Every sample really is its case, so Preview and the pictures show what they say.
    func test_samplesMatchTheirCase() {
        for c in PopupCase.allCases where c != .note {
            let model = PanelModel.sample(c)
            XCTAssertEqual(Notify.popupCase(model.events, pr: model.pr), c, c.rawValue)
        }
    }

    /// Every text token of every theme reaches 4.5:1, light and dark: ink, secondary ink and each level hue on the opaque card
    /// surface and on the Island, and the filled button's text on each hue. A new theme is checked by adding it to `all`.
    func test_themeContrast() {
        var dark = EnvironmentValues()
        dark.colorScheme = .dark
        var light = EnvironmentValues()
        light.colorScheme = .light
        typealias RGB = (Double, Double, Double)
        func rgb(_ color: Color, _ env: EnvironmentValues, over base: RGB) -> RGB {
            let r = color.resolve(in: env)  // red/green/blue are gamma-encoded sRGB; blend there, as the screen does
            let a = Double(r.opacity)
            return (Double(r.red) * a + base.0 * (1 - a), Double(r.green) * a + base.1 * (1 - a), Double(r.blue) * a + base.2 * (1 - a))
        }
        func ratio(_ a: RGB, _ b: RGB) -> Double {
            func lin(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
            func lum(_ c: RGB) -> Double { 0.2126 * lin(c.0) + 0.7152 * lin(c.1) + 0.0722 * lin(c.2) }
            let (x, y) = (lum(a), lum(b))
            return (max(x, y) + 0.05) / (min(x, y) + 0.05)
        }
        XCTAssertEqual(ratio((1, 1, 1), (0, 0, 0)), 21, accuracy: 0.01, "the formula: white on black is 21:1")
        XCTAssertEqual(ratio(rgb(.white, light, over: (0, 0, 0)), rgb(.black, light, over: (1, 1, 1))), 21, accuracy: 0.01)
        XCTAssertNotEqual(rgb(Theme.needsYou, dark, over: (0, 0, 0)).0, rgb(Theme.needsYou, light, over: (0, 0, 0)).0, accuracy: 0.01,
                          "dynamic hues resolve per environment")
        for theme in PopupTheme.all {
            // (background, environment): the card in light and dark, and the Island (always dark).
            for (place, background, env) in [("card light", theme.surfaceOpaque, light), ("card dark", theme.surfaceOpaque, dark),
                                              ("island", theme.islandFill, dark)] {
                let base = rgb(background, env, over: (1, 1, 1))
                var texts: [(String, Color)] = [("ink", theme.ink), ("secondaryInk", theme.secondaryInk)]
                texts += PopupLevel.allCases.map { ("\($0)", theme.hue($0)) }
                for (name, color) in texts {
                    XCTAssertGreaterThanOrEqual(ratio(rgb(color, env, over: base), base), 4.5, "\(theme.id) \(place): \(name)")
                }
                for level in PopupLevel.allCases {
                    let fill = rgb(theme.hue(level), env, over: base)
                    XCTAssertGreaterThanOrEqual(ratio(rgb(theme.onSignal, env, over: fill), fill), 4.5, "\(theme.id) \(place): onSignal on \(level)")
                }
            }
        }
    }
}

/// Review renders for Roy: every style × case × light/dark, the default ladder, the group block, Settings › Pop-ups and the Guide pages,
/// with an index.html. Skipped unless RENDER_STYLES is set (1 = build/popup-styles).
///   RENDER_STYLES=1 swift test --filter ScreenshotRenderTests/test_renderStyles
extension ScreenshotRenderTests {
    func test_renderStyles() throws {
        guard let flag = ProcessInfo.processInfo.environment["RENDER_STYLES"] else { throw XCTSkip("set RENDER_STYLES=1 to render") }
        let dir = URL(fileURLWithPath: flag == "1" ? FileManager.default.currentDirectoryPath + "/build/popup-styles" : flag)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var sections: [(title: String, note: String, images: [String])] = []
        func file(_ name: String) -> URL { dir.appendingPathComponent(name + ".png") }

        func content(_ model: PanelModel, open: Bool) -> NotificationContent {
            NotificationContent(model: model, onOpen: {}, onSnooze: { _ in }, onMute: {}, onDismiss: {}, onHover: { _ in }, forceExpanded: open)
        }
        /// A panel on a desktop-like backdrop, `pad` around its whole (fixed) frame.
        @discardableResult
        func shot(_ name: String, _ model: PanelModel, open: Bool, dark: Bool, appearance: NSAppearance.Name? = nil,
                  theme: PopupTheme = .nativeGlass) throws -> NSBitmapImageRep {
            let size = model.style.panelSize
            return try render(content(model, open: open).environment(\.popupTheme, theme).padding(16).background(Self.backdrop(dark)),
                              size: NSSize(width: size.width + 32, height: size.height + 32), dark: dark, appearance: appearance, to: file(name))
        }
        func styled(_ c: PopupCase, _ style: AlertStyle, edit: (PanelModel) -> Void = { _ in }) -> PanelModel {
            let model = PanelModel.sample(c)
            model.style = style
            edit(model)
            return model
        }
        let modes = [("light", false), ("dark", true)]

        // The default ladder: each case as it first appears.
        var ladder: [String] = []
        for c in PopupCase.allCases {
            for (mode, dark) in modes {
                let name = "ladder-\(c.rawValue)-\(mode)"
                let model = styled(c, c.defaultStyle) { $0.pinned = $0.actions.contains { $0.id != Automation.handlerID } && $0.note == nil }
                try shot(name, model, open: false, dark: dark)
                ladder.append(name)
            }
        }
        sections.append(("Default ladder", "Each case in its default style, as it first appears (an offer starts open; notes are always open).", ladder))

        // Pop-up text: one Island per kind of text, open; the group block of seven with one row open; the hover card left of a
        // pop-up, a tooltip and the Snooze menu (each a child panel live; composed here).
        var text: [String] = []
        let scenarios = PanelModel.textScenarios()
        for (name, model) in scenarios {
            model.style = .island
            try shot("text-\(name)", model, open: true, dark: true)
            text.append("text-\(name)")
        }
        let group = PanelModel.textDigest()
        group.block.room = group.block.height(content(group, open: true).content.rows)
        try render(content(group, open: true).padding(16).background(Self.backdrop(true)),
                   size: NSSize(width: AlertStyle.digest.panelSize.width + 32, height: group.block.room + 24 + 32), dark: true, to: file("text-group-7"))
        text.append("text-group-7")
        let hovered = try XCTUnwrap(scenarios.first { $0.name == "mention-review" }?.model)
        let hoveredContent = content(hovered, open: true).content
        try render(HStack(alignment: .top, spacing: 8 - 24) {
                       PopupCardView(content: hoveredContent).padding(.top, 0)
                       content(hovered, open: true)
                   }.padding(16).background(Self.backdrop(true)),
                   size: NSSize(width: PopupCardView.width + AlertStyle.island.panelSize.width + 16, height: 360), dark: true, to: file("text-hover-card"))
        text.append("text-hover-card")
        let snooze = try XCTUnwrap(hoveredContent.actions.first { $0.menu != nil })
        try render(VStack(alignment: .leading, spacing: 6) {
                       content(hovered, open: true).frame(height: 230, alignment: .top)
                       HStack(alignment: .top, spacing: 24) {
                           PopupTipView(text: snooze.help ?? "")
                           PopupMenuView(items: snooze.menu ?? [], pick: { _ in })
                       }.padding(.leading, 40)
                   }.padding(16).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Self.backdrop(true)),
                   size: NSSize(width: 720, height: 520), dark: true, to: file("text-tip-and-snooze-menu"))
        text.append("text-tip-and-snooze-menu")
        sections.insert(("Pop-up text", "The Island (the default for every case), open: who · age on the state line, repository and branch under the title, who said it where, the quote (markdown cleaned, your @login highlighted), \"+N more\". Then the group block of seven with one row opened by a click, the hover detail card left of a pop-up, and the Snooze tooltip and menu.", text), at: 0)

        // Every theme × style × case, collapsed (c) and open (x): a new theme or shape is rendered here without edits.
        for theme in PopupTheme.all {
        for style in AlertStyle.perCase {
            var images: [String] = []
            for c in PopupCase.allCases {
                let states: [(String, Bool)] = style == .hairline || c == .note ? [("x", true)] : [("c", false), ("x", true)]
                for (state, open) in states {
                    for (mode, dark) in modes {
                        let name = "\(theme.id)-\(style.rawValue)-\(c.rawValue)-\(state)-\(mode)"
                        let bitmap = try shot(name, styled(c, style), open: open, dark: dark, theme: theme)
                        images.append(name)
                        if style == .island, dark, let light = NSBitmapImageRep(data: try Data(contentsOf: file(name.replacingOccurrences(of: "-dark", with: "-light")))) {
                            // The Island is the same in both appearances, minus the backdrop: compare its middle row.
                            let y = 16 + 18
                            for x in stride(from: 40, to: Int(Theme.panelWidth) - 40, by: 7) {
                                XCTAssertEqual(Self.pixel(bitmap, (x + 16 + 24) * 2, y * 2), Self.pixel(light, (x + 16 + 24) * 2, y * 2), "\(name) x=\(x)")
                            }
                        }
                    }
                }
            }
            for extra in ["offer", "long"] {
                for (state, open) in style == .hairline || extra == "offer" ? [("x", true)] : [("c", false), ("x", true)] {
                    for (mode, dark) in modes {
                        let name = "\(theme.id)-\(style.rawValue)-\(extra)-\(state)-\(mode)"
                        try shot(name, extra == "offer" ? Self.offer(style) : Self.long(style), open: open, dark: dark, theme: theme)
                        images.append(name)
                    }
                }
            }
            sections.append(("\(theme.name) · \(style.rawValue.capitalized)", "c = collapsed, x = open (forced; live it opens on hover or the pin). offer = Run buttons + Handle with Agent; long = long title, repo and \"Team review requested · 3 updates\".", images))
        }

        }

        // The group block: 2, 4 and 7 items (a note on top), all closed but the urgent ones, one opened by a click, and Always
        // expanded; plus 6 on a short screen (open rows fold into "+N more").
        var digests: [String] = []
        for theme in PopupTheme.all {
            for (count, mode, room) in [(2, "click", CGFloat.greatestFiniteMagnitude), (4, "click", .greatestFiniteMagnitude), (4, "open1", .greatestFiniteMagnitude),
                                        (7, "click", .greatestFiniteMagnitude), (7, "always", .greatestFiniteMagnitude), (6, "always-short", 520)] {
                for (appearance, dark) in modes {
                    let model = PanelModel.sampleDigest(min(count, 6))
                    if count == 7 { model.rows.insert(PanelModel.sample(.note, id: "note:x"), at: 0) }
                    model.style = .digest
                    model.block.always = mode.hasPrefix("always")
                    model.block.room = room
                    if mode == "open1" { model.block.expanded = model.rows[0].pr.id }
                    let name = "\(theme.id)-group-\(count)-\(mode)-\(appearance)"
                    try shot(name, model, open: true, dark: dark, theme: theme)
                    digests.append(name)
                }
            }
        }
        sections.insert(("Group block", "Two or more notifications on screen together: one card, newest first, at most five rows then \"+N more\". click = Click to expand (default): fixes, Run offers and notes start open, the rest open on a click (open1: the first row clicked open). always = Settings › Pop-ups › Updates in a group › Always expanded; always-short = a 520 pt card room, open rows fold into +N more. The block's top never moves; a click only grows it downward.", digests), at: 0)

        // Click-through guard: a collapsed compact panel's frame is transparent where only the open card would draw.
        for style in [AlertStyle.capsule, .digest] {  // the Island is always open
            let model = style == .digest ? PanelModel.sampleDigest(2) : styled(.comments, style)
            let size = style.panelSize
            let bitmap = try render(content(model, open: false), size: NSSize(width: size.width, height: size.height), dark: false,
                                    transparent: true, to: file("alpha-\(style.rawValue)"))
            let below = style == .digest ? Int(model.block.height(content(model, open: false).content.rows)) + 40 : 140  // past the card and its shadow
            XCTAssertEqual(bitmap.colorAt(x: Int(size.width), y: below * 2)?.alphaComponent, 0, "\(style) collapsed: empty below the row")
            XCTAssertGreaterThan(bitmap.colorAt(x: Int(size.width), y: 10 * 2)?.alphaComponent ?? 0, 0.9, "\(style) collapsed: the row is opaque")
            try? FileManager.default.removeItem(at: file("alpha-\(style.rawValue)"))
        }

        // Settings › Pop-ups (defaults, and one changed so Restore Defaults is on), plus two older tabs at the new 650 width.
        var settings: [String] = []
        let changed = Fixtures.sampleStore()
        changed.settings.alertStyles = [.comments: .capsule]
        for (mode, dark) in modes {
            for (name, view, height) in [("settings-popups", AnyView(PopupStyleTab(store: Fixtures.sampleStore())), PopupStyleTab.height),
                                         ("settings-popups-changed", AnyView(PopupStyleTab(store: changed)), PopupStyleTab.height),
                                         ("settings-notifications-650", AnyView(NotificationsTab(store: Fixtures.sampleStore())), NotificationsTab.height),
                                         ("settings-general-650", AnyView(GeneralTab(store: Fixtures.sampleStore())), GeneralTab.height)] {
                try render(view, size: NSSize(width: 650, height: height), dark: dark, to: file("\(name)-\(mode)"))
                settings.append("\(name)-\(mode)")
            }
        }
        sections.append(("Settings › Pop-ups", "New tab after Notifications; the Settings window is 650 pt wide now (was 580) so nine toolbar tabs fit — toolbar overflow is a live-only check.", settings))

        // The Guide and What's New pages this change adds or updates, as the guide window shows them.
        var guide: [String] = []
        for (mode, dark) in modes {
            for (list, ids) in [(GuideApp.tour, ["notifications", "pop-up-style"]), (GuideApp.news, ["pop-up-styles", "digest", "style-per-case"])] {
                let isNews = list.first?.list == .news
                // As a user updating from 0.9.1 sees them: What's New badges, tour capsules for new and updated pages.
                let labels = isNews ? list.map { GuidePageLabel(badge: GuideSchedule.badge($0, seen: "0.9.1").text) }
                    : list.map { GuidePageLabel(badge: GuideSchedule.tourCapsule($0, tourSeen: "0.9.1")) }
                for id in ids {
                    let model = GuideModel(pages: list, labels: labels, isNews: isNews)
                    model.page = try XCTUnwrap(list.firstIndex { $0.id == id })
                    let name = "\(isNews ? "news" : "tour")-\(id)-\(mode)"
                    try render(GuideView(model: model, close: {}), size: NSSize(width: 560, height: 520), dark: dark, to: file(name))
                    guide.append(name)
                }
            }
        }
        sections.insert(("Guide + What's New", "As a user updating from 0.9.1 sees them. What's New: digest (the group block, updated NEXT), pop-up-styles and style-per-case (reworded); tour: pop-up-style (updated NEXT) and notifications. Badges read NEXT until the release stamps them.", guide), at: 0)

        try Self.writeIndex(sections, to: dir)
    }

    static func pixel(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> [Int] {
        var p = [Int](repeating: 0, count: 4)
        rep.getPixel(&p, atX: x, y: y)
        return p
    }

    static func backdrop(_ dark: Bool) -> some View {
        LinearGradient(colors: dark ? [Color(white: 0.16), Color(white: 0.26)] : [Color(white: 0.80), Color(white: 0.90)],
                       startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    /// Run buttons and Handle with Agent with its chevron: the compact button row.
    static func offer(_ style: AlertStyle) -> PanelModel {
        let model = PanelModel.sample(.update)
        model.style = style
        model.actions += [PanelAction(id: UUID(), title: "Run Changelog") {}, PanelAction(id: UUID(), title: "Run Cleanup") {},
                          PanelAction(id: Automation.handlerID, title: "Handle with Agent") {},
                          PanelAction(id: Automation.handlerMenuActionID, title: "More Handle with Agent choices", run: {}, menu: { NSMenu() })]
        model.pinned = true
        return model
    }

    static func long(_ style: AlertStyle) -> PanelModel {
        let model = PanelModel.sample(.review)
        model.style = style
        model.pr.repo = "acme-platform/payments-reconciliation-service"
        model.pr.number = 10482
        model.pr.title = "Move the nightly reconciliation job to the new queue and retry failed batches with backoff"
        model.pr.roles = [.teamReviewRequested]
        model.events = (1...3).map {
            PREvent(id: "L\($0)", prID: model.pr.id, kind: .reviewRequested, actor: "riley", at: Date(timeIntervalSince1970: 1_796_000_000),
                    summary: "via team core", url: nil, isOwn: false)
        }
        return model
    }

    static func writeIndex(_ sections: [(title: String, note: String, images: [String])], to dir: URL) throws {
        var html = """
        <!doctype html><meta charset="utf-8"><title>PullPing pop-up styles</title>
        <style>body{font:14px -apple-system;margin:24px;background:#f4f4f6}h2{margin-top:36px}p{color:#555;max-width:900px}
        .g{display:flex;flex-wrap:wrap;gap:14px}figure{margin:0;background:#fff;padding:8px;border-radius:8px}
        figcaption{font:12px ui-monospace,monospace;color:#666;margin-top:4px}img{display:block;max-width:100%;height:auto}</style>
        <h1>PullPing pop-up styles (feature/popup-styles)</h1>
        <p>Offscreen renders at 2×, shown at 1×. Material renders flat offscreen (no blur of what is behind). Animations show their first frame.</p>

        """
        for section in sections {
            html += "<h2>\(section.title)</h2><p>\(section.note)</p><div class=g>"
            for image in section.images {
                let width = (NSImage(contentsOf: dir.appendingPathComponent(image + ".png"))?.size.width ?? 400)
                html += "<figure><img src=\"\(image).png\" width=\(Int(width))><figcaption>\(image)</figcaption></figure>"
            }
            html += "</div>\n"
        }
        try html.write(to: dir.appendingPathComponent("index.html"), atomically: true, encoding: .utf8)
    }
}
