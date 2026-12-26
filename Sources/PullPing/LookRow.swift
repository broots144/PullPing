import PullPingCore
import SwiftUI

/// One item in the open pop-up: tile (what kind it is), title, where and when, pills (why it needs me); opened, its details.
/// Three heights: `roomy`, `dense` for long lists (the pill shares the line with the repository) and `slim` for what needs nothing.
struct LookRow: View {
    enum Size { case roomy, dense, slim }
    let pr: TrackedPR
    /// "Work", only when the list mixes accounts.
    let account: String?
    let size: Size
    /// Settings › Menu Bar's reasons.
    let counting: Set<NeedReason>
    let now: Date
    /// The list's first row says what to do ("Review it"), beside the pop-up's one filled button.
    var step: String?
    /// False while another row is open: its Open is the filled one.
    var stepFilled = true
    /// Its agent: a small button on a closed card, the filled one beside Open where the row says what to do. nil: no agent for it.
    var agent: AgentStep?
    /// Dismiss, or Bring Back for a dismissed one.
    var dismiss: DismissStep?
    /// Opened: its details.
    var details: LookDetails?
    /// A click on the row, not on its details: text is selected and buttons are pressed there.
    var click: () -> Void = {}
    let open: () -> Void
    @State private var hovering = false
    @Environment(\.popupTheme) private var theme

    /// What needs me, or is unread, gets the room; the rest is one slim line and a half.
    static func size(_ pr: TrackedPR, count: Int, counting: Set<NeedReason>) -> Size {
        guard LookState(pr, counting: counting).needsMe || Attention.isAttention(pr) else { return .slim }
        return count > longList ? .dense : .roomy
    }
    static let longList = 12

