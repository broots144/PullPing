import AppKit
import SwiftUI

// Pop-up kit, part 3 of 3: what floats beside a pop-up. The panel is never key, so neither `.help` tooltips nor a SwiftUI `Menu`
// work in it; the pop-up draws its own, in the Island look (black, white text, round, always dark), each in a child panel that
// never takes the keyboard: a tooltip under a button (0.5 s), a detail card left of the pop-up (0.4 s on a card or a group
// row) and a button's menu (Snooze ⌄). App-neutral: views report hover and frames through `popupFloats`; `PopupFloatPanels`
// shows them.

/// A row of a pop-up button's menu: a header, a divider, or an item that runs.
struct PopupMenuItem {
    var title = ""
    var header = false
    var divider = false
    var run: (() -> Void)?
}

/// Where a pop-up's views report what floats beside it. Frames are the view's, in its window (SwiftUI `.global`). Renders and
/// pictures leave the no-op default.
struct PopupFloats {
    /// A tooltip for a button (nil: hide).
    var tip: @MainActor (String?, CGRect) -> Void = { _, _ in }
    /// The pointer is on a card or a group row (nil: it left).
    var card: @MainActor (PopupContent?, CGRect) -> Void = { _, _ in }
    /// A button's menu opens below it.
    var menu: @MainActor ([PopupMenuItem], CGRect) -> Void = { _, _ in }
}

private struct PopupFloatsKey: EnvironmentKey {
    static let defaultValue = PopupFloats()
}

extension EnvironmentValues {
    var popupFloats: PopupFloats {
        get { self[PopupFloatsKey.self] }
        set { self[PopupFloatsKey.self] = newValue }
    }
}

extension View {
    /// The pointing hand while the pointer is on it (macOS 14 has no `.pointerStyle`).
    func pointingHand(_ on: Bool = true) -> some View { modifier(PointingHand(on: on)) }
    /// A tooltip under it after 0.5 s, and the pointing hand (`pointer`).
    func popupTip(_ text: String, floats: PopupFloats, pointer: Bool = true) -> some View {
        modifier(PopupTip(text: text, floats: floats)).pointingHand(pointer)
    }
    /// The detail card left of the pop-up while the pointer is on it.
    func hoverCard(_ content: PopupContent, floats: PopupFloats) -> some View { modifier(HoverCard(content: content, floats: floats)) }
}

/// Keeps `frame` at the view's frame in its window.
private struct FrameReader: View {
    @Binding var frame: CGRect
    var body: some View {
        GeometryReader { g in
            Color.clear.onAppear { frame = g.frame(in: .global) }.onChange(of: g.frame(in: .global)) { _, new in frame = new }
        }
    }
}

private struct PointingHand: ViewModifier {
    let on: Bool
    @State private var pushed = false

    func body(content: Content) -> some View {
        content
            .onHover { inside in
                guard on, inside != pushed else { return }
                inside ? NSCursor.pointingHand.push() : NSCursor.pop()
                pushed = inside
            }
            // A view removed under the pointer never hears it leave.
            .onDisappear { if pushed { NSCursor.pop(); pushed = false } }
    }
}

private struct PopupTip: ViewModifier {
    let text: String
    let floats: PopupFloats
    @State private var frame = CGRect.zero
    @State private var wait: Task<Void, Never>?

    func body(content: Content) -> some View {
        content
            .background(FrameReader(frame: $frame))
            .onHover { inside in
                wait?.cancel()
                guard inside else { return floats.tip(nil, frame) }
                wait = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(500))
                    if !Task.isCancelled { floats.tip(text, frame) }
                }
            }
            .onDisappear { wait?.cancel() }
    }
}

private struct HoverCard: ViewModifier {
    let content: PopupContent
    let floats: PopupFloats
    @State private var frame = CGRect.zero

    func body(content view: Content) -> some View {
        view.background(FrameReader(frame: $frame)).onHover { inside in floats.card(inside ? content : nil, frame) }
    }
}

/// A pop-up button: runs its action, or opens its menu below itself.
struct PopupMenuButton<Label: View>: View {
    let action: PopupAction
    let floats: PopupFloats
    @ViewBuilder let label: () -> Label
    @State private var frame = CGRect.zero

    var body: some View {
        Button {
            floats.tip(nil, frame)
            if let menu = action.menu { floats.menu(menu, frame) } else { action.run?() }
        } label: {
            HStack(spacing: 4) { label() }
        }
        .background(FrameReader(frame: $frame))
    }
}

