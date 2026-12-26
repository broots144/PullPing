import AppKit
import PullPingCore
import SwiftUI

// The app's look, shared by the open pop-up (StatusPanelView.swift, LookHeader.swift, LookRow.swift) and the notifications
// (PopupStyles.swift): one pastel palette (`PopupTheme.soft`), a tile per item that says its kind, pills with an icon and words.

/// Whose turn an item is: the ring's arcs and the pills' tint. Warm = it needs you, cool = it doesn't.
/// What kind of item it is has its own tile (`LookTile`) in colours no state has, so the two never compete.
enum LookState: CaseIterable {
    /// Broken or sent back: changes requested, CI failed, conflicts.
    case fix
    /// Your move: review, answer, triage, a due reminder.
    case turn
    /// Yours, approved and green.
    case ready
    case waiting, quiet, done

    var level: PopupLevel {
        switch self {
        case .fix: .bad
        case .turn: .needsYou
        case .ready: .good
        case .waiting: .waiting
        case .quiet: .neutral
        case .done: .merged
        }
    }

    /// The ring's words, after a count: "3 your turn".
    var words: String {
        switch self {
        case .fix: "to fix"
        case .turn: "your turn"
        case .ready: "ready"
        case .waiting: "with others"
        case .quiet: "quiet"
        case .done: "closed"
        }
    }

    var needsMe: Bool { [.fix, .turn, .ready].contains(self) }

    /// The tile's tooltip, after the kind.
    var sentence: String {
        switch self {
        case .fix: "Needs a fix from you"
        case .turn: "Your turn"
        case .ready: "Ready: you can merge it"
        case .waiting: "Waiting on others"
        case .quiet: "Nothing to do"
        case .done: "Merged or closed"
        }
    }

    init(_ pr: TrackedPR, counting: Set<NeedReason> = Set(NeedReason.counted)) {
        guard pr.state == .open else { self = .done; return }
        switch Attention.needReason(pr, counting: counting) {
        case .changesRequested, .ciFailed, .conflicts: self = .fix
        case .readyToMerge: self = .ready
        case .newComments where Attention.bucket(pr) == .merge: self = .ready  // the approval itself is the unread comment
        case .some: self = .turn
        case nil:
            let others: Set<Bucket> = [.waitingReview, .waitingCI, .waitingMerge, .reviewed]
            self = !pr.muted && !pr.hidden && others.contains(Attention.bucket(pr)) ? .waiting : .quiet
        }
    }
}

extension TrackedPR {
    var kind: PopupKind { isIssue ? .issue : isDiscussion ? .discussion : .pullRequest }
}

extension PopupKind {
    static let pullRequest = PopupKind(word: "Pull request", short: "PR", symbol: PullGlyph.symbol, outline: .circle, hue: PopupTheme.dyn(0x2B3857, 0xEDF2FB),
                                       tile: PopupTheme.dyn(0x2B3857, 0xF2F5FC), tileInk: PopupTheme.dyn(0xFFFFFF, 0x2B3857))
    static let issue = PopupKind(word: "Issue", symbol: "exclamationmark", outline: .square, hue: PopupTheme.dyn(0x96286C, 0xF7B6DB),
                                 tile: PopupTheme.dyn(0xC23B87, 0xD9569A), tileInk: PopupTheme.dyn(0xFFFFFF, 0x14060F))
    static let discussion = PopupKind(word: "Discussion", symbol: "quote.opening", outline: .bubble, hue: PopupTheme.dyn(0x0B6270, 0x8FDDE6),
                                      tile: PopupTheme.dyn(0x0F7A8A, 0x63D2DC), tileInk: PopupTheme.dyn(0xFFFFFF, 0x0E1F2A))
}

/// The outline of an item's tile, by its kind.
struct KindOutline: Shape {
    let outline: PopupKind.Outline

