import PadinaDesignSystem
import PullPingCore
import SwiftUI

// What the app's look (PadinaDesignSystem) says about a pull request, issue or discussion: whose turn it is, its icon, its pills.

extension PDRole {
    /// Whose turn an item is: `.fix` changes requested, CI failed, conflicts; `.turn` review, answer, triage, a due reminder; `.ready`
    /// mine, approved and green.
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

    /// After a count in the header, where the usual word says too little: "5 with others".
    var countWords: String { self == .waiting ? "with others" : self == .done ? "closed" : words }

    /// The tile's tooltip, after the kind.
    var itemSentence: String { self == .ready ? "Ready: you can merge it" : self == .done ? "Merged or closed" : sentence }
}

extension TrackedPR {
    var kind: PDKind { isIssue ? .issue : isDiscussion ? .discussion : .pullRequest }
}

extension PDKind {
    static let pullRequest = PDKind("Pull request", short: "PR", icon: .drawn { PullGlyph().path(in: $0) }, mark: .circle)
    static let issue = PDKind("Issue", icon: "exclamationmark", mark: .square)
    static let discussion = PDKind("Discussion", icon: "quote.opening", mark: .bubble)

    /// The first word of a line under a title. Every kind here has a mark.
    var label: PDKindWord { PDKindWord(word, mark: mark ?? .circle) }
}

extension TrackedPR {
    /// The open pop-up's pills: the window's chips, and for an item that needs me with no status of its own, why ("Mentioned").
    func pills(counting: Set<NeedReason>) -> [Chip] {
        var pills = chips
        let role = PDRole(self, counting: counting)
        guard role.needsYou, let reason = Attention.needReason(self, counting: counting) else { return pills }
        if let lead = Attention.lead(self) {
            if let i = pills.firstIndex(where: { $0.text == lead.text }), pills[i].role == .quiet { pills[i].role = role }
        } else if !(reason == .reminder && Attention.reminderDue(self)) {  // "Reminder" is there already
            pills.insert(Chip(text: reason == .waitingReply ? "Reply needed" : reason.panelTitle, symbol: reason.look.symbol, role: role), at: 0)
        }
        return pills.map { Chip(text: $0.text.replacingOccurrences(of: " since your review", with: ""), symbol: $0.symbol, tint: $0.tint, role: $0.role) }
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

/// A pull request: a branch beside a line, an arrow into it, like the app's icon. SF Symbols' own is a smudge at this size.
struct PullGlyph: Shape {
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
