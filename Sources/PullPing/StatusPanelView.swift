import AppKit
import PullPingCore
import SwiftUI

/// Status item popover: the header (how things are), the filters over the list, keyboard-driven (MBX-1: a list needs a panel).
/// A ScrollView of cards, not a List: a card holds a row's details and the header shrinks with the scroll. Selection, arrows,
/// Return, the letter keys and the row menu work as in the window's list.
struct StatusPanelView: View {
    let store: Store
    /// The screen's room under the menu bar (`StatusItem`).
    let height: CGFloat
    static let size = CGSize(width: 430, height: 680)

    @State private var selection: Set<String> = []
    /// The row the last plain click or arrow landed on: where a ⇧-click or ⇧-arrow starts.
    @State private var anchor: String?
    /// Where the arrows are.
    @State private var cursor: String?
    @State private var expanded: Set<String> = []
    /// Collapsed groups (Waiting on Others, Reviewed, Drafts) the user opened or closed, by title.
    @State private var folds: [String: Bool] = [:]
    /// Up to this many items in all, the groups start open: there is room, and nothing to hide.
    static let fewItems = 5
    /// Decided once per list, so a check that adds or removes an item never opens or closes a group by itself.
    @State private var startsOpen: Bool?
    @State private var scroll = LookScroll()
    /// The filters' (and banners') height under the header.
    @State private var barHeight: CGFloat = 46
    @FocusState private var listFocused: Bool
    @Environment(\.popupTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage(DefaultsKey.panelFilter) private var filter = Filter.needsMe
    /// Account id, empty = All Accounts; `Store.panelScope` resolves it.
    @AppStorage(DefaultsKey.panelAccount) private var account = ""

    /// `expanded`: rows that start open, the first one selected (renders).
    init(store: Store, height: CGFloat = Self.size.height, expanded: [String] = []) {
        (self.store, self.height) = (store, height)
        _expanded = State(initialValue: Set(expanded))
        _selection = State(initialValue: Set(expanded.prefix(1)))
    }

    var body: some View {
        let scope = store.panelScope(account)
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                content(scope)
                VStack(spacing: 0) {
                    LookHeader(store: store, summary: LookSummary(store: store, scope: scope), scroll: scroll) { accountPicker(scope) } more: { moreButton }
                    bar(scope)
                        .background(theme.window)
                        .background(GeometryReader { g in Color.clear.onAppear { barHeight = g.size.height }.onChange(of: g.size.height) { barHeight = $1 } })
                }
            }
            footer
        }
        .background(theme.window)
        .background { Button("Refresh") { store.refresh() }.keyboardShortcut("r").opacity(0).accessibilityHidden(true) }  // both header sizes
        .frame(width: Self.size.width, height: height)
        .onExitCommand { StatusItem.shared.closePopover() }
    }

    // MARK: Header

    /// With one account its name; with more, a segment each ("Work 3" and a dot when something is new), or a menu once names
    /// get long.
    @ViewBuilder private func accountPicker(_ scope: Scope) -> some View {
        if store.accounts.count > 1 {
            let scopes = (store.settings.inboxLayout == .unified ? [("All", Scope.all)] : []) + store.accounts.map { ($0.displayName, Scope.account($0.id)) }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 2) {
                    ForEach(scopes, id: \.1) { name, option in segment(name, option, chosen: option == scope) }
                }
                .padding(2).background(Capsule().fill(theme.surface.opacity(0.65)))
                PopUpMenuButton(chevron: true) {
                    let menu = NSMenu()
                    for (name, option) in scopes {
                        let signal = store.signals(option).values.reduce(Signal(), +)
                        let item = ClosureMenuItem(title: signal.badge.map { "\(name) \($0)" } ?? name) { account = option.key }
                        item.state = option == scope ? .on : .off
                        menu.addItem(item)
                    }
                    return menu
                } label: {
                    Text(verbatim: scopes.first { $0.1 == scope }?.0 ?? "").font(Look.font(13, .bold)).foregroundStyle(theme.primary)
                }
                .tip("Choose whose items to show").accessibilityLabel("Account")
            }
        } else {
            Text(verbatim: "PullPing" + (store.accounts.first.map { " · \($0.displayName)" } ?? "")).font(Look.font(13, .bold)).foregroundStyle(theme.primary)
                .lineLimit(1)
        }
    }

    private func segment(_ name: String, _ option: Scope, chosen: Bool) -> some View {
        let signal = store.signals(option).values.reduce(Signal(), +)
        let failed = store.errorAccounts.first { option == .account($0.id) }.flatMap { store.statuses[$0.id]?.word }
        return Button { account = option.key } label: {
            HStack(spacing: 4) {
                Text(verbatim: signal.needs > 0 ? "\(name) \(signal.needs)" : name).font(Look.font(11.5, chosen ? .bold : .medium)).fixedSize()
                if failed != nil {
                    Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 9, weight: .bold)).foregroundStyle(chosen ? theme.onPrimary : theme.hue(.bad))
                } else if signal.new > 0 && !chosen {
                    Circle().fill(theme.primary).frame(width: 5, height: 5)
                }
            }
            .foregroundStyle(chosen ? theme.onPrimary : theme.ink)
            .padding(.horizontal, 8).frame(height: 20)
            .background(Capsule().fill(chosen ? theme.primary : .clear)).contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .tip([option == .all ? "Show all accounts" : "Show \(name) only", failed, signal.spoken].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ". "))
        .accessibilityLabel([name, failed ?? "", signal.spoken].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    private var moreButton: some View {
        PopUpMenuButton(chevron: false) {
            StatusItem.shared.makeMenu() ?? NSMenu()
        } label: {
            // A menu, not Settings: no gear (SYM-2).
            Image(systemName: "ellipsis.circle").font(.system(size: 16, weight: .semibold)).foregroundStyle(theme.primary).accessibilityLabel("More")
        }
        .tip("More: Open Window, Pause Notifications, Settings, Quit")
    }

    // MARK: Filters and banners

    private func bar(_ scope: Scope) -> some View {
        let repo = store.activeRepo(store.panelRepoFilter, scope)
        return VStack(alignment: .leading, spacing: 7) {
            ForEach(store.errorAccounts) { account in
                LookBanner(symbol: "exclamationmark.triangle.fill", text: "\(account.displayName): \((store.statuses[account.id] ?? .ok).word)", level: .bad) {
                    Button("Fix in Settings…") { SettingsWindow.shared.show(tab: "Accounts") }.look(tip: "Sign in again or change the token, in Settings › Accounts")
                }
            }
            if !store.accounts.isEmpty { filters(scope, repo: repo) }
            if let repo {  // right above the list: the Repository choice shows itself, with the way back (PRN-2)
                HStack(spacing: 6) {
                    Image(systemName: "book.closed.fill").font(.system(size: 11, weight: .bold)).accessibilityHidden(true)
                    Text(verbatim: "Only \(repo)").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    Button("Show All") { store.panelRepoFilter = "" }.buttonStyle(.plain).foregroundStyle(theme.primary).tip("Show every repository again")
                }
                .font(Look.font(12, .bold)).foregroundStyle(theme.secondaryInk).padding(.horizontal, 4)
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 9)
    }

    /// As many filters as fit one line, the chosen one always; the rest, and Repository, behind More.
    private func filters(_ scope: Scope, repo: String?) -> some View {
        // Counts and dots never follow the Repository choice.
        let map = store.signals(scope)
        let shown = Filter.allCases.filter { ($0 != .issues || store.settings.trackIssues) && ($0 != .discussions || store.settings.trackDiscussions) }
        let counts = Dictionary(uniqueKeysWithValues: shown.map { ($0, store.prs(scope, $0).count) })
        return ViewThatFits(in: .horizontal) {
            ForEach((1...5).reversed(), id: \.self) { n in
                let chips = shown.prefix(n) + (shown.prefix(n).contains(filter) || !shown.contains(filter) ? [] : [filter])
                let rest = shown.filter { !chips.contains($0) }
                HStack(spacing: 6) {
                    ForEach(Array(chips), id: \.self) { chip($0, counts[$0] ?? 0, map) }
                    PopUpMenuButton(chevron: false) {
                        FilterMenu.make(filters: shown, map: map, current: filter, repos: store.repos(scope), repo: repo,
                                        select: { choose($0) }, selectRepo: { store.panelRepoFilter = $0 })
                    } label: {
                        LookChip(count: nil, title: "More", chosen: false, new: rest.contains { $0.signal(map).new > 0 }, chevron: true)
                    }
                    .tip("More lists: " + (rest.map(\.title) + ["Repository"]).joined(separator: ", "))
                    .accessibilityLabel("More filters")
                    .accessibilityValue(rest.filter { $0.signal(map).new > 0 }.map { "new activity in \($0.title)" }.joined(separator: ", "))
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chip(_ option: Filter, _ count: Int, _ map: [Bucket: Signal]) -> some View {
        let signal = option.signal(map), loading = count == 0 && store.firstSync.contains(where: store.panelScope(account).covers)  // "0" would read as "found nothing"
        return Button { choose(option) } label: {
            LookChip(count: loading ? nil : count, title: LookText.chip(option, count), chosen: option == filter, new: signal.new > 0)
        }
        .buttonStyle(.plain)
        .tip("Show \(option.title)" + (signal.spoken.isEmpty ? "" : ": \(signal.spoken)"))
        .accessibilityLabel(option.title)
        .accessibilityValue(["\(count) \(count == 1 ? "item" : "items")", signal.spoken].filter { !$0.isEmpty }.joined(separator: ", "))
        .accessibilityAddTraits(option == filter ? .isSelected : [])
    }

    private func choose(_ option: Filter) {
        filter = option
        listFocused = true
    }

    private var footer: some View {
        Group {
            if let notice = store.justDismissed {
                UndoStrip(store: store, notice: notice)
                    .background { Button("Undo") { store.undismiss(notice.prs) }.keyboardShortcut("z").opacity(0).accessibilityHidden(true) }
            } else {
                HStack {
                    Button("Open Window") { MainWindow.shared.show() }.look(tip: "Open the main window (⌘1): every list, with reviewers, checks and history")
                    Spacer()
                    Button("Activity") { MainWindow.shared.showActivity() }.look(tip: "What happened lately, in the main window")
                }
            }
        }
        .padding(.horizontal, 14).padding(.vertical, 8)
        .overlay(alignment: .top) { Rectangle().fill(theme.stroke).frame(height: 1) }
    }

    // MARK: List

    /// The filter's sections, of one repository (`repo`) or all; Needs Me adds what waits on others and what I reviewed, collapsed.
    private func sections(_ scope: Scope, repo: String?) -> [ListSection] {
        let main = filter.sections(store.prs(scope, filter, repo: repo))
        guard filter == .needsMe else { return main }
        let listed = Set(main.flatMap(\.prs).map(\.id))  // one that waits and has news for me is above already: never twice, the arrows walk by id
        func rest(_ from: Filter, _ title: String) -> ListSection {
            ListSection(title: title, prs: (from.sections(store.prs(scope, from, repo: repo)).first { $0.title == title }?.prs ?? []).filter { !listed.contains($0.id) }, collapsed: true)
        }
        return main + [rest(.myPRs, "Waiting on Others"), rest(.reviews, "Reviewed")].filter { !$0.prs.isEmpty }
    }

    private func content(_ scope: Scope) -> some View {
        let repo = store.activeRepo(store.panelRepoFilter, scope)
        let sections = sections(scope, repo: repo)
        let ids = sections.flatMap(\.prs).map(\.id)
        // What the arrows walk: the rows on show, not the ones in a closed group.
        let few = startsOpen ?? (ids.count <= Self.fewItems)
        let rows = sections.filter { !$0.collapsed || folds[$0.title] ?? few }.flatMap(\.prs).map(\.id)
        let first = filter == .needsMe ? sections.first { !$0.collapsed }?.prs.first : nil
        let count = sections.filter { !$0.collapsed }.reduce(0) { $0 + $1.prs.count }
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if ids.isEmpty || count == 0 && filter == .needsMe {  // also above the groups: Needs Me is empty
                        if let repo, case let hidden = self.sections(scope, repo: nil).reduce(0, { $0 + $1.prs.count }), hidden > 0, ids.isEmpty {
                            LookEmpty(level: .info, symbol: "book.closed", title: "Nothing in \(repo)",
                                      text: "\(filter.title) has \(hidden) \(hidden == 1 ? "item" : "items") in other repositories.") {
                                Button("Show All Repositories") { store.panelRepoFilter = "" }.look(.filled, tip: "Show every repository again")
                            }
                        } else {
                            LookEmptyState(store: store, filter: filter, scope: scope)
                        }
                    }
                    ForEach(sections, id: \.title) { section in
                        if section.collapsed {
                            fold(section, scope, open: folds[section.title] ?? few, rows: rows)
                        } else {
                            if !section.title.isEmpty { heading(section) }
                            ForEach(section.prs) { pr in row(pr, scope, count: count, rows: rows, first: pr.id == first?.id).modifier(LookCard()).overlay { outline(pr) } }
                        }
                    }
                }
                // One width with or without a scroll bar beside it, so rows never re-wrap.
                .frame(width: Self.size.width - 30).padding(.leading, 15).padding(.bottom, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .id("top")
                .background(GeometryReader { g in
                    let top = g.frame(in: .named("list")).minY
                    Color.clear.onAppear { scroll.offset = 0 }
                        .onChange(of: top) { _, top in scroll.offset = LookHeader<EmptyView, EmptyView>.full + barHeight - top }
                })
            }
            // A fixed inset, whatever the header's height: the list never moves by itself, and a row the arrows reach is never under it.
            .safeAreaInset(edge: .top, spacing: 0) {
                Color.clear.frame(height: LookHeader<EmptyView, EmptyView>.full + barHeight).allowsHitTesting(false)
            }
            .coordinateSpace(.named("list"))
            .focusable(interactions: .edit).focusEffectDisabled().focused($listFocused)
            .onKeyPress(keys: [.upArrow, .downArrow, .home, .end], phases: [.down, .repeat]) { press in
                move(press, rows: rows)
                if let cursor { proxy.scrollTo(cursor) }
                return .handled
            }
            .onKeyPress(keys: [.space, .leftArrow, .rightArrow], phases: .down) { press in
                guard let cursor, selection.contains(cursor) else { return .ignored }
                withAnimation(opening) {
                    switch press.key {
                    case .leftArrow: expanded.remove(cursor)
                    case .rightArrow: expanded.insert(cursor)
                    default: expanded.formSymmetricDifference([cursor])
                    }
                }
                return .handled
            }
            .onKeyPress(.return, phases: .down) { press in  // ⌘↩ opens the one selected row in the main window
                guard !selection.isEmpty else { return .ignored }
                if press.modifiers.contains(.command) {
                    guard selection.count == 1, let id = selection.first else { return .ignored }
                    MainWindow.shared.show(select: id)
                } else {
                    store.open(selection)
                }
                return .handled
            }
            .onCommand(#selector(NSResponder.selectAll(_:))) { selection = Set(rows) }  // Edit › Select All, ⌘A
            .prKeys(store: store, ids: selection)
            .onChange(of: rows) { _, rows in  // never act on a row the list no longer shows
                if !selection.isSubset(of: rows) { selection.formIntersection(rows) }
                if startsOpen == nil, !ids.isEmpty { startsOpen = few }  // the first load brought them
            }
            .onChange(of: filter) { proxy.scrollTo("top", anchor: .top) }
            .onChange(of: expanded) { old, new in  // no link yet: an earlier session may be there to resume
                for pr in new.subtracting(old).compactMap({ store.tracked.prs[$0] }) where store.handlerShown(for: pr) { store.findSession(prID: pr.id) }
            }
            .onChange(of: [filter.rawValue, account, repo ?? ""]) { startsOpen = ids.isEmpty ? nil : ids.count <= Self.fewItems }
            .onAppear {
                listFocused = true
                startsOpen = ids.isEmpty ? nil : ids.count <= Self.fewItems
            }
        }
    }

    /// Rows and groups open and close with a short slide, so the eye can follow what moved.
    private var opening: Animation? { reduceMotion ? nil : .easeOut(duration: 0.18) }

    private func heading(_ section: ListSection) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: section.title).foregroundStyle(theme.ink)
            Text(verbatim: "\(section.prs.count)").foregroundStyle(theme.secondaryInk)
        }
        .font(Look.font(13, .bold)).padding(.horizontal, 4).padding(.top, 8)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    /// A folded group: one line; opened, its rows share the card, divided by hairlines.
    private func fold(_ section: ListSection, _ scope: Scope, open: Bool, rows: [String]) -> some View {
        LazyVStack(spacing: 0) {
            LookFold(section: section, open: open, now: store.now) { withAnimation(opening) { folds[section.title] = !open } }
            if open {
                ForEach(section.prs) { pr in
                    Rectangle().fill(theme.stroke).frame(height: 1).padding(.leading, 46)
                    row(pr, scope, count: .max, rows: rows).overlay { outline(pr) }
                }
            }
        }
        .modifier(LookCard())
        .padding(.top, 2)
    }

    private func row(_ pr: TrackedPR, _ scope: Scope, count: Int, rows: [String], first: Bool = false) -> some View {
        let account = scope == .all ? store.login(for: pr) : nil, counting = store.settings.badgeReasons
        let isOpen = expanded.contains(pr.id), chosen = selection.contains(pr.id)
        let step = first ? LookText.step(pr, counting: counting) : nil, agent = store.agentStep(pr)
        let dismiss = store.dismissStep(pr)
        return LookRow(pr: pr, account: account, size: LookRow.size(pr, count: count, counting: counting), counting: counting, now: store.now,
                       step: step, stepFilled: expanded.isDisjoint(with: rows), agent: agent, dismiss: dismiss,
                       details: isOpen ? LookDetails(store: store, pr: pr) { store.open(pr.id) } : nil, click: { click(pr.id, rows: rows) }) { store.open(pr.id) }
            .id(pr.id)
            .contextMenu { PRMenuItems(store: store, ids: chosen ? selection : [pr.id]) }
            .accessibilityElement(children: isOpen ? .contain : .ignore)
            .accessibilityLabel(LookRow.spoken(pr, account: account, counting: counting, now: store.now) + ([agent?.spoken, step.map { "First: \($0)" }].compactMap { $0 }.map { ". " + $0 }.joined()))
            .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
            .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { click(pr.id, rows: rows) }
            .accessibilityAction(named: "Open in Browser") { store.open(pr.id) }
            .accessibilityActions { if let agent, let run = agent.run { Button(agent.title, action: run) } }
            .accessibilityAction(named: store.readTitle([pr.id])) { store.toggleRead([pr.id]) }
            .accessibilityAction(named: dismiss.title, dismiss.run)
    }

    @ViewBuilder private func outline(_ pr: TrackedPR) -> some View {
        if selection.contains(pr.id) {
            RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(theme.primary, lineWidth: 2).allowsHitTesting(false).accessibilityHidden(true)
        }
    }

    // MARK: Selection

    /// A plain click selects the row and opens or closes its details; ⌘ adds or removes it, ⇧ selects up to it.
    private func click(_ id: String, rows: [String]) {
        listFocused = true
        let keys = NSEvent.modifierFlags
        cursor = id
        selection = Self.clicked(id, keys, selection, anchor: anchor, rows)
        if !keys.contains(.shift) { anchor = id }
        if keys.isDisjoint(with: [.command, .shift]) { withAnimation(opening) { expanded.formSymmetricDifference([id]) } }
    }

    /// The selection after a click with these keys down.
    static func clicked(_ id: String, _ keys: NSEvent.ModifierFlags, _ selection: Set<String>, anchor: String?, _ rows: [String]) -> Set<String> {
        if keys.contains(.command) { return selection.symmetricDifference([id]) }
        return keys.contains(.shift) ? range(anchor, id, rows) : [id]
    }

    private func move(_ press: KeyPress, rows: [String]) {
        guard !rows.isEmpty else { return }
        let at = cursor.flatMap(rows.firstIndex)
        let to = switch press.key {
        case .home: 0
        case .end: rows.count - 1
        case .upArrow: at.map { max(0, $0 - 1) } ?? rows.count - 1
        default: at.map { min(rows.count - 1, $0 + 1) } ?? 0
        }
        cursor = rows[to]
        if press.modifiers.contains(.shift) {
            selection = Self.range(anchor, rows[to], rows)
        } else {
            (selection, anchor) = ([rows[to]], rows[to])
        }
    }

    /// The rows from `from` (else only `to`) to `to`, either way round.
    static func range(_ from: String?, _ to: String, _ rows: [String]) -> Set<String> {
        guard let b = rows.firstIndex(of: to) else { return [] }
        let a = from.flatMap(rows.firstIndex) ?? b
        return Set(rows[min(a, b)...max(a, b)])
    }
}

/// The filter menu: the number = need you (a menu-item badge), a coloured dot = new, the words in the tooltip. AppKit, so
/// both always render (SwiftUI's `.badge` on menu options dropped some) and `PopUpMenuButton` can open it after the click.
/// Then Repository ▸ (the scope's `repos`, `repo` checked; "" = All Repositories) while there is a choice to make.
enum FilterMenu {
    @MainActor static func make(filters: [Filter], map: [Bucket: Signal], current: Filter, repos: [String], repo: String?,
                                select: @escaping (Filter) -> Void, selectRepo: @escaping (String) -> Void) -> NSMenu {
        let menu = NSMenu()
        for option in filters {
            let signal = option.signal(map)
            let item = ClosureMenuItem(title: option.title) { select(option) }
            item.image = icon(option.symbol, dot: signal.new > 0)
            item.state = option == current ? .on : .off
            if signal.needs > 0 { item.badge = NSMenuItemBadge(count: signal.needs) }
            item.toolTip = signal.spoken
            menu.addItem(item)
        }
        guard repos.count > 1 || repo != nil else { return menu }
        let choices = NSMenu()
        for (title, value) in [("All Repositories", "")] + repos.map({ ($0, $0) }) {
            let item = ClosureMenuItem(title: title) { selectRepo(value) }
            item.state = value == (repo ?? "") ? .on : .off
            choices.addItem(item)
            if value.isEmpty { choices.addItem(.separator()) }
        }
        let parent = NSMenuItem(title: "Repository", action: nil, keyEquivalent: "")
        parent.image = NSImage(systemSymbolName: repo == nil ? "book.closed" : "book.closed.fill", accessibilityDescription: nil)
        parent.submenu = choices
        menu.addItem(.separator())
        menu.addItem(parent)
        return menu
    }

    /// The option's symbol; with new activity, an accent dot on its top-right corner (drawn per appearance, so not a
    /// template: the menu would tint the dot too).
    static func icon(_ symbol: String, dot: Bool) -> NSImage? {
        guard let base = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) else { return nil }
        guard dot else { return base }
        let image = NSImage(size: base.size, flipped: false) { rect in
            base.draw(in: rect)
            NSColor.labelColor.set()
            rect.fill(using: .sourceAtop)
            let dot = NSRect(x: rect.maxX - 6, y: rect.maxY - 6, width: 6, height: 6)
            let cg = NSGraphicsContext.current?.cgContext
            cg?.setBlendMode(.clear)  // a gap around the dot, so it reads apart from the glyph
            NSBezierPath(ovalIn: dot.insetBy(dx: -1.5, dy: -1.5)).fill()
            cg?.setBlendMode(.normal)
            NSColor.controlAccentColor.setFill()
            NSBezierPath(ovalIn: dot).fill()
            return true
        }
        image.isTemplate = false
        return image
    }
}

/// A borderless button that opens an AppKit menu below itself on click (SwiftUI's `Menu` closed on the panel's first click).
struct PopUpMenuButton<Label: View>: View {
    let chevron: Bool
    let menu: () -> NSMenu
    @ViewBuilder let label: () -> Label
    @State private var anchor = Anchor()

    var body: some View {
        Button {
            guard let view = anchor.view else { return }
            let menu = menu(), at = NSPoint(x: 0, y: view.isFlipped ? view.bounds.maxY + 4 : -4)
            let front = { NSWorkspace.shared.frontmostApplication == .current }
            let wasFront = front(), opened = Date()
            if menu.popUp(positioning: nil, at: at, in: view) { return }
            // shortcut: if PullPing still wasn't active, opening the menu activates it and that closes the menu at once (traced):
            // reopen it once. Drop when the panel's activation is reliable on every macOS PullPing supports.
            if !wasFront, front(), Date().timeIntervalSince(opened) < 0.5 {
                DispatchQueue.main.async { menu.popUp(positioning: nil, at: at, in: view) }
            }
        } label: {
            HStack(spacing: 3) {
                label()
                if chevron { Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).accessibilityHidden(true) }
            }
        }
        .buttonStyle(.borderless)
        .fixedSize()
        .background(AnchorView(anchor: anchor))
    }

    final class Anchor { weak var view: NSView? }

    struct AnchorView: NSViewRepresentable {
        let anchor: Anchor
        func makeNSView(context: Context) -> NSView {
            let view = NSView()
            anchor.view = view
            return view
        }
        func updateNSView(_ view: NSView, context: Context) { anchor.view = view }
    }
}