/// Who said it where, the quote (a bar in the level hue, the user's @login in the needs-you hue) and the other updates
/// ("+2 more: …", or the card's "Also: …").
struct PopupQuote: View {
    let content: PopupContent
    let lines: Int
    var also = false
    let tint: (Color) -> Color
    @Environment(\.popupTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            if let context = content.context {
                Text(verbatim: context + ":").font(theme.metaFont).foregroundStyle(tint(theme.ink)).lineLimit(also ? 2 : 1).truncationMode(.middle)
            }
            if let detail = content.detail, !detail.isEmpty, lines > 0 {
                Text(highlighted(detail)).font(theme.metaFont).foregroundStyle(tint(theme.secondaryInk)).lineLimit(lines)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 8)
                    .overlay(alignment: .leading) { Rectangle().fill(tint(theme.hue(content.level))).frame(width: 2).accessibilityHidden(true) }
            }
            if let next = content.next {
                (Text("Next: ").fontWeight(.semibold) + Text(verbatim: next)).font(theme.metaFont).foregroundStyle(tint(theme.ink))
                    .lineLimit(also ? 2 : 1).padding(.top, 1)
            }
            if !content.others.isEmpty {
                Text(verbatim: (also ? "Also: " : "+\(content.others.count) more: ") + content.others.joined(separator: " · "))
                    .font(theme.smallFont).foregroundStyle(tint(theme.secondaryInk)).lineLimit(also ? 2 : 1).padding(.top, 2)
            }
        }
    }

    /// The text with every `highlight` (case-insensitive) bold in the needs-you hue.
    func highlighted(_ text: String) -> AttributedString {
        var out = AttributedString(text)
        guard let mark = content.highlight, !mark.isEmpty else { return out }
        var from = out.startIndex
        while let range = out[from...].range(of: mark, options: .caseInsensitive) {
            out[range].foregroundColor = tint(theme.needsYou)
            out[range].font = theme.stateFont
            from = range.upperBound
        }
        return out
    }
}

/// Resolves theme colours as dark: the floating parts are always dark.
private struct DarkTint {
    let environment: EnvironmentValues
    func callAsFunction(_ color: Color) -> Color {
        var dark = environment
        dark.colorScheme = .dark
        return Color(color.resolve(in: dark))
    }
}

/// A tooltip: what a button does, in a small black bubble.
struct PopupTipView: View {
    let text: String
    @Environment(\.popupTheme) private var theme
    @Environment(\.self) private var environment

    var body: some View {
        let tint = DarkTint(environment: environment)
        let width = min(260, ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: 12)]).width) + 2)
        Text(verbatim: text).font(theme.metaFont).foregroundStyle(tint(theme.ink))
            .frame(width: width, alignment: .leading).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint(theme.islandFill)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint(theme.stroke)))
            .environment(\.colorScheme, .dark)
            .accessibilityHidden(true)  // the button's hint says it
    }
}

/// The detail card: the item at full length (title, repository, branch, author, who said it where, a 10-line quote, the other
/// updates) and chips (age, CI, approvals).
struct PopupCardView: View {
    let content: PopupContent
    var onHover: (Bool) -> Void = { _ in }
    @Environment(\.popupTheme) private var theme
    @Environment(\.self) private var environment
    static let width: CGFloat = 350

    var body: some View {
        let tint = DarkTint(environment: environment)
        let issue = content.branch == nil && content.subMeta != nil
        VStack(alignment: .leading, spacing: 0) {
            (Text(Image(systemName: content.symbol)) + Text(verbatim: " " + [content.state, content.stateDetail].compactMap { $0 }.joined(separator: " · ")))
                .font(theme.stateFont).foregroundStyle(tint(theme.hue(content.level))).lineLimit(1)
            if let title = content.title {
                Text(verbatim: title).font(theme.titleFont).foregroundStyle(tint(theme.ink)).lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 4)
            }
            Grid(alignment: .leading, horizontalSpacing: 8, verticalSpacing: 3) {
                if let meta = content.meta { row("Repo", Text(verbatim: meta), tint) }
                if let branch = content.branch {
                    row("Branch", Text(verbatim: branch).font(theme.monoFont).foregroundStyle(tint(theme.merged)), tint)
                }
                if let author = content.author { row(issue ? "Opened by" : "Author", Text(verbatim: author), tint) }
            }
            .font(theme.metaFont).padding(.vertical, 8)
            PopupQuote(content: content, lines: 10, also: true, tint: { tint($0) })
            if !content.chips.isEmpty {
                HStack(spacing: 4) {
                    ForEach(content.chips, id: \.self) { chip in
                        Text(verbatim: chip).font(theme.smallFont).foregroundStyle(tint(theme.ink)).lineLimit(1)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(Capsule().fill(tint(theme.ink).opacity(0.11)))
                    }
                }
                .padding(.top, 8)
            }
        }
        .padding(.horizontal, 14).padding(.top, 12).padding(.bottom, 14)
        .frame(width: Self.width, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: theme.islandOpenRadius, style: .continuous).fill(tint(theme.islandFill)))
        .overlay(RoundedRectangle(cornerRadius: theme.islandOpenRadius, style: .continuous).strokeBorder(tint(theme.stroke)))
        .environment(\.colorScheme, .dark)
        .onHover(perform: onHover)
        .accessibilityElement(children: .combine)
    }

    private func row(_ label: String, _ value: Text, _ tint: DarkTint) -> some View {
        GridRow {
            Text(verbatim: label).foregroundStyle(tint(theme.secondaryInk))
            value.foregroundStyle(tint(theme.ink)).lineLimit(2)
        }
    }
}

