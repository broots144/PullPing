import AppKit
import SwiftUI

// Pop-up kit, part 2 of 3: shapes (part 3, PopupFloats.swift: tooltips and menus). App-neutral: it knows `PopupContent`, `PopupTheme` and the app's style enum under the name
// `PopupShape` (the app declares `typealias PopupShape = <its style enum>`). A new shape is one enum case, its geometry entry
// below, one view (a `…Card` property) and one line in `PopupView.body`'s switch. The Digest is the one group shape (the group
// block): it draws `content.rows`, one line each, that open in place on a click (`PopupBlockState`, `PopupBlockLayout`).

/// A button in a pop-up. `run` nil: a plain label (e.g. "+2").
struct PopupAction {
    enum Display { case titleAndIcon, title, icon }
    var title: String
    var symbol: String?
    var display = Display.titleAndIcon
    /// The one filled button (the level hue); the rest have a soft fill.
    var prominent = false
    /// Horizontal padding: narrower for icon-only buttons next to long ones.
    var padding: CGFloat = 10
    /// Room first when the row is full (long titles truncate last).
    var priority: Double = 0
    /// The tooltip (drawn by the pop-up: the panel is never key, so `.help` never shows); also VoiceOver's hint.
    var help: String?
    var run: (() -> Void)?
    /// Set: the button opens this menu below itself (Snooze ⌄) and draws a chevron; `run` is not used.
    var menu: [PopupMenuItem]?
    /// The word on a closed Capsule or group row ("Handle"). Set for an agent's main button: it shows there too, without opening.
    var short: String?
    /// It is in the menu of the chevron beside it too, so it goes first when the row has no room.
    var inMenu = false
}

/// What a pop-up shows; every shape draws the same content.
struct PopupContent {
    enum Behavior {
        /// Capsule and Island collapse to one row and open on hover or the pin.
        case collapsible
        /// A message to read: open in every shape, no pin.
        case alwaysOpen
        /// A summary: one row in every compact shape, no pin.
        case neverOpens
    }

    var level: PopupLevel
    var symbol: String
    /// What kind of item it is: its tile, and the first word of its repository line (nil: a circle with `symbol`).
    var kind: PopupKind?
    /// One plain sentence that says what happened ("riley asked you to review"): a lone pop-up's biggest words. nil: `state`.
    var headline: String?
    /// What it is about, in words ("Review requested"); never colour alone.
    var state: String
    /// Added to `state` where there is room ("3 updates").
    var stateDetail: String?
    var title: String?
    /// "acme/api #214".
    var meta: String?
    /// Under `meta`: the head branch, drawn with a branch symbol in monospace…
    var branch: String?
    /// …or, without one, a plain line ("Issue · opened by sam").
    var subMeta: String?
    /// Right of the state line: who and how long ago ("sam · 4 min").
    var who: String?
    /// Who said it where, above the quote ("sam mentioned you in a comment").
    var context: String?
    /// The quote: what was said, or the sentence for the notification's type; a message's text.
    var detail: String?
    var detailLines = 3
    /// Under the quote: the next step ("Review it", "Nothing to do"), drawn after "Next:".
    var next: String?
    /// Drawn in the needs-you hue inside `detail` (the user's "@login").
    var highlight: String?
    /// The panel's other updates, newest first ("CI passed", "riley pushed 4e1d0aa"): "+2 more: …".
    var others: [String] = []
    /// What the checks and reviews say, in quiet pills where the item is open: "9 of 9 checks passed", "1 approval".
    var checks: [(text: String, symbol: String)] = []
    /// Trailing label, e.g. the account.
    var badge: (text: String, symbol: String)?
    /// The main action: the Capsule keeps it in its top row, so it never moves when the pill opens.
    var primary: PopupAction?
    var actions: [PopupAction] = []
    /// A run started or failed: this line replaces the buttons (`actionRow`, a group row's buttons).
    var run: RunLine?
    var runActions: [PopupAction] = []  // a waiting run's, `waitingRow`
    var behavior = Behavior.collapsible
    /// Digest: one row per item, newest first (each row's level, symbol, state, meta, title, detail and actions). It shows at
    /// most `PopupBlockLayout.maxRows` and as many as fit, then "+N more".
    var rows: [PopupContent] = []
    /// A Digest row's identity: its open state follows it when rows are added or move.
    var id = ""
    /// A Digest row that starts open (it needs reading or an answer); a click can still close it.
    var urgent = false
    /// A Digest row's ✕: drawn in its top line, open or closed (VoiceOver: "Dismiss <title>"); "Dismiss All" runs every row's.
    var close: PopupAction?
    /// Spoken by VoiceOver for the collapsed row.
    var accessibilityLabel: String {
        [state, stateDetail, headline == state ? nil : headline, who, title, meta, branch ?? subMeta, next.map { "Next: " + $0 }].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Geometry: the open card's most (the panel's fixed frame; the card sizes to its content inside it, top-aligned), the
/// collapsed card's height (nil: never collapses) and the transparent inset every shape keeps around itself for its shadow
/// (sides and bottom). Widths come from the app.
extension PopupShape {
    var expandedHeight: CGFloat {
        switch self {
        case .hairline: 345
        case .capsule: 335
        case .island: 345
        case .digest: PopupBlockLayout.maxHeight
        }
    }