    func path(in r: CGRect) -> Path {
        switch outline {
        case .circle: return Path(ellipseIn: r)
        case .square: return Path(roundedRect: r.insetBy(dx: r.width * 0.035, dy: r.width * 0.035), cornerRadius: r.width * 0.26, style: .continuous)
        case .bubble:
            // A wide rounded bubble with its tail at the lower left.
            let body = CGRect(x: r.minX, y: r.minY + r.height * 0.04, width: r.width, height: r.height * 0.78)
            var tail = Path()
            tail.move(to: CGPoint(x: r.minX + r.width * 0.16, y: body.maxY - r.height * 0.16))
            tail.addLine(to: CGPoint(x: r.minX + r.width * 0.14, y: r.maxY))
            tail.addLine(to: CGPoint(x: r.minX + r.width * 0.52, y: body.maxY - 1))
            tail.closeSubpath()
            return Path(roundedRect: body, cornerRadius: r.width * 0.3, style: .continuous).union(tail)
        }
    }
}

/// An item's tile: what kind it is, by colour, shape and icon; a blue dot while it is unread. Whose turn it is stays with the
/// pills and the ring.
struct LookTile: View {
    let kind: PopupKind
    var size: CGFloat = 28
    var unread = false

    var body: some View {
        KindOutline(outline: kind.outline).fill(kind.tile)
            .frame(width: size, height: size)
            .overlay {
                Group {
                    if kind.symbol == PullGlyph.symbol {
                        PullGlyph().stroke(kind.tileInk, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round))
                            .frame(width: size * 0.46, height: size * 0.5)
                    } else {
                        Image(systemName: kind.symbol).font(.system(size: size * 0.5, weight: .heavy)).foregroundStyle(kind.tileInk)
                    }
                }
                .offset(y: kind.outline == .bubble ? -size * 0.07 : 0)
            }
            .overlay(alignment: .topTrailing) { if unread { UnreadDot() } }
            .accessibilityHidden(true)  // the row says the kind, the state and "New" in words
    }
}

struct UnreadDot: View {
    @Environment(\.popupTheme) private var theme

    var body: some View {
        Circle().fill(theme.primary).frame(width: 9, height: 9)
            .padding(2).background(Circle().fill(theme.surface))
            .offset(x: 4, y: -4)
    }
}

extension TrackedPR {
    /// The open pop-up's pills: the window's chips, and for an item that needs me with no status of its own, why ("Mentioned").
    func pills(counting: Set<NeedReason>) -> [Chip] {
        var pills = chips
        let state = LookState(self, counting: counting)
        guard state.needsMe, let reason = Attention.needReason(self, counting: counting) else { return pills }
        if let lead = Attention.lead(self) {
            if let i = pills.firstIndex(where: { $0.text == lead.text }), pills[i].level == .neutral { pills[i].level = state.level }
        } else if !(reason == .reminder && Attention.reminderDue(self)) {  // "Reminder" is there already
            pills.insert(Chip(text: reason == .waitingReply ? "Reply needed" : reason.panelTitle, symbol: reason.look.symbol, level: state.level), at: 0)
        }
        return pills.map { Chip(text: $0.text.replacingOccurrences(of: " since your review", with: ""), symbol: $0.symbol, tint: $0.tint, level: $0.level) }
    }

    /// A status in fewer words, for a row that shares its line with the agent's button; each form shorter than the one before.
    static func shorter(_ status: String) -> [String] {
        if status.hasPrefix("Requested from ") { return [status.replacingOccurrences(of: "Requested from team ", with: "Team "), "Team"].filter { $0 != status } }
        let what = status.components(separatedBy: " by @")[0]  // who asked is in the row's details
        let bare = [" · ", ": ", " requested"].reduce(what) { $0.components(separatedBy: $1)[0] }
        return [what, bare].filter { $0 != status }.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
    }

    /// The last event's line, unless a pill or the title's age says the same ("CI failed", "carol requested your review").
    func news(_ pills: [Chip]) -> String? {
        guard let last = events.last else { return nil }
        let said: String? = switch last.kind {
        case .reviewRequested, .reviewChangesRequested: "requested by @\(last.actor)"
        case .ciPassed, .ciFailed: "CI "
        case .conflicts: "Conflicts"
        case .readyToMerge: "Ready to merge"
        case .mentioned: NeedReason.mentioned.panelTitle
        case .assigned: NeedReason.assigned.panelTitle
        case .reminder: "Reminder"
        case .issueOpened: "New issue by"
        case .discussionOpened: "New discussion by"
        case .pullOpened: "New pull request by"
        case .newCommits: "Re-review"
        default: nil
        }
        return said.map { word in pills.contains { $0.text.contains(word) } } == true ? nil : last.line
    }
}