/// A pop-up button's menu (Snooze ⌄): headers, dividers and items that highlight under the pointer.
struct PopupMenuView: View {
    let items: [PopupMenuItem]
    let pick: (PopupMenuItem) -> Void
    var onHover: (Bool) -> Void = { _ in }
    @Environment(\.popupTheme) private var theme
    @Environment(\.self) private var environment
    @State private var hovered: Int?

    var body: some View {
        let tint = DarkTint(environment: environment)
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
                if item.divider {
                    Rectangle().fill(tint(theme.stroke)).frame(height: 1).padding(.vertical, 4).padding(.horizontal, 3)
                } else if item.header {
                    Text(verbatim: item.title).font(theme.smallFont).foregroundStyle(tint(theme.secondaryInk))
                        .padding(.horizontal, 9).padding(.top, 4).padding(.bottom, 2)
                        .accessibilityAddTraits(.isHeader)
                } else {
                    Button { pick(item) } label: {
                        Text(verbatim: item.title).font(.system(size: 12.5))
                            .foregroundStyle(hovered == i ? tint(theme.onSignal) : tint(theme.ink))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 9).padding(.vertical, 5)
                            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(hovered == i ? tint(theme.info) : .clear))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .onHover { hovered = $0 ? i : hovered == i ? nil : hovered }
                    .pointingHand()
                }
            }
        }
        .padding(5)
        .frame(width: 270)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(tint(theme.islandFill)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(tint(theme.stroke)))
        .environment(\.colorScheme, .dark)
        .onHover(perform: onHover)
    }
}

/// Shows a pop-up's floating parts in child panels of `owner` that never become key or activate the app. One set at a time
/// (one pop-up is on screen); `hideAll` when the pop-up closes.
@MainActor
final class PopupFloatPanels {
    /// The pop-up's panel and the transparent inset around its card.
    private weak var owner: NSPanel?
    private var inset: CGFloat = 0
    /// The pointer is on the card or the menu: the pop-up counts as hovered (its hide timer and held changes wait).
    private var onChildHover: (Bool) -> Void = { _ in }
    private var tipPanel: NSPanel?
    private var cardPanel: NSPanel?
    private var menuPanel: NSPanel?
    private var cardID: String?
    private var cardWait: Task<Void, Never>?
    private var cardHide: Task<Void, Never>?
    private var onCard = false
    private var monitors: [Any] = []

    func attach(_ panel: NSPanel, inset: CGFloat, onChildHover: @escaping (Bool) -> Void) {
        hideAll()
        (owner, self.inset, self.onChildHover) = (panel, inset, onChildHover)
    }

    /// The panel closes or steps aside: its floating parts go with it.
    func detach(_ panel: NSPanel) {
        guard owner === panel else { return }
        hideAll()
        owner = nil
    }

    var floats: PopupFloats {
        PopupFloats(tip: { [weak self] in self?.tip($0, $1) }, card: { [weak self] in self?.card($0, $1) },
                    menu: { [weak self] in self?.menu($0, $1) })
    }