    /// The Capsule's state line, sentence and title; the Hairline, Island and group block never collapse (the Island is
    /// drawn open since 0.11.0: it is the default for every case and says what happened at once).
    var collapsedHeight: CGFloat? { self == .capsule ? 82 : nil }

    /// The Island and the group block take the header's gradient; the Hairline and the Capsule are plain cards.
    var hasGradient: Bool { self == .island || self == .digest }

    /// Every shape draws its own shadow inside this transparent inset.
    var inset: CGFloat { 24 }
}

/// A pop-up in its shape and the environment's `popupTheme`, inside a fixed frame (`width` + 2 × inset by open height + inset),
/// top-centred: a card opens inside it and the empty area stays transparent (clicks pass through it).
struct PopupView: View {
    let shape: PopupShape
    let content: PopupContent
    var width: CGFloat
    var pinned = false
    /// Review renders and Guide pictures: a compact shape drawn open, without hover.
    var forceExpanded = false
    /// A click on the body (nil: none, e.g. a message).
    var onTap: (() -> Void)?
    var onDismiss: () -> Void
    var onPin: () -> Void = {}
    /// Hover started, or ended (0.3 s after the pointer left).
    var onHover: (Bool) -> Void = { _ in }
    /// The Digest's open rows and the room the screen leaves it; nil: a fresh state (renders, pictures).
    var block: PopupBlockState?

    @Environment(\.popupTheme) var theme
    @Environment(\.popupFloats) var floats
    @Environment(\.colorSchemeContrast) var contrast
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @State var hovering = false
    @State var hoverGeneration = 0
    /// The block's state when the app passes none, kept across updates.
    @State var ownBlock = PopupBlockState()

    var body: some View {
        Group {
            switch shape {
            case .hairline: hairlineCard
            case .capsule: capsuleCard
            case .island: islandCard
            case .digest: digestCard
            }
        }
        .frame(width: width + 2 * shape.inset, height: min(shape.expandedHeight, blockState.room) + shape.inset, alignment: .top)
        .onChange(of: hovering) { _, inside in onHover(inside) }
    }

    // MARK: Hairline, Island

    /// The plain card: flat buttons.
    var hairlineCard: some View { lone(RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous), plain: true) }

    /// The default: the open pop-up's header as a card, soft buttons.
    var islandCard: some View { lone(RoundedRectangle(cornerRadius: theme.islandRadius, style: .continuous), plain: false) }

