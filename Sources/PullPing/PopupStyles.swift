import AppKit
import SwiftUI

// Pop-up kit, part 2 of 3: shapes (part 3, PopupFloats.swift: tooltips, the hover card and menus). App-neutral: it knows `PopupContent`, `PopupTheme` and the app's style enum under the name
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
    /// The panel's other updates, newest first ("CI passed", "riley pushed 4e1d0aa"): "+2 more: …", the hover card's "Also: …".
    var others: [String] = []
    /// The hover card's extra lines: the author ("you", a login) and its chips ("6 min ago", "CI ✓ 9/9", "1 approval").
    var author: String?
    var chips: [String] = []
    /// Trailing label, e.g. the account.
    var badge: (text: String, symbol: String)?
    /// The main action: the Capsule keeps it in its top row, so it never moves when the pill opens.
    var primary: PopupAction?
    var actions: [PopupAction] = []
    /// A run started or failed: this line replaces the buttons (`actionRow`, a group row's buttons).
    var run: RunLine?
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
        [state, stateDetail, who, title, meta, branch ?? subMeta, next.map { "Next: " + $0 }].compactMap { $0 }.joined(separator: ", ")
    }
}

/// Geometry: the open card's most (the panel's fixed frame; the card sizes to its content inside it, top-aligned), the
/// collapsed card's height (nil: never collapses) and the transparent inset every shape keeps around itself for its shadow
/// (sides and bottom). Widths come from the app.
extension PopupShape {
    var expandedHeight: CGFloat {
        switch self {
        case .hairline: 270
        case .capsule: 250
        case .island: 270
        case .digest: PopupBlockLayout.maxHeight
        }
    }

    /// The Capsule's state line, repository and branch; the Hairline, Island and group block never collapse (the Island is
    /// drawn open since 0.11.0: it is the default for every case and says what happened at once).
    var collapsedHeight: CGFloat? { self == .capsule ? 82 : nil }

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
    @Environment(\.self) var environment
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

    // MARK: Hairline

    var hairlineCard: some View {
        let shapeView = RoundedRectangle(cornerRadius: theme.cardRadius, style: .continuous)
        return richCard(open: true, plain: true)
            .padding(.leading, 16).padding(.trailing, 10).padding(.top, 10).padding(.bottom, 12)
            .frame(width: width, alignment: .topLeading)
            .background(surface(shapeView))
            .clipShape(shapeView)
            .shadow(color: theme.shadow, radius: 12, y: 6)
            .modifier(HoverOpen(hovering: $hovering, generation: $hoverGeneration, shape: shapeView, onTap: onTap))
            .hoverCard(content, floats: floats)
    }

    // MARK: Capsule

    var capsuleCard: some View {
        let open = isOpen
        let shapeView = RoundedRectangle(cornerRadius: theme.capsuleRadius, style: .continuous)
        return VStack(alignment: .leading, spacing: 0) {
            // The top row stays put when the pill opens: the primary action never moves under the pointer.
            HStack(spacing: 8) {
                PopupSourceTag()
                PopupSourceTag.divider(22)
                stateLabel(withDetail: false).fixedSize(horizontal: content.title == nil, vertical: false)
                    .layoutPriority(content.title == nil ? 1 : 0)
                if let title = content.title {
                    Text(verbatim: title).font(theme.rowTitleFont).foregroundStyle(tint(theme.ink)).lineLimit(1)
                        .frame(minWidth: 90, maxWidth: .infinity, alignment: .leading)
                } else {
                    Spacer(minLength: 4)
                }
                if let primary = content.primary { button(primary, plain: false) }
                if pinnable { pinButton }
                closeButton
            }
            .frame(height: 44)
            .accessibilityElement(children: .contain)
            VStack(alignment: .leading, spacing: 0) {
                itemLines(content, titleFont: theme.rowTitleFont, titleLines: 0)
                if open {
                    quoteBlock(content, lines: min(content.detailLines, 2)).padding(.top, 6)
                    actionRow(includePrimary: false, plain: false, badge: true).padding(.top, 10)
                }
            }
            .padding(.top, -4).padding(.bottom, 12)
        }
        .padding(.leading, 16).padding(.trailing, 10)
        .frame(width: width, height: open ? nil : shape.collapsedHeight, alignment: .topLeading)
        .background(surface(shapeView))
        .clipShape(shapeView)
        .shadow(color: theme.shadow, radius: 12, y: 6)
        .modifier(HoverOpen(hovering: $hovering, generation: $hoverGeneration, shape: shapeView, onTap: onTap))
        .hoverCard(content, floats: floats)
        .animation(openAnimation, value: open)
    }