    private var unread: Bool { Attention.unread(pr) > 0 }
    private var pills: [Chip] { pr.pills(counting: counting) }
    private var state: LookState { LookState(pr, counting: counting) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 11) {
                LookTile(kind: pr.kind, size: size == .slim ? 24 : 28, unread: unread)
                    .tip("\(pr.kind.word): \(state.sentence.prefix(1).lowercased() + state.sentence.dropFirst())" + (unread ? ". Blue dot: something new" : ""))
                VStack(alignment: .leading, spacing: size == .slim ? 1 : 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: pr.title)
                            .font(Look.font(size == .slim ? 13 : 14, Attention.isAttention(pr) ? .bold : .medium))
                            .foregroundStyle(pr.muted ? theme.secondaryInk : theme.ink)
                            .lineLimit(size == .roomy ? 2 : 1).fixedSize(horizontal: false, vertical: true)
                            .tip(pr.title)
                        Spacer(minLength: 0)
                        trailing
                        if size == .dense, let dismiss { DismissButton(step: dismiss, size: 18).frame(height: 0) }  // the line under it is for words
                    }
                    if size == .roomy {
                        meta
                        // A passed check is one small sign, so the pills stay on one line; a failed or running one keeps its words.
                        HStack(spacing: 6) {
                            pillLine.frame(maxWidth: .infinity, alignment: .leading)
                            if let chip { chip }
                            if let dismiss { DismissButton(step: dismiss, words: true) }
                        }
                        .padding(.top, 1)
                    } else {
                        HStack(spacing: 6) {
                            // First a long status gets shorter, then who did what, then the repository in its middle: the number stays.
                            let pills = pills, first = lead(pills)
                            HStack(spacing: 0) {
                                KindWord(kind: pr.kind, short: size == .dense || chip != nil)
                                Text(verbatim: " · \(pr.repo.split(separator: "/").last ?? "") #\(pr.number)").lineLimit(1).truncationMode(.middle)
                            }
                            .layoutPriority(2)
                            if let first { statusPill(pills[first]).layoutPriority(1) }
                            ForEach(Array(pills.enumerated().filter { $0.offset != first }), id: \.offset) { pill($0.element, iconOnly: true).layoutPriority(2) }
                            ViewThatFits(in: .horizontal) {
                                let more = [account, pr.news(pills)].compactMap { $0 }
                                ForEach((0..<more.count).reversed(), id: \.self) { Text(verbatim: "· " + more[0...$0].joined(separator: " · ")).lineLimit(1) }
                                Color.clear.frame(width: 0, height: 1)
                            }
                            if chip != nil || dismiss != nil && pr.hidden {
                                Spacer(minLength: 0)
                                if let chip { chip.fixedSize().layoutPriority(3) }
                                if let dismiss, pr.hidden { DismissButton(step: dismiss, words: true).layoutPriority(3) }
                            }
                        }
                        .font(Look.font(12)).foregroundStyle(theme.secondaryInk)
                    }
                }
            }
            .padding(.horizontal, 11).padding(.vertical, size == .slim ? 7 : 9)
            .contentShape(Rectangle())
            .simultaneousGesture(TapGesture(count: 2).onEnded { open() })
            .onTapGesture { click() }
            // Both outside the click area: a double click on a button must not open the item again.
            if let details {
                details.padding(.leading, size == .slim ? 46 : 50).padding([.trailing, .bottom], 11)
            } else if let step {
                LookStep(text: step, filled: stepFilled, agent: agent, open: open).onTapGesture { click() }.padding(.leading, 50).padding([.trailing, .bottom], 11)
            }
        }
        .onHover { hovering = $0 }
    }

    /// The agent's small button on a closed card; an open one, and the row that says what to do, have the full buttons below.
    private var chip: AgentChip? { details == nil && step == nil ? agent.map(AgentChip.init) : nil }

    /// The pills on one line beside the buttons: all the words, only the status in words, then a shorter status.
    private var pillLine: some View {
        let pills = pills, first = lead(pills)
        func line(_ short: Int, iconOnly: Bool) -> some View {
            HStack(spacing: 5) {
                ForEach(Array(pills.enumerated()), id: \.offset) { i, chip in
                    let forms = i == first ? [chip.text] + TrackedPR.shorter(chip.text) : [chip.text]
                    pill(chip, iconOnly: chip.text == "CI passed" || iconOnly && i != first, text: forms[min(short, forms.count - 1)])
                }
            }
        }
        return ViewThatFits(in: .horizontal) {
            line(0, iconOnly: false)
            line(0, iconOnly: true)
            line(1, iconOnly: false)
            line(1, iconOnly: true)
            line(2, iconOnly: false)
            line(2, iconOnly: true)
        }
        .lineLimit(1)
    }

    /// The status in the most words that fit.
    private func statusPill(_ chip: Chip) -> some View {
        ViewThatFits(in: .horizontal) {
            ForEach([chip.text] + TrackedPR.shorter(chip.text), id: \.self) { pill(chip, text: $0) }
            pill(chip, iconOnly: true)
        }
    }

    /// The pill that keeps its words on a one-line row: the status, not the kind (the circle's icon says that).
    private func lead(_ chips: [Chip]) -> Int? {
        chips.firstIndex { $0.text == Attention.lead(pr)?.text } ?? chips.firstIndex { $0.level != .neutral } ?? chips.indices.first
    }

    private func pill(_ chip: Chip, iconOnly: Bool = false, text: String? = nil) -> some View {
        LookPill(text: iconOnly ? chip.text : text ?? chip.text, symbol: chip.symbol, level: chip.level, iconOnly: iconOnly, strong: state.needsMe && chip.text == pills.first?.text, full: text == chip.text || iconOnly ? nil : text.map { _ in chip.text })
    }

    /// The age; under the pointer, a button that opens the item.
    private var trailing: some View {
        ZStack(alignment: .trailing) {
            Text(verbatim: pr.events.last.map { shortAge($0.at, now: now) } ?? "").font(Look.font(11.5)).foregroundStyle(theme.secondaryInk)
                .monospacedDigit().opacity(hovering ? 0 : 1)
            if hovering {
                HStack(spacing: 8) {
                    if let dismiss, size == .slim, !pr.hidden { DismissButton(step: dismiss) }  // it needs nothing: no button until pointed at
                    Button(action: open) { Image(systemName: "arrow.up.right.square").font(.system(size: 13, weight: .bold)).foregroundStyle(theme.primary) }
                        .buttonStyle(.plain).tip("Open in the browser (↩)")
                }
            }
        }
        .fixedSize()
        .accessibilityHidden(true)  // the row's label and actions have both
    }

    /// "octo-org/widgets #123 · Work · alice approved". The number and the account always show: the news goes first, then the
    /// repository's middle.
    private var meta: some View {
        let news = pr.news(pills)
        return ViewThatFits(in: .horizontal) {
            if let news { metaLine(news) }
            metaLine(nil)
        }
        .font(Look.font(12)).foregroundStyle(theme.secondaryInk).lineLimit(1)
    }

    private func metaLine(_ news: String?) -> some View {
        HStack(spacing: 0) {
            KindWord(kind: pr.kind)
            Text(verbatim: " · " + pr.repo).truncationMode(.middle)
            Text(verbatim: ([" #\(pr.number)", account, news].compactMap { $0 }).joined(separator: " · ")).fixedSize()
        }
    }

    /// "Pull request, New, Fix flaky test, octo-org/widgets #128, Work, Changes requested by @carol, CI failed · 2m".
    static func spoken(_ pr: TrackedPR, account: String?, counting: Set<NeedReason>, now: Date) -> String {
        ([pr.kind.word, Attention.unread(pr) > 0 ? "New" : nil, pr.title, "\(pr.repo) number \(pr.number)", account] + pr.pills(counting: counting).map(\.text)
            + [pr.events.last.map { "\($0.line), \(relativeAge($0.at, now: now))" }]).compactMap { $0 }.joined(separator: ", ")
    }
}