enum Look {
    static let theme = PopupTheme.soft
    static func font(_ size: CGFloat, _ weight: Font.Weight = .medium) -> Font { .system(size: size, weight: weight, design: .rounded) }
    static let hero = LinearGradient(colors: [theme.heroTop, theme.heroBottom], startPoint: .top, endPoint: .bottom)
}

/// A pull request: a branch beside a line, an arrow into it, like the app's icon. SF Symbols' own is a smudge at this size.
struct PullGlyph: Shape {
    static let symbol = "arrow.triangle.pull"

    func path(in r: CGRect) -> Path {
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + x * r.width, y: r.minY + y * r.height) }
        let dot = r.height * 0.14
        func ring(_ x: CGFloat, _ y: CGFloat) -> CGRect { CGRect(x: at(x, y).x - dot, y: at(x, y).y - dot, width: 2 * dot, height: 2 * dot) }
        var p = Path()
        p.addEllipse(in: ring(0.15, 0.14))
        p.addEllipse(in: ring(0.15, 0.86))
        p.addEllipse(in: ring(0.85, 0.86))
        p.move(to: at(0.15, 0.3)); p.addLine(to: at(0.15, 0.7))
        p.move(to: at(0.85, 0.7)); p.addLine(to: at(0.85, 0.36))
        p.addQuadCurve(to: at(0.62, 0.14), control: at(0.85, 0.14)); p.addLine(to: at(0.5, 0.14))
        p.move(to: at(0.66, -0.03)); p.addLine(to: at(0.48, 0.14)); p.addLine(to: at(0.66, 0.31))
        return p
    }
}

/// The item's circle: pastel by whose turn it is, a dark icon for its kind, a blue dot while it is unread.
struct LookCircle: View {
    let level: PopupLevel
    let symbol: String
    var size: CGFloat = 28
    var unread = false
    @Environment(\.popupTheme) private var theme

    var body: some View {
        Circle().fill(theme.pastel(level))
            .frame(width: size, height: size)
            .overlay {
                if symbol == PullGlyph.symbol {
                    PullGlyph().stroke(theme.circleInk, style: StrokeStyle(lineWidth: size * 0.075, lineCap: .round, lineJoin: .round))
                        .frame(width: size * 0.46, height: size * 0.5)
                } else {
                    Image(systemName: symbol).font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(theme.circleInk)
                }
            }
            .overlay(alignment: .topTrailing) {
                if unread { UnreadDot() }
            }
            .accessibilityHidden(true)  // the row says the kind, the state and "New" in words
    }
}

/// A pill: icon and words on the state's pale fill. `iconOnly` for a crowded row; the words stay in its tooltip.
struct LookPill: View {
    let text: String
    let symbol: String
    let level: PopupLevel
    var iconOnly = false
    /// Why the item needs me: filled in the state's own pastel, so it is read first.
    var strong = false
    /// The words when `text` is a shorter form of them: its tooltip.
    var full: String?
    @Environment(\.popupTheme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: symbol).font(.system(size: 10, weight: .bold)).accessibilityHidden(!iconOnly).accessibilityLabel(text)
            if !iconOnly { Text(verbatim: text).font(Look.font(11.5)).lineLimit(1) }
        }
        .foregroundStyle(strong ? theme.circleInk : theme.hue(level))
        .padding(.horizontal, iconOnly ? 5 : 8)
        .frame(height: 19)
        .background(Capsule().fill(strong ? theme.pastel(level) : theme.pill(level)))
        .tip(iconOnly || full != nil ? full ?? text : nil)
    }
}

extension View {
    /// The look of every button in the open pop-up. The tooltip is not optional: each button says what it does.
    func look(_ kind: LookButtonStyle.Kind = .quiet, small: Bool = false, tip: String) -> some View { buttonStyle(LookButtonStyle(kind: kind, small: small)).tip(tip) }
}