    // MARK: Island

    var islandCard: some View {
        let open = isOpen
        let shapeView = RoundedRectangle(cornerRadius: open ? theme.islandOpenRadius : theme.islandRadius, style: .continuous)
        return richCard(open: open, plain: false)
            .padding(.leading, 16).padding(.trailing, 10).padding(.top, 10).padding(.bottom, 12)
            .frame(width: width, height: open ? nil : shape.collapsedHeight, alignment: .topLeading)
            .background(shapeView.fill(tint(theme.islandFill)))
            .clipShape(shapeView)
            .overlay { if contrast == .increased { shapeView.strokeBorder(tint(theme.ink), lineWidth: 2) } }
            .shadow(color: theme.islandShadow, radius: 12, y: 6)
            // Always dark, set in the view (not the window's appearance) so offscreen renders and Guide pictures match.
            .environment(\.colorScheme, .dark)
            .modifier(HoverOpen(hovering: $hovering, generation: $hoverGeneration, shape: shapeView, onTap: onTap))
            .hoverCard(content, floats: floats)
            .animation(openAnimation, value: open)
    }

    /// Hairline and Island: the state line (state, who · age, pin, ✕), the title, repository and branch; open, the quote and
    /// the buttons. Collapsed, the title takes one line.
    func richCard(open: Bool, plain: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                PopupSourceTag()
                PopupSourceTag.dot(plain ? 12 : 13)
                stateLabel(withDetail: true).layoutPriority(1)
                Spacer(minLength: 6)
                if let who = content.who { whoText(who) }
                if pinnable { pinButton }
                closeButton
            }
            .frame(height: 20)
            itemLines(content, titleFont: theme.titleFont, titleLines: open ? 2 : 1).padding(.top, 4)
            if open {
                quoteBlock(content, lines: content.detailLines).padding(.top, 7)
                actionRow(includePrimary: true, plain: plain, badge: true).padding(.top, 10).padding(.leading, plain && content.run == nil ? -8 : 0)
            }
        }
    }

    // MARK: Digest

    var blockState: PopupBlockState { block ?? ownBlock }

    /// The group block, always dark like the Island: a header, a row per item divided by hairlines, then "+N more" and the one
    /// filled button. Its top stays put; a click that opens or closes a row only grows or shrinks it downward. Hover never
    /// changes its size.
    var digestCard: some View {
        let shapeView = RoundedRectangle(cornerRadius: theme.islandOpenRadius, style: .continuous)
        let state = blockState
        let rows = content.rows.isEmpty ? [content] : content.rows
        let shown = state.shown(rows)
        let more = rows.count - shown
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 7) {
                PopupSourceTag()
                PopupSourceTag.dot(13)
                Text(Image(systemName: content.symbol)).foregroundStyle(signal).accessibilityHidden(true)
                Text(verbatim: content.state).font(theme.rowTitleFont).foregroundStyle(tint(theme.ink))
                if let detail = content.stateDetail { Text(verbatim: "· " + detail).foregroundStyle(tint(theme.secondaryInk)) }
                Spacer(minLength: 4)
                button(PopupAction(title: "Dismiss All", help: "Dismiss every update", run: { Self.dismissAll(rows); onDismiss() }), plain: false)
            }
            .font(theme.metaFont).lineLimit(1)
            .frame(height: PopupBlockLayout.header)
            .accessibilityElement(children: .contain)
            .accessibilityLabel([content.state, content.stateDetail].compactMap { $0 }.joined(separator: ", "))
            .accessibilityAddTraits(.isHeader)
            ForEach(rows.prefix(shown), id: \.id) { row in
                hairline
                digestRow(row, open: state.isOpen(row), toggle: state.always ? nil : { state.toggle(row) })
            }
            hairline
            HStack(spacing: 8) {
                if more > 0 { Text(verbatim: "+\(more) more").font(theme.metaFont).foregroundStyle(tint(theme.secondaryInk)).lineLimit(1) }
                Spacer(minLength: 4)
                if let primary = content.primary { button(primary, plain: false) }
            }
            .frame(height: PopupBlockLayout.footer - PopupBlockLayout.divider)
        }
        .padding(.leading, 15).padding(.trailing, 10)
        .frame(width: width, height: state.height(rows), alignment: .topLeading)
        .background(shapeView.fill(tint(theme.islandFill)))
        .clipShape(shapeView)
        .overlay { if contrast == .increased { shapeView.strokeBorder(tint(theme.ink), lineWidth: 2) } }
        .shadow(color: theme.islandShadow, radius: 12, y: 6)
        .environment(\.colorScheme, .dark)
        .modifier(HoverOpen(hovering: $hovering, generation: $hoverGeneration, shape: shapeView, onTap: onTap))
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.expanded)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: state.closed)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(content.state)
    }

    /// "Dismiss All": every row's ✕ (the hidden "+N more" rows too); a row without one is left alone. The last row's closes the pop-up.
    static func dismissAll(_ rows: [PopupContent]) {
        for row in rows { row.close?.run?() }
    }

    var hairline: some View {
        Rectangle().fill(tint(contrast == .increased ? theme.ink : theme.stroke)).frame(height: PopupBlockLayout.divider).accessibilityHidden(true)
    }

    /// One block row. Its top never moves: symbol, state and who · age, the title, repository and branch, and the chevron.
    /// Open, the title takes two lines and the row adds who said it where, the quote (≤ 5 lines), "+N more" and every button,
    /// the main one (Resume Session, Handle with Agent) first and unfilled (the footer holds the card's one filled button).
    /// `toggle` nil: Always expanded, no chevron. A click on the row's top runs `toggle`; hovering it shows its detail card.
    func digestRow(_ row: PopupContent, open: Bool, toggle: (() -> Void)?) -> some View {
        let hue = tint(theme.hue(row.level))
        let all = [row.primary].compactMap { $0 } + row.actions
        let mainIndex = all.firstIndex { $0.prominent } ?? (row.primary == nil ? nil : 0)
        let ordered = (mainIndex.map { [all[$0]] } ?? []) + all.enumerated().filter { $0.offset != mainIndex }.map(\.element)
        let buttons = ordered.enumerated().map { i, action in
            var a = action
            a.prominent = false
            if i > 0 || mainIndex == nil, a.symbol != nil { (a.display, a.padding) = (.icon, 7) }
            return a
        }
        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 8) {
                Text(Image(systemName: row.symbol)).font(theme.rowTitleFont).foregroundStyle(hue).frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(verbatim: [row.state, row.stateDetail].compactMap { $0 }.joined(separator: " · ")).font(theme.stateFont)
                            .foregroundStyle(hue).layoutPriority(1)
                        if let who = row.who { whoText(who) }
                    }
                    .lineLimit(1)
                    .frame(height: 18)
                    itemLines(row, titleFont: theme.rowTitleFont, titleLines: open ? PopupBlockLayout.titleLines(row) : 1)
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
                    iconButton(close.symbol ?? "xmark", label: "Dismiss \(row.title ?? row.state)", help: close.help ?? "Dismiss", action: run)
                }
            }
            .padding(.vertical, 7)
            .frame(height: PopupBlockLayout.top(row, open: open) - PopupBlockLayout.divider, alignment: .top)
            .contentShape(Rectangle())
            .onTapGesture { toggle?() }
            .pointingHand(toggle != nil)
            if open {
                VStack(alignment: .leading, spacing: 0) {
                    quoteBlock(row, lines: PopupBlockLayout.quoteLines(row))
                    Group {
                        if let run = row.run {
                            HStack(spacing: 6) {
                                runLine(run, lines: run.phase == .failed ? 2 : 1)
                                Spacer(minLength: 4)
                            }
                        } else {
                            HStack(spacing: 6) {
                                ForEach(Array(buttons.enumerated()), id: \.offset) { _, action in button(action, plain: false) }
                            }
                        }
                    }
                    .frame(height: PopupBlockLayout.buttons(row)).padding(.top, 8)
                }
                .padding(.leading, 26)
                .frame(height: PopupBlockLayout.openHeight(row) - PopupBlockLayout.top(row, open: true), alignment: .top)
                .transition(.opacity)
            }
        }
        .hoverCard(row, floats: floats)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.accessibilityLabel + (toggle == nil ? "" : open ? ", open" : ", closed"))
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
    /// The Island and the group block are always dark.
    var isDark: Bool { shape == .island || shape == .digest }

    /// A token as this shape draws it: the Island and the group block resolve dynamic colours as dark (they follow the window,
    /// not the view).
    func tint(_ color: Color) -> Color {
        guard isDark else { return color }
        var dark = environment
        dark.colorScheme = .dark
        return Color(color.resolve(in: dark))
    }

    var signal: Color { tint(theme.hue(content.level)) }

    /// Symbol and word in the level hue: the state never rests on colour.
    func stateLabel(withDetail: Bool) -> some View {
        HStack(spacing: 5) {
            Text(Image(systemName: content.symbol)).accessibilityHidden(true)
            Text(verbatim: withDetail ? [content.state, content.stateDetail].compactMap { $0 }.joined(separator: " · ") : content.state)
        }
        .font(theme.stateFont)
        .foregroundStyle(signal)
        .lineLimit(1)
    }

    func whoText(_ who: String) -> some View {
        Text(verbatim: who).font(theme.smallFont).foregroundStyle(tint(theme.secondaryInk)).lineLimit(1).fixedSize()
    }

    /// The title (`titleLines`; 0: none, the Capsule has it in its top row), the repository and the branch (or `subMeta`).
    func itemLines(_ c: PopupContent, titleFont: Font, titleLines: Int) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            if titleLines > 0, let title = c.title {
                Text(verbatim: title).font(titleFont).foregroundStyle(tint(theme.ink)).lineLimit(titleLines)
                    .fixedSize(horizontal: false, vertical: true).padding(.bottom, 1)
            }
            Group {
                if let meta = c.meta { Text(verbatim: meta).font(theme.metaFont).foregroundStyle(tint(theme.secondaryInk)) }
                if let branch = c.branch {
                    (Text(Image(systemName: "arrow.triangle.branch")) + Text(verbatim: " " + branch))
                        .font(theme.monoFont).foregroundStyle(tint(theme.merged))
                        .accessibilityLabel("Branch \(branch)")
                } else if let sub = c.subMeta {
                    Text(verbatim: sub).font(theme.metaFont).foregroundStyle(tint(theme.secondaryInk))
                }
            }
            .lineLimit(1).truncationMode(.middle)
        }
    }

    func quoteBlock(_ c: PopupContent, lines: Int) -> some View { PopupQuote(content: c, lines: lines, tint: tint) }

    func badgeView(_ badge: (text: String, symbol: String)) -> some View {
        HStack(spacing: 3) {
            Text(Image(systemName: badge.symbol)).accessibilityHidden(true)
            Text(verbatim: badge.text)
        }
        .font(theme.smallFont).foregroundStyle(tint(theme.secondaryInk)).lineLimit(1).fixedSize()
    }

    /// The button row; `badge`: the trailing label after a spacer.
    @ViewBuilder func actionRow(includePrimary: Bool, plain: Bool, badge: Bool) -> some View {
        if let run = content.run { runLine(run, lines: 3) } else { buttonRow(includePrimary: includePrimary, plain: plain, badge: badge) }
    }

    /// What a run on the item is doing, in place of its buttons: a spinner while it starts, the agent's symbol once it runs, a
    /// warning and the error when it didn't start.
    func runLine(_ run: RunLine, lines: Int) -> some View {
        HStack(spacing: 7) {
            switch run.phase {
            case .starting: ProgressView().controlSize(.small).frame(width: 16, height: 16)
            case .running: Text(Image(systemName: "apple.terminal")).foregroundStyle(tint(theme.hue(.good)))
            case .failed: Text(Image(systemName: "exclamationmark.triangle.fill")).foregroundStyle(tint(theme.hue(.bad)))
            }
            Text(verbatim: run.text).foregroundStyle(tint(run.phase == .failed ? theme.ink : theme.secondaryInk)).lineLimit(lines)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(theme.rowTitleFont)
        .frame(minHeight: 26, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    func buttonRow(includePrimary: Bool, plain: Bool, badge: Bool) -> some View {
        HStack(spacing: 6) {
            if includePrimary, let primary = content.primary { button(primary, plain: plain) }
            ForEach(Array(content.actions.enumerated()), id: \.offset) { _, action in button(action, plain: plain) }
            if badge, let value = content.badge {
                Spacer(minLength: 4)
                badgeView(value)
            }
        }
    }

    @ViewBuilder func button(_ action: PopupAction, plain: Bool) -> some View {
        if action.run != nil || action.menu != nil {
            PopupMenuButton(action: action, floats: floats) {
                switch (action.display, action.symbol) {
                case (.icon, let symbol?): Text(Image(systemName: symbol)).fixedSize()  // never squeezed away by long titles
                case (.titleAndIcon, let symbol?): HStack(spacing: 5) { Text(Image(systemName: symbol)); Text(verbatim: action.title).lineLimit(1) }
                default: Text(verbatim: action.title).lineLimit(1)
                }
                if action.menu != nil { Text(Image(systemName: "chevron.down")).font(.system(size: 8, weight: .bold)).fixedSize() }
            }
            .buttonStyle(PopupButtonStyle(theme: theme, signal: signal, ink: tint(theme.ink), onSignal: tint(theme.onSignal),
                                          prominent: action.prominent, plain: plain, padding: action.padding))
            .popupTip(action.help ?? action.title, floats: floats)
            .accessibilityLabel(action.title)
            .accessibilityHint(action.help ?? "")
            .layoutPriority(action.priority)
        } else {
            Text(verbatim: action.title).font(theme.buttonFont).foregroundStyle(tint(theme.secondaryInk)).fixedSize()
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
        .foregroundStyle(tint(theme.secondaryInk))
        .popupTip(help, floats: floats)
        .accessibilityLabel(label)
    }

    var closeButton: some View { iconButton("xmark", label: "Dismiss", help: "Close", action: onDismiss) }

    var pinButton: some View {
        iconButton(pinned ? "pin.fill" : "pin", label: pinned ? "Collapse" : "Keep Open",
                   help: pinned ? "Let it collapse when the pointer leaves" : "Keep it open", action: onPin)
    }

    /// Glass card with a neutral edge (never a level hue); opaque with a 2 pt `ink` edge under Increase Contrast. The system
    /// makes the material opaque under Reduce Transparency.
    func surface<S: InsettableShape>(_ shape: S) -> some View {
        ZStack {
            if contrast == .increased {
                shape.fill(theme.surfaceOpaque)
            } else {
                shape.fill(theme.material)
                shape.fill(theme.surfaceTint)
            }
        }
        .overlay(shape.strokeBorder(contrast == .increased ? theme.ink : theme.stroke, lineWidth: contrast == .increased ? 2 : theme.strokeWidth))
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

/// The group block's geometry, pure: header, rows (each with its hairline above), footer (hairline, "+N more", the button). A row's
/// open height follows its text: the title's lines and the quote's (measured at the card's width, as SwiftUI wraps them).
enum PopupBlockLayout {
    static let maxRows = 5
    static let header: CGFloat = 36
    static let divider: CGFloat = 1
    /// A closed row: state line, title, repository and branch.
    static let row: CGFloat = 82
    static let titleLine: CGFloat = 17
    static let line: CGFloat = 15
    static let maxQuoteLines = 5
    static let footer: CGFloat = 44
    /// The card's width (the app's panel width); the title and the quote wrap inside it.
    static var width: CGFloat = 420
    /// Five open rows with every part at its most: the block's panel never needs more.
    static var maxHeight: CGFloat {
        height(Array(repeating: row + titleLine + 18 + CGFloat(maxQuoteLines) * line + 18 + 19 + 44, count: maxRows), shown: maxRows)
    }

    /// An open row's title takes up to two lines.
    static func titleLines(_ row: PopupContent) -> Int {
        lines(row.title, font: .systemFont(ofSize: 13, weight: .semibold), width: width - 25 - 26 - 4 - 22 - 30, max: 2)  // 30: the row's ✕ and its gap
    }
    static func quoteLines(_ row: PopupContent) -> Int { lines(row.detail, font: .systemFont(ofSize: 12), width: width - 25 - 26 - 8, max: maxQuoteLines) }

    /// The row's top part: closed, or open with the title's second line. A message has only its state line.
    static func top(_ r: PopupContent, open: Bool) -> CGFloat {
        r.title == nil && r.meta == nil ? message : row + (open ? CGFloat(titleLines(r) - 1) * titleLine : 0)
    }
    static let message: CGFloat = 34

    /// Open: the top, who said it where, the quote, "+N more" and the buttons.
    static func openHeight(_ r: PopupContent) -> CGFloat {
        top(r, open: true) + (r.context == nil ? 0 : 18) + CGFloat(quoteLines(r)) * line + (r.next == nil ? 0 : 18) + (r.others.isEmpty ? 0 : 19)
            + 8 + buttons(r) + 10
    }

    /// The buttons' row, or the run line in its place (a failure's reason takes two lines).
    static func buttons(_ r: PopupContent) -> CGFloat { r.run?.phase == .failed ? 40 : 26 }

    /// Lines `text` wraps to at `width` (at least 1, at most `max`); 0 for no text.
    static func lines(_ text: String?, font: NSFont, width: CGFloat, max: Int) -> Int {
        guard let text, !text.isEmpty else { return 0 }
        let height = (text as NSString).boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude),
                                                     options: [.usesLineFragmentOrigin], attributes: [.font: font]).height
        return min(max, Swift.max(1, Int((height / NSLayoutManager().defaultLineHeight(for: font)).rounded())))
    }

    /// Rows shown (each at its height, hairline included): at most `maxRows`, and only as many as fit `room` (at least one).
    static func shown(_ heights: [CGFloat], room: CGFloat) -> Int {
        var count = min(heights.count, maxRows)
        while count > 1, height(heights, shown: count) > room { count -= 1 }
        return count
    }

    static func height(_ heights: [CGFloat], shown: Int) -> CGFloat { header + heights.prefix(shown).reduce(0, +) + footer }
}

/// The pop-up's buttons. Custom on purpose: the panel is never key, so system `.borderedProminent` buttons would draw in their
/// grey inactive look. `prominent` fills with the level hue (one per pop-up); the rest have a soft fill and no outline (an edge
/// only under Increase Contrast). `plain` (Hairline): flat until hovered.
struct PopupButtonStyle: ButtonStyle {
    let theme: PopupTheme
    let signal: Color
    let ink: Color
    let onSignal: Color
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
            let shape = RoundedRectangle(cornerRadius: style.theme.buttonRadius, style: .continuous)
            let rest = style.plain ? 0 : style.theme.buttonFill
            let fill = hover ? rest + (style.theme.buttonHoverFill - style.theme.buttonFill) : rest
            cfg.label
                .font(style.theme.buttonFont)
                .padding(.horizontal, style.padding)
                .padding(.vertical, 4)
                .foregroundStyle(style.prominent ? style.onSignal : style.ink)
                .background(shape.fill(style.prominent ? style.signal : style.ink.opacity(fill)))
                .overlay(shape.strokeBorder(contrast == .increased && !style.prominent ? style.ink : .clear, lineWidth: 1.5))
                .opacity(style.prominent && hover ? 0.92 : 1)  // never brighten the fill: the text would lose contrast
                .scaleEffect(cfg.isPressed ? 0.97 : 1)
                .contentShape(shape)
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