/// "Issue" in its kind's colour: the first word of the line under a title.
struct KindWord: View {
    let kind: PopupKind
    var short = false
    @Environment(\.backgroundProminence) private var prominence

    var body: some View {  // white on the window list's emphasized selection
        Text(verbatim: short ? kind.short ?? kind.word : kind.word).font(Look.font(12, .bold)).foregroundStyle(prominence == .increased ? .white : kind.hue).fixedSize()
    }
}

/// Dismiss on a card: its words ("Dismiss", "No Reply Needed", "Bring Back"), when the item comes back, and the click.
struct DismissStep {
    let title: String
    let help: String
    let run: () -> Void
}

extension Store {
    func dismissStep(_ pr: TrackedPR) -> DismissStep {
        DismissStep(title: dismissTitle([pr.id]), help: dismissHelp([pr.id], key: settings.singleKeyShortcuts ? "D" : nil)) { [weak self] in self?.toggleDismissed([pr.id]) }
    }
}

/// The quiet button beside the agent's: a check mark, with its words where there is room.
struct DismissButton: View {
    let step: DismissStep
    var words = false
    var size: CGFloat = 22
    @Environment(\.popupTheme) private var theme

    private var symbol: String { step.title == "Bring Back" ? "arrow.uturn.backward" : "checkmark" }

    var body: some View {
        if words {
            Button(step.title, systemImage: symbol, action: step.run).look(small: true, tip: step.help).fixedSize()
        } else {
            Button(action: step.run) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold)).foregroundStyle(theme.ink)
                    .frame(width: size, height: size).background { ZStack { Circle().fill(theme.stroke); Circle().inset(by: 1).fill(theme.soft) } }
            }
            .buttonStyle(.plain).tip(step.help).accessibilityLabel(step.title)
        }
    }
}

/// "Dismissed: Support custom date formats", with Undo, for a moment after a Dismiss: in the open pop-up's footer and under the window's list.
struct UndoStrip: View {
    let store: Store
    let notice: JustDismissed
    @Environment(\.popupTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.secondaryInk).accessibilityHidden(true)
            Text(verbatim: notice.text).font(Look.font(12)).foregroundStyle(theme.ink).lineLimit(1)
                .tip("Back when someone else does something new on it. Until then: Muted & Dismissed")
            Spacer(minLength: 4)
            Button("Undo") { store.undismiss(notice.prs) }.look(.tinted, tip: "Bring it back (⌘Z)")
        }
    }
}

/// Where to start: the next step in words and the buttons for it, the agent's first.
struct LookStep: View {
    let text: String
    let filled: Bool
    var agent: AgentStep?
    let open: () -> Void
    @Environment(\.popupTheme) private var theme