    func lone(_ shapeView: RoundedRectangle, plain: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PopupSourceTag()
                statePill(withDetail: true).layoutPriority(1)
                Spacer(minLength: 6)
                if let who = content.who { whoText(who) }
                closeButton
            }
            .frame(height: 20)
            HStack(alignment: .top, spacing: 12) {
                itemTile(content, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    headline(lines: 2)
                    itemLines(content, titleFont: theme.rowTitleFont, titleLines: 2)
                    quoteBlock(content, lines: content.detailLines, context: false).padding(.top, 6)
                }
            }
            .padding(.top, 9)
            ViewThatFits(in: .horizontal) {  // level with the text while the buttons have room there, else from the card's edge
                actionRow(includePrimary: true, plain: plain).padding(.leading, 56)
                actionRow(includePrimary: true, plain: plain)
                actionRow(includePrimary: true, plain: plain, fit: .fewer).padding(.leading, 56)
                actionRow(includePrimary: true, plain: plain, fit: .fewer)
                actionRow(includePrimary: true, plain: plain, fit: .lines)
            }
            .padding(.top, 11)
        }
        .padding(.leading, 14).padding(.trailing, 12).padding(.top, 10).padding(.bottom, 13)
        .frame(width: width, alignment: .topLeading)
        .modifier(card(shapeView))
    }

    /// What every shape is drawn on: its surface, its edge and shadow, its hover and click area.
    func card(_ shapeView: RoundedRectangle) -> PopupCardChrome {
        PopupCardChrome(shape: shapeView, gradient: shape.hasGradient, hovering: $hovering, generation: $hoverGeneration, onTap: onTap)
    }

    /// The sentence that says what happened.
    func headline(lines: Int) -> some View {
        Text(verbatim: content.headline ?? content.state).font(theme.headlineFont).foregroundStyle(theme.ink).lineLimit(lines)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The item's kind; a message has only its state.
    @ViewBuilder func itemTile(_ c: PopupContent, size: CGFloat) -> some View {
        if let kind = c.kind { LookTile(kind: kind, size: size) } else { LookCircle(level: c.level, symbol: c.symbol, size: size) }
    }

    /// "Issue · " in the kind's colour.
    func kindPrefix(_ c: PopupContent) -> Text {
        c.kind.map { Text(verbatim: $0.word).fontWeight(.bold).foregroundStyle($0.hue) + Text(verbatim: " · ") } ?? Text(verbatim: "")
    }

    // MARK: Capsule

    var capsuleCard: some View {
        let open = isOpen
        return VStack(alignment: .leading, spacing: 0) {
            // The top part stays put when the pill opens: the primary action never moves under the pointer.
            HStack(spacing: 12) {
                itemTile(content, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        PopupSourceTag()
                        statePill(withDetail: false)
                        Spacer(minLength: 4)
                        if pinnable { pinButton }
                        closeButton
                    }
                    .frame(height: 22)
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: content.headline ?? content.state).font(theme.titleFont).foregroundStyle(theme.ink)
                            if let line = content.title ?? content.detail {
                                (open ? Text(verbatim: line) : kindPrefix(content) + Text(verbatim: line)).font(theme.metaFont).foregroundStyle(theme.secondaryInk)
                                    .tip(PopupBlockLayout.cut(line, shown: 1, width: width - 96 - (content.primary.map { PopupBlockLayout.width([$0]) } ?? 0), font: PopupBlockLayout.rounded(12, .medium)))
                            }
                        }
                        .lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                        if let primary = content.primary { button(primary, plain: false, short: true) }
                    }
                }
            }
            .frame(height: 82)
            .accessibilityElement(children: .contain)
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    itemLines(content, titleFont: theme.rowTitleFont, titleLines: 0)
                    quoteBlock(content, lines: min(content.detailLines, 2), context: false).padding(.top, 6)
                    ViewThatFits(in: .horizontal) { ForEach(Fit.allCases, id: \.self) { actionRow(includePrimary: false, plain: false, fit: $0) } }.padding(.top, 10)
                }
                .padding(.leading, 56).padding(.bottom, 14)
            }
        }
        .padding(.leading, 16).padding(.trailing, 14)
        .frame(width: width, height: open ? nil : shape.collapsedHeight, alignment: .topLeading)
        .modifier(card(RoundedRectangle(cornerRadius: theme.capsuleRadius, style: .continuous)))
        .animation(openAnimation, value: open)
    }

    // MARK: Digest

    var blockState: PopupBlockState { block ?? ownBlock }

    /// The group block: a header, a card per item, then "+N more" and the one
    /// filled button. Its top stays put; a click that opens or closes a row only grows or shrinks it downward. Hover never
    /// changes its size.
    var digestCard: some View {
        let state = blockState
        let rows = content.rows.isEmpty ? [content] : content.rows
        let shown = state.shown(rows)
        let more = rows.count - shown
        var main = content.primary
        if rows.contains(where: { $0.primary?.short != nil }) { main?.prominent = false }  // an open row's agent button is the filled one
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PopupSourceTag()
                PopupSourceTag.dot(13)
                Text(Image(systemName: content.symbol)).foregroundStyle(theme.hue(content.level)).accessibilityHidden(true)
                Text(verbatim: content.state).font(theme.rowTitleFont).foregroundStyle(theme.ink)
                if let detail = content.stateDetail { Text(verbatim: "· " + detail).foregroundStyle(theme.secondaryInk) }
                Spacer(minLength: 4)
                button(PopupAction(title: "Close All", help: "Close every notification; the items stay in PullPing", run: { Self.dismissAll(rows); onDismiss() }), plain: false)
            }
            .font(theme.metaFont).lineLimit(1)
            .frame(height: PopupBlockLayout.header)
            .accessibilityElement(children: .contain)
            .accessibilityLabel([content.state, content.stateDetail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
            ForEach(rows.prefix(shown), id: \.id) { row in
                digestRow(row, open: state.isOpen(row), toggle: state.always ? nil : { state.toggle(row) })
            }
            HStack(spacing: 8) {
                if more > 0 { Text(verbatim: "+\(more) more").font(theme.metaFont).foregroundStyle(theme.secondaryInk).lineLimit(1) }
                Spacer(minLength: 4)
                if let main { button(main, plain: false) }
            }
            .frame(height: PopupBlockLayout.footer)
        }
        .padding(.leading, 14).padding(.trailing, 11)
        .frame(width: width, height: state.height(rows), alignment: .topLeading)
        .modifier(card(RoundedRectangle(cornerRadius: theme.islandRadius, style: .continuous)))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.expanded)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.closed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.state)
    }

    /// "Close All": every row's ✕ (the hidden "+N more" rows too); a row without one is left alone. The last row's closes the pop-up.
    static func dismissAll(_ rows: [PopupContent]) {
        for row in rows { row.close?.run?() }
    }

    /// One block row. Its top never moves: symbol, state and who · age, the title, repository, and the chevron.
    /// Open, the title takes two lines and the row adds the branch, who said it where, the quote (≤ 5 lines), "+N more" and every button,
    /// the main one (Resume Session, Handle with Agent) first and filled; without an agent the footer holds the card's one filled button.
    /// Closed, an agent's main button is a small one beside the repository.
    /// `toggle` nil: Always expanded, no chevron. A click on the row's top runs `toggle`.
    func digestRow(_ row: PopupContent, open: Bool, toggle: (() -> Void)?) -> some View {
        let buttons = PopupBlockLayout.rowButtons(row)
        let agent = open || row.run != nil ? nil : row.primary.flatMap { $0.short == nil ? nil : $0 }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                itemTile(row, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        LookPill(text: [row.state, row.stateDetail].compactMap { $0 }.joined(separator: " · "), symbol: row.symbol, level: row.level, strong: true)
                            .layoutPriority(1)
                        if let who = row.who { whoText(who) }
                    }
                    .lineLimit(1)
                    .frame(height: 18)
                    itemLines(row, titleFont: theme.rowTitleFont, titleLines: open ? PopupBlockLayout.titleLines(row) : 1, branch: open, metaRoom: agent == nil ? 0 : 36, titleWidth: PopupBlockLayout.titleWidth)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 4)
                if let toggle {
                    iconButton(open ? "chevron.up" : "chevron.down", label: open ? "Hide Details" : "Show Details",
                               help: open ? "Hide the details and buttons" : "Show the details and buttons", action: toggle)
                } else {
                    Color.clear.frame(width: 22, height: 22).accessibilityHidden(true)
                }
                if let close = row.close, let run = close.run {
                    iconButton(close.symbol ?? "xmark", label: "Close \(row.title ?? row.state)", help: close.help ?? "Close", action: run)
                }
            }
            .padding(.vertical, 10)
            .frame(height: PopupBlockLayout.top(row, open: open), alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { toggle?() }
            .pointingHand(toggle != nil)
            .overlay(alignment: .bottomTrailing) {
                if let agent, let run = agent.run {
                    Button(agent.short ?? agent.title, systemImage: agent.symbol ?? "play.fill", action: run).look(.tinted, small: true, tip: agent.help ?? agent.title)
                        .accessibilityLabel(agent.title).pointingHand().padding(.bottom, 8)
                }
            }
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    quoteBlock(row, lines: PopupBlockLayout.quoteLines(row), context: true)
                    Group {
                        if row.run?.phase == .waiting {
                            waitingRow(row, lines: 1) { rowOf(buttons) }
                        } else if let run = row.run {
                            HStack(spacing: 6) {
                                runLine(run, lines: run.phase == .failed ? 2 : 1)
                                Spacer(minLength: 4)
                            }
                        } else {
                            rowOf(buttons)
                        }
                    }
                    .frame(height: PopupBlockLayout.buttons(row), alignment: .top).padding(.top, 8)
                }
                .padding(.leading, PopupBlockLayout.indent)
                .frame(height: PopupBlockLayout.openHeight(row) - PopupBlockLayout.top(row, open: true), alignment: .top)
                .transition(.opacity)
            }
        }
        .background {  // each row its own card on the gradient, a gap between them
            let card = RoundedRectangle(cornerRadius: 13, style: .continuous)
            card.fill(theme.surface).overlay(card.strokeBorder(contrast == .increased ? theme.ink : theme.stroke))
                .padding(.horizontal, -7).padding(.vertical, 2)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.accessibilityLabel + (toggle == nil ? "" : open ? ", open" : ", closed"))
    }

    /// A group row's buttons, on one line or two.
    private func rowOf(_ buttons: [PopupAction]) -> some View {
        LookFlow(spacing: 6) { ForEach(Array(buttons.enumerated()), id: \.offset) { _, action in button(action, plain: false) } }
    }

    // MARK: Shared parts

    /// Capsule and Island: open while hovered or pinned; a message is always open, a summary never.
    var isOpen: Bool {
        switch content.behavior {
        case .alwaysOpen: true
        case .neverOpens: shape.collapsedHeight == nil
        case .collapsible: shape.collapsedHeight == nil || forceExpanded || hovering || pinned
        }
    }

    var pinnable: Bool { shape.collapsedHeight != nil && content.behavior == .collapsible }
    var openAnimation: Animation? { reduceMotion ? nil : .spring(duration: 0.3) }
    /// Symbol and word on the level's pill: the state never rests on colour. None when the sentence says the same words (a note).
    @ViewBuilder func statePill(withDetail: Bool) -> some View {
        if content.headline != content.state {
            PopupSourceTag.dot(12)
            LookPill(text: withDetail ? [content.state, content.stateDetail].compactMap { $0 }.joined(separator: " · ") : content.state,
                     symbol: content.symbol, level: content.level, strong: true)
        }
    }

    func whoText(_ who: String) -> some View {
        Text(verbatim: who).font(theme.smallFont).foregroundStyle(theme.secondaryInk).lineLimit(1).fixedSize()
    }

    /// The title (`titleLines`; 0: none, the Capsule has it in its top row), the repository and, with `branch`, the branch (or `subMeta`).
    /// `titleWidth`: what the title wraps in (default: a lone card's).
    func itemLines(_ c: PopupContent, titleFont: Font, titleLines: Int, branch: Bool = true, metaRoom: CGFloat = 0, titleWidth: CGFloat = 338) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if titleLines > 0, let title = c.title {
                Text(verbatim: title).font(titleFont).foregroundStyle(theme.ink).lineLimit(titleLines)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 1)
                    .tip(PopupBlockLayout.cut(title, shown: titleLines, width: titleWidth))
            }
            Group {
                if let meta = c.meta { (kindPrefix(c) + Text(verbatim: meta)).font(theme.metaFont).foregroundStyle(theme.secondaryInk).padding(.trailing, metaRoom) }
                if !branch {
                    EmptyView()
                } else if let branch = c.branch {
                    (Text(Image(systemName: "arrow.triangle.branch")) + Text(verbatim: " " + branch))
                        .font(theme.monoFont).foregroundStyle(theme.secondaryInk)
                        .popupTip(branch, floats: floats, pointer: false).accessibilityLabel("Branch \(branch)")
                } else if let sub = c.subMeta {
                    Text(verbatim: sub).font(theme.metaFont).foregroundStyle(theme.secondaryInk)
                }
            }
            .lineLimit(1).truncationMode(.middle)
        }
    }

    func quoteBlock(_ c: PopupContent, lines: Int, context: Bool) -> some View { PopupQuote(content: c, lines: lines, context: context) }

    func badgeView(_ badge: (text: String, symbol: String)) -> some View {
        HStack(spacing: 3) {
            Text(Image(systemName: badge.symbol)).accessibilityHidden(true)
            Text(verbatim: badge.text)
        }
        .font(theme.smallFont).foregroundStyle(theme.secondaryInk).lineLimit(1).fixedSize()
    }

    /// How the buttons take less room, in this order: no button is ever cut, the agent's least of all.
    enum Fit: CaseIterable {
        case all
        /// Without those the chevron's menu has too.
        case fewer
        /// And on as many lines as they need.
        case lines
    }

    /// The button row, then the account.
    @ViewBuilder func actionRow(includePrimary: Bool, plain: Bool, fit: Fit = .all) -> some View {
        if content.run?.phase == .waiting {
            waitingRow(content, lines: 2) { buttonRow(includePrimary: includePrimary, plain: plain, fit: fit) }
        } else if let run = content.run { runLine(run, lines: 3) } else { buttonRow(includePrimary: includePrimary, plain: plain, fit: fit) }
    }

    /// What a run on the item is doing, in place of its buttons: a spinner while it starts, the agent's symbol once it runs, a
    /// warning and the error when it didn't start.
    func runLine(_ run: RunLine, lines: Int) -> some View {
        HStack(spacing: 7) {
            switch run.phase {
            case .waiting, .starting: ProgressView().controlSize(.small).frame(width: 16, height: 16)
            case .running: Text(Image(systemName: "apple.terminal")).foregroundStyle(theme.hue(.good))
            case .failed: Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(theme.hue(.bad))
            }
            Text(verbatim: run.text).foregroundStyle(run.phase == .failed ? theme.ink : theme.secondaryInk).lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(theme.rowTitleFont)
        .frame(minHeight: 26, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder func buttonRow(includePrimary: Bool, plain: Bool, fit: Fit) -> some View {
        let actions = ((includePrimary ? [content.primary].compactMap { $0 } : []) + content.actions).filter { fit == .all || !$0.inMenu }
        let buttons = ForEach(Array(actions.enumerated()), id: \.offset) { _, action in button(action, plain: plain) }
        if fit == .lines {
            LookFlow(spacing: 6) {
                buttons
                if let badge = content.badge { badgeView(badge).frame(height: 26) }
            }
        } else {
            HStack(spacing: 6) {
                // At their full width: beside a spacer a stack offers each only its share, and cut "Snooze" with room to spare.
                HStack(spacing: 6) { buttons }.fixedSize()
                if let badge = content.badge {
                    Spacer(minLength: 4)
                    badgeView(badge)
                }
            }
        }
    }

    /// `short`: with its short word (a closed pop-up).
    @ViewBuilder func button(_ action: PopupAction, plain: Bool, short: Bool = false) -> some View {
        let title = short ? action.short ?? action.title : action.title
        if action.run != nil || action.menu != nil {
            PopupMenuButton(action: action, floats: floats) {
                switch (action.display, action.symbol) {
                case (.icon, let symbol?): Text(Image(systemName: symbol)).fixedSize()  // never squeezed away by long titles
                case (.titleAndIcon, let symbol?): HStack(spacing: 5) { Text(Image(systemName: symbol)); Text(verbatim: title).lineLimit(1) }
                default: Text(verbatim: title).lineLimit(1)
                }
                if action.menu != nil { Text(Image(systemName: "chevron.down")).font(.system(size: 8, weight: .bold)).fixedSize() }
            }
            .buttonStyle(PopupButtonStyle(theme: theme, prominent: action.prominent, plain: plain, padding: action.padding))
            .popupTip(action.help ?? action.title, floats: floats)
            .accessibilityLabel(action.title)
            .accessibilityHint(action.help ?? "")
            .layoutPriority(action.priority)
        } else {
            Text(verbatim: action.title).font(theme.buttonFont).foregroundStyle(theme.secondaryInk).fixedSize().frame(height: 26)
                .popupTip(action.help ?? action.title, floats: floats, pointer: false)
                .accessibilityLabel(action.help ?? action.title)
        }
    }

    func iconButton(_ symbol: String, label: String, help: String, action: @escaping () -> Void) -> some View {
        Button {
            floats.tip(nil, .zero)  // the row may move: its tooltip goes now
            action()
        } label: {
            Text(Image(systemName: symbol)).font(theme.iconFont).frame(width: 22, height: 22).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(theme.secondaryInk)
        .popupTip(help, floats: floats)
        .accessibilityLabel(label)
        .accessibilityHint(help)
    }

    var closeButton: some View { iconButton("xmark", label: "Close", help: "Close", action: onDismiss) }

    var pinButton: some View {
        iconButton(pinned ? "pin.fill" : "pin", label: pinned ? "Collapse" : "Keep Open",
                   help: pinned ? "Let it collapse when the pointer leaves" : "Keep it open", action: onPin)
    }

}

/// A pop-up's card: the gradient or the plain surface, a soft edge (2 pt of ink under Increase Contrast), its shadow, and the
/// hover and click area.
struct PopupCardChrome: ViewModifier {
    let shape: RoundedRectangle
    let gradient: Bool
    @Binding var hovering: Bool
    @Binding var generation: Int
    let onTap: (() -> Void)?
    @Environment(\.popupTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        content
            .background(shape.fill(LinearGradient(colors: gradient ? [theme.heroTop, theme.heroBottom] : [theme.surface, theme.surface],
                                                  startPoint: .top, endPoint: .bottom)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(contrast == .increased ? theme.ink : theme.stroke, lineWidth: contrast == .increased ? 2 : theme.strokeWidth))
            .shadow(color: theme.shadow, radius: 12, y: 6)
            .modifier(HoverOpen(hovering: $hovering, generation: $generation, shape: shape, onTap: onTap))
    }
}

/// A group block's rows: one opened by a click at a time (an accordion), or all open (`always`). An urgent row starts open
/// and stays open until its own click closes it.
@MainActor @Observable final class PopupBlockState {
    var expanded: String?
    /// Urgent rows a click closed.
    var closed: Set<String> = []
    var always = false
    /// The card's height the screen leaves (visible frame minus margins and the shadow inset); rows that don't fit fold into "+N more".
    var room: CGFloat = .greatestFiniteMagnitude

    init(always: Bool = false) { self.always = always }

    func isOpen(_ row: PopupContent) -> Bool { always || expanded == row.id || (row.urgent && !closed.contains(row.id)) }

    /// A click on a row: a closed one opens and the row a click opened before closes; an open one closes.
    func toggle(_ row: PopupContent) {
        if isOpen(row) {
            if expanded == row.id { expanded = nil }
            if row.urgent { closed.insert(row.id) }
        } else {
            expanded = row.id
            closed.remove(row.id)
        }
    }

    func rowHeight(_ row: PopupContent) -> CGFloat { isOpen(row) ? PopupBlockLayout.openHeight(row) : PopupBlockLayout.top(row, open: false) }
    func shown(_ rows: [PopupContent]) -> Int { PopupBlockLayout.shown(rows.map(rowHeight), room: room) }
    func height(_ rows: [PopupContent]) -> CGFloat { PopupBlockLayout.height(rows.map(rowHeight), shown: shown(rows)) }
}

/// The group block's geometry, pure: header, rows (each its own card), footer ("+N more", the button). A row's
/// open height follows its text: the title's lines and the quote's (measured at the card's width, as SwiftUI wraps them).
enum PopupBlockLayout {
    static let maxRows = 5
    static let header: CGFloat = 36
    /// A closed row: state line, title, repository.
    static let row: CGFloat = 72
    /// The branch (or the issue's own line), open rows only.
    static let branchLine: CGFloat = 16
    static let titleLine: CGFloat = 17
    /// The quiet pills (checks, approvals) and their gap, open rows only.
    static let checksLine: CGFloat = 25
    static let line: CGFloat = 15
    static let maxQuoteLines = 5
    static let footer: CGFloat = 44
    /// The card's width (the app's panel width); the title and the quote wrap inside it.
    static var width: CGFloat = 420
    /// Five open rows with every part at its most: the block's panel never needs more.
    static var maxHeight: CGFloat {
        height(Array(repeating: row + branchLine + titleLine + 18 + CGFloat(maxQuoteLines) * line + 2 * quotePadding.height + 18 + 19 + checksLine + 44, count: maxRows), shown: maxRows)
    }

    /// Left of a row's text: its circle and the gap.
    static let indent: CGFloat = 38
    /// Around the quote in its panel.
    static let quotePadding = NSSize(width: 9, height: 6)

    static func rounded(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
        let font = NSFont.systemFont(ofSize: size, weight: weight)
        return font.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? font
    }

    /// An open row's title takes up to two lines.
    static func titleLines(_ row: PopupContent) -> Int {
        lines(row.title, font: rounded(13, .semibold), width: titleWidth, max: 2)
    }
    /// Beside the chevron and the ✕, with the gaps around them.
    static var titleWidth: CGFloat { textWidth - 10 - 4 - 10 - 22 - 10 - 22 }

    /// The title when `shown` lines of `width` cut it: its tooltip.
    static func cut(_ title: String, shown: Int, width: CGFloat, font: NSFont = rounded(13, .semibold)) -> String? { lines(title, font: font, width: width, max: 9) > shown ? title : nil }
    static func quoteLines(_ row: PopupContent) -> Int {
        lines(row.detail, font: rounded(12, .medium), width: width - 25 - indent - 2 * quotePadding.width, max: maxQuoteLines)
    }

    /// The row's top part: closed, or open with the title's second line and the branch. A message has only its state line.
    static func top(_ r: PopupContent, open: Bool) -> CGFloat {
        r.title == nil && r.meta == nil ? message : row + (open ? CGFloat(titleLines(r) - 1) * titleLine + (r.branch ?? r.subMeta == nil ? 0 : branchLine) : 0)
    }
    static let message: CGFloat = 40

    /// Open: the top, who said it where, the quote, "+N more" and the buttons.
    static func openHeight(_ r: PopupContent) -> CGFloat {
        let quote = quoteLines(r)
        return top(r, open: true) + (r.context == nil ? 0 : 18) + (quote == 0 ? 0 : CGFloat(quote) * line + 2 * quotePadding.height) + (r.next == nil ? 0 : 18) + (r.others.isEmpty ? 0 : 19)
            + (r.checks.isEmpty ? 0 : checksLine) + 8 + buttons(r) + 10
    }

    /// The buttons' row, or the run line in its place (a failure's reason takes two lines).
    static func buttons(_ r: PopupContent) -> CGFloat {
        if r.run?.phase == .failed { return 40 }
        if let run = r.run, run.phase != .waiting { return 26 }
        return (r.run == nil ? 26 : 58) + (width(rowButtons(r)) > textWidth ? 32 : 0)  // a waiting run's line is above them
    }

    /// Beside a row's circle.
    static var textWidth: CGFloat { width - 25 - indent }

    /// A row's buttons in order: the main one (Resume Session, Handle with Agent) first, filled when it is an agent's, the rest as icons;
    /// where they don't fit one line, without those the chevron's menu has too.
    static func rowButtons(_ row: PopupContent) -> [PopupAction] {
        let all = [row.primary].compactMap { $0 } + row.actions
        let main = all.firstIndex { $0.prominent } ?? (row.primary == nil ? nil : 0)
        let ordered = (main.map { [all[$0]] } ?? []) + all.enumerated().filter { $0.offset != main }.map(\.element)
        let buttons = ordered.enumerated().map { i, action in
            var a = action
            a.prominent = i == 0 && a.short != nil
            if i > 0 || main == nil, a.symbol != nil { (a.display, a.padding) = (.icon, 7) }
            return a
        }
        return width(buttons) > textWidth ? buttons.filter { !$0.inMenu } : buttons
    }

    /// At least what the buttons take on one line (a symbol counts as the widest one).
    static func width(_ buttons: [PopupAction]) -> CGFloat {
        buttons.reduce(CGFloat(buttons.count - 1) * 6) { sum, a in
            let words = a.display == .icon && a.symbol != nil ? 0 : (a.title as NSString).size(withAttributes: [.font: rounded(12, .bold)]).width
            let symbol: CGFloat = a.symbol == nil || a.display == .title ? 0 : 18
            return sum + 2 * a.padding + words.rounded(.up) + symbol + (words > 0 && symbol > 0 ? 5 : 0) + (a.menu == nil ? 0 : 13)
        }
    }

    /// Lines `text` wraps to at `width` (at least 1, at most `max`); 0 for no text.
    static func lines(_ text: String?, font: NSFont, width: CGFloat, max: Int) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        let height = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin], attributes: [.font: font]).height
        return min(max, Swift.max(1, Int((height / NSLayoutManager().defaultLineHeight(for: font)).rounded())))
    }

    /// Rows shown (each at its height): at most `maxRows`, and only as many as fit `room` (at least one).
    static func shown(_ heights: [CGFloat], room: CGFloat) -> Int {
        var count = min(heights.count, maxRows)
        while count > 1, height(heights, shown: count) > room { count -= 1 }
        return count
    }

    static func height(_ heights: [CGFloat], shown: Int) -> CGFloat { header + heights.prefix(shown).reduce(0, +) + footer }
}

/// The pop-up's buttons. Custom on purpose: the panel is never key, so system `.borderedProminent` buttons would draw in their
/// grey inactive look. `prominent` fills with the primary blue (one per pop-up); the rest have a soft fill (an edge only under
/// Increase Contrast). `plain` (Hairline): flat until hovered.
struct PopupButtonStyle: ButtonStyle {
    let theme: PopupTheme
    var prominent = false
    var plain = false
    var padding: CGFloat = 10

    func makeBody(configuration: Configuration) -> some View {
        PopupButtonBody(cfg: configuration, style: self)
    }

    private struct PopupButtonBody: View {
        let cfg: Configuration
        let style: PopupButtonStyle
        @State private var hover = false
        @Environment(\.colorSchemeContrast) private var contrast

        var body: some View {
            let theme = style.theme
            cfg.label
                .font(theme.buttonFont)
                .padding(.horizontal, style.padding)
                .frame(height: 26)
                .foregroundStyle(style.prominent ? theme.onPrimary : theme.ink)
                .background(Capsule().fill(style.prominent ? theme.primary : hover ? theme.stroke : style.plain ? .clear : theme.soft))
                .overlay(Capsule().strokeBorder(contrast == .increased && !style.prominent ? theme.ink : .clear, lineWidth: 1.5))
                .opacity(style.prominent && hover ? 0.92 : 1)  // never brighten the fill: the text would lose contrast
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .contentShape(Capsule())
                .onHover { hover = $0 }
        }
    }
}

/// Hover opens a compact pop-up; it ends 0.3 s after the pointer leaves, so a pass across the edge doesn't flicker it. The hit
/// area is the card's shape, not the transparent inset around it.
struct HoverOpen<S: Shape>: ViewModifier {
    @Binding var hovering: Bool
    @Binding var generation: Int
    let shape: S
    let onTap: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .contentShape(shape)
            .onTapGesture { onTap?() }
            .onHover { inside in
                generation += 1
                if inside {
                    hovering = true
                } else {
                    let mine = generation
                    Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(300))
                        if generation == mine { hovering = false }
                    }
                }
            }
    }
}