    func hideAll() {
        cardWait?.cancel()
        cardHide?.cancel()
        for panel in [tipPanel, cardPanel, menuPanel] { close(panel) }
        (tipPanel, cardPanel, menuPanel, cardID, onCard) = (nil, nil, nil, nil, false)
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    // MARK: Parts

    private func tip(_ text: String?, _ frame: CGRect) {
        close(tipPanel)
        tipPanel = nil
        guard let text, menuPanel == nil, let anchor = screenRect(frame) else { return }
        tipPanel = show(PopupTipView(text: text), mouse: false) { Self.below($0, anchor, in: $1) }
    }

    private func card(_ content: PopupContent?, _ frame: CGRect) {
        cardWait?.cancel()
        guard let content, content.meta != nil, menuPanel == nil else {
            cardHide = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(250))  // time to reach the card
                guard !Task.isCancelled, let self, !self.onCard else { return }
                self.close(self.cardPanel)
                (self.cardPanel, self.cardID) = (nil, nil)
            }
            return
        }
        cardHide?.cancel()
        guard cardID != content.id || cardPanel == nil else { return }
        cardWait = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, let self, let owner = self.owner, let anchor = self.screenRect(frame) else { return }
            self.close(self.cardPanel)
            let card = owner.frame.insetBy(dx: self.inset, dy: 0)
            self.cardID = content.id
            self.cardPanel = self.show(PopupCardView(content: content) { [weak self] inside in self?.cardHover(inside) }, mouse: true) {
                Self.beside($0, card, top: anchor.maxY, in: $1)
            }
        }
    }

    private func cardHover(_ inside: Bool) {
        onCard = inside
        onChildHover(inside)
        if !inside { card(nil, .zero) }
    }

    private func menu(_ items: [PopupMenuItem], _ frame: CGRect) {
        guard menuPanel == nil else { return closeMenu() }  // a second click on the button closes it
        guard let anchor = screenRect(frame) else { return }
        hideAll()
        let view = PopupMenuView(items: items, pick: { [weak self] item in self?.closeMenu(); item.run?() },
                                 onHover: { [weak self] in self?.onChildHover($0) })
        menuPanel = show(view, mouse: true) { Self.below($0, anchor, in: $1, gap: 4) }
        // A click anywhere else closes it: other apps (global) and PullPing's other windows (local).
        monitors = [NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                        MainActor.assumeIsolated { self?.closeMenu() }
                    },
                    NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                        MainActor.assumeIsolated {
                            if let self, event.window !== self.menuPanel, event.window !== self.owner { self.closeMenu() }
                        }
                        return event
                    }].compactMap { $0 }
    }

    private func closeMenu() {
        guard menuPanel != nil else { return }
        close(menuPanel)
        menuPanel = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        onChildHover(false)
    }

    // MARK: Panels

    /// The owner's card frame on screen from a view's frame in the owner's window.
    private func screenRect(_ frame: CGRect) -> NSRect? {
        guard let owner, frame != .zero else { return nil }
        return NSRect(x: owner.frame.minX + frame.minX, y: owner.frame.maxY - frame.maxY, width: frame.width, height: frame.height)
    }

    private func show(_ view: some View, mouse: Bool, place: (CGSize, NSRect) -> NSRect) -> NSPanel? {
        guard let owner, let screen = owner.screen ?? NSScreen.main else { return nil }
        let host = FirstMouseHostingView(rootView: view.environment(\.colorScheme, .dark))
        let size = host.fittingSize
        let panel = NSPanel(contentRect: place(size, screen.visibleFrame), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        panel.isFloatingPanel = true
        panel.level = owner.level
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = owner.collectionBehavior
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.appearance = NSAppearance(named: .darkAqua)
        if !mouse { panel.ignoresMouseEvents = true }  // a tooltip never takes the pointer
        host.sizingOptions = []
        panel.contentView = host
        owner.addChildWindow(panel, ordered: .above)
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 0 : 0.12  // a fade only
            panel.animator().alphaValue = 1
        }
        return panel
    }

    private func close(_ panel: NSPanel?) {
        guard let panel else { return }
        panel.parent?.removeChildWindow(panel)
        // close, not orderOut: a hidden panel keeps its SwiftUI view alive (MeetAlert CPU leak).
        panel.contentView = nil
        panel.close()
    }

    // MARK: Geometry (pure)

    /// The detail card: left of the pop-up's card, its top level with the hovered part, inside the visible frame.
    static func beside(_ size: CGSize, _ popup: NSRect, top: CGFloat, in visible: NSRect) -> NSRect {
        let x = max(visible.minX + 8, popup.minX - 8 - size.width)
        let y = max(visible.minY + 8, min(top, visible.maxY - 8) - size.height)
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }

    /// A tooltip or menu: under its button, left edges level, inside the visible frame; above it when there is no room below.
    static func below(_ size: CGSize, _ anchor: NSRect, in visible: NSRect, gap: CGFloat = 6) -> NSRect {
        let x = max(visible.minX + 8, min(anchor.minX, visible.maxX - 8 - size.width))
        var y = anchor.minY - gap - size.height
        if y < visible.minY + 8 { y = anchor.maxY + gap }
        return NSRect(x: x, y: y, width: size.width, height: size.height)
    }
}