    private var sentence: some View {
        (Text("First: ").foregroundStyle(theme.secondaryInk) + Text(verbatim: text).fontWeight(.semibold)).font(Look.font(13)).foregroundStyle(theme.ink)
    }

    var body: some View {
        Group {
            if agent == nil {
                HStack(spacing: 8) {
                    sentence.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    AgentButtons(agent: nil, filled: filled, open: open)
                }
                .padding(.leading, 11).padding(.trailing, 5).padding(.vertical, 5)
            } else {  // two buttons with their full words: under the sentence
                VStack(alignment: .leading, spacing: 7) {
                    sentence.lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let agent, agent.state == .offer, agent.words != nil { AgentState(agent: agent) }  // how the last click ended
                    HStack(spacing: 6) { AgentButtons(agent: agent, filled: filled, open: open) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 11).padding(.top, 8).padding(.bottom, 9)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.soft))
    }
}

/// An opened row: a pale panel with the next step and the usual clicks first, then the facts, a label and a full sentence each.
/// Everything else stays in the row's right-click menu.
struct LookDetails: View {
    let store: Store
    let pr: TrackedPR
    let open: () -> Void
    @Environment(\.popupTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let step = LookText.step(pr, counting: store.settings.badgeReasons) {
                Text(verbatim: step).font(Look.font(13, .semibold)).foregroundStyle(theme.ink).fixedSize(horizontal: false, vertical: true)
            }
            let agent = store.agentStep(pr)
            if let agent, agent.line != nil { AgentState(agent: agent, full: true) }
            buttons(agent)
            Rectangle().fill(theme.stroke).frame(height: 1)
            Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 6) { ForEach(LookText.details(pr, counting: store.settings.badgeReasons, me: store.account(pr.accountID)?.login, agent: facts, now: store.now),
                    id: \.heading) { detail in
                GridRow {
                    Text(verbatim: detail.heading).font(Look.font(12)).foregroundStyle(theme.secondaryInk).fixedSize()
                        .accessibilityAddTraits(.isHeader)
                    VStack(alignment: .leading, spacing: 1) {
                        ForEach(Array(detail.lines.enumerated()), id: \.offset) { _, line in
                            Text(verbatim: line).font(Look.font(12)).foregroundStyle(theme.ink).lineLimit(3)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.soft))
    }

    private func buttons(_ agent: AgentStep?) -> some View {
        LookFlow(spacing: 6) {
            AgentButtons(agent: agent, more: true, open: open)
            let unread = Attention.unread(pr) > 0, key = store.settings.singleKeyShortcuts
            Button(store.readTitle([pr.id])) { store.toggleRead([pr.id]) }
                .look(tip: (unread ? "Mark as read: it leaves the list unless it still needs you" : "Mark as unread: it counts as new again") + (key ? " (U)" : ""))
            Button("Remind…") { store.askReminder([pr.id]) }.look(tip: "Bring it back at a time you pick" + (key ? " (R)" : ""))
            Button { MainWindow.shared.show(select: pr.id) } label: { Image(systemName: "macwindow") }
                .look(tip: "Show in the main window (⌘↩)").accessibilityLabel("Show in Window")
        }
    }

    /// More about its agent than the line above the buttons says: what else waits to run, and the linked session.
    private var facts: [String] {
        var lines = store.delayed(pr.id).map { $0.text }.filter { $0 != store.agentStep(pr)?.line }.map { $0 + "." }
        if let waiting = store.agentButtons(pr, events: [], offers: [], now: store.now).waiting { lines.append(waiting + ".") }
        if let link = store.link(for: pr) { lines.append("A \(link.agent.title) session is linked to it.") }
        return lines
    }
}

/// A folded group in one line: "3 waiting on others". A dot while something in it is new.
struct LookFold: View {
    let section: ListSection
    let open: Bool
    let now: Date
    let toggle: () -> Void
    @Environment(\.popupTheme) private var theme

    var body: some View {
        let level: PopupLevel = section.title == "Drafts" ? .neutral : .waiting
        let new = section.prs.contains { Attention.isNew($0, now: now) }
        Button(action: toggle) {
            HStack(spacing: 11) {
                LookCircle(level: level, symbol: section.title == "Drafts" ? "pencil" : section.title == "Reviewed" ? "checkmark" : "clock", size: 24, unread: !open && new)
                Text(verbatim: LookText.fold(section.title, section.prs.count)).font(Look.font(13, .semibold)).foregroundStyle(theme.hue(level))
                Spacer(minLength: 0)
                Image(systemName: open ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(theme.secondaryInk)
            }
            .padding(.horizontal, 11).padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .tip(open ? "Hide these" : "Show them: nothing here needs you now")
        .accessibilityLabel("\(section.title), \(section.prs.count)" + (!open && new ? ", new activity" : ""))
        .accessibilityValue(open ? "Expanded" : "Collapsed")
    }
}

/// The soft rounded card rows sit in.
struct LookCard: ViewModifier {
    @Environment(\.popupTheme) private var theme
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 15, style: .continuous)
        content.background(shape.fill(theme.surface)).overlay(shape.strokeBorder(contrast == .increased ? theme.ink : theme.stroke))
    }
}

/// Nothing to list: a big circle, one friendly line, what comes next.
struct LookEmpty<Action: View>: View {
    var level = PopupLevel.good
    let symbol: String
    let title: String
    var text = ""
    @ViewBuilder var action: () -> Action
    @Environment(\.popupTheme) private var theme

    var body: some View {
        VStack(spacing: 8) {
            LookCircle(level: level, symbol: symbol, size: 52).padding(.bottom, 4)
            Text(verbatim: title).font(Look.font(16, .bold)).foregroundStyle(theme.ink)
            if !text.isEmpty { Text(verbatim: text).font(Look.font(13)).foregroundStyle(theme.secondaryInk).frame(maxWidth: 300) }
            action().padding(.top, 6)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }
}

extension LookEmpty where Action == EmptyView {
    init(level: PopupLevel = .good, symbol: String, title: String, text: String = "") {
        self.init(level: level, symbol: symbol, title: title, text: text) { EmptyView() }
    }
}

/// The open pop-up's empty states: no accounts, first load (or it failed), nothing needs me, nothing in this list.
struct LookEmptyState: View {
    let store: Store
    let filter: Filter
    let scope: Scope

    var body: some View {
        if store.accounts.isEmpty {
            LookEmpty(level: .info, symbol: "person.badge.plus", title: "Add your GitHub account", text: "Your pull requests, reviews and issues show up here.") {
                Button("Add Account…") { SettingsWindow.shared.show(tab: "Accounts") }.look(.filled, tip: "Sign in with GitHub or a token, in Settings")
            }
        } else if let first = store.firstSync.first(where: scope.covers) {
            if store.offline || store.hasError {
                LookEmpty(level: .bad, symbol: "wifi.exclamationmark", title: "Nothing to show yet", text: "PullPing keeps trying. The reason is above.")
            } else {
                VStack(spacing: 8) {
                    ProgressView().controlSize(.regular).padding(.bottom, 6)
                    Text(verbatim: "Loading your \(first.displayName) account").font(Look.font(16, .bold)).foregroundStyle(Look.theme.ink)
                    Text("The first time takes a moment.").font(Look.font(13)).foregroundStyle(Look.theme.secondaryInk)
                }
                .frame(maxWidth: .infinity).padding(.vertical, 44)
                .accessibilityElement(children: .combine)
            }
        } else if filter == .needsMe, store.offline || store.errorAccounts.contains(where: scope.covers) {
            LookEmpty(level: .neutral, symbol: "clock", title: "Nothing so far", text: "What PullPing has may be out of date. The reason is above.")
        } else if filter == .needsMe {
            let waiting = store.prs(scope, .myPRs).filter { LookState($0) == .waiting }.count
            LookEmpty(symbol: "checkmark", title: "All clear",
                      text: waiting == 0 ? "Reviews to do and pull requests to fix or merge appear here."
                          : "\(waiting) of your pull requests \(waiting == 1 ? "is" : "are") waiting on others. You hear when it is your turn again.")
        } else {
            LookEmpty(symbol: "checkmark", title: "Nothing here. All good!",
                      text: filter == .issues ? "Open issues you are part of, and issues in repositories you track, appear here."
                          : filter == .discussions ? "Open discussions in your watched repositories appear here." : "")
        }
    }
}