/// A pill-shaped button: filled in the primary blue, soft, or between them (`tinted`: blue words and edge). `small`: on a closed card.
struct LookButtonStyle: ButtonStyle {
    enum Kind { case quiet, tinted, filled }
    var kind = Kind.quiet
    var small = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorSchemeContrast) private var contrast

    func makeBody(configuration: Configuration) -> some View {
        let edge = contrast == .increased && kind != .filled ? Look.theme.ink : kind == .quiet ? Look.theme.stroke : Look.theme.primary
        configuration.label
            .labelStyle(SmallLabel(small: small))
            .font(Look.font(small ? 11.5 : 12, kind == .quiet ? .semibold : .bold)).lineLimit(1)
            .padding(.horizontal, small ? 9 : 11).frame(height: small ? 22 : 26)
            .foregroundStyle(kind == .filled ? Look.theme.onPrimary : kind == .tinted ? Look.theme.hue(.info) : Look.theme.ink)
            // The edge is a fill under the fill: a stroked capsule draws stray ticks at its ends.
            .background { ZStack { Capsule().fill(edge); Capsule().inset(by: 1).fill(kind == .filled ? Look.theme.primary : kind == .tinted ? Look.theme.pill(.info) : Look.theme.soft) } }
            .opacity(!enabled ? 0.6 : configuration.isPressed ? 0.8 : 1)
            .contentShape(Capsule())
    }

    /// A small button's icon is smaller and closer to its word.
    private struct SmallLabel: LabelStyle {
        let small: Bool

        func makeBody(configuration: Configuration) -> some View {
            if small {
                HStack(spacing: 4) { configuration.icon.font(.system(size: 8.5, weight: .bold)); configuration.title }
            } else {
                Label(configuration)
            }
        }
    }
}

/// How much of what is open needs me, around the app's icon: an arc per state that does, warm first from the top, and an empty
/// track for the rest. When nothing does, the calm states close the ring.
struct LookRing: View {
    let counts: [(state: LookState, count: Int)]
    let size: CGFloat
    @Environment(\.popupTheme) private var theme

    /// Where each arc starts and ends, 0...1, a gap between neighbours; a small share still shows as a short arc.
    static func arcs(_ counts: [Int]) -> [(from: Double, to: Double)] {
        let total = Double(counts.reduce(0, +))
        guard total > 0 else { return [] }
        let gap = counts.count > 1 ? 0.014 : 0, least = 0.03
        let shares = counts.map { max(least, Double($0) / total) }, sum = shares.reduce(0, +)
        var at = 0.0
        return shares.map { share in
            defer { at += share / sum }
            return (at + gap / 2, at + share / sum - gap / 2)
        }
    }

    /// What the arcs show: with something to do, only that.
    static func colored(_ counts: [(state: LookState, count: Int)]) -> [(state: LookState, count: Int)] {
        let mine = counts.filter(\.state.needsMe)
        return mine.isEmpty ? counts : mine
    }

    var body: some View {
        let width = size * 0.11
        let colored = Self.colored(counts), rest = counts.reduce(0) { $0 + $1.count } - colored.reduce(0) { $0 + $1.count }
        ZStack {
            Circle().inset(by: width / 2).stroke(theme.track, lineWidth: width)
            ForEach(Array(zip(colored, Self.arcs(colored.map(\.count) + (rest > 0 ? [rest] : []))).enumerated()), id: \.offset) { _, arc in
                Circle().inset(by: width / 2).trim(from: arc.1.from, to: arc.1.to)
                    .stroke(theme.pastel(arc.0.state.level), lineWidth: width).rotationEffect(.degrees(-90))
            }
            Image(nsImage: PopupSourceTag.iconOverride ?? NSApp.applicationIconImage).resizable().interpolation(.high)
                .frame(width: size * 0.6, height: size * 0.6)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)  // the header says the counts
    }
}

/// Lays its views out left to right, on as many lines as they need.
struct LookFlow: Layout {
    var spacing: CGFloat = 5

    private func frames(_ width: CGFloat, _ subviews: Subviews) -> [CGRect] {
        var at = CGPoint.zero, line: CGFloat = 0
        return subviews.map { view in
            var size = view.sizeThatFits(.unspecified)
            size.width = min(size.width, width)
            if at.x > 0, at.x + size.width > width { (at.x, at.y, line) = (0, at.y + line + spacing, 0) }
            defer { (at.x, line) = (at.x + size.width + spacing, max(line, size.height)) }
            return CGRect(origin: at, size: size)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(proposal.width ?? .greatestFiniteMagnitude, subviews)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, frames(bounds.width, subviews)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(frame.size))
        }
    }
}
