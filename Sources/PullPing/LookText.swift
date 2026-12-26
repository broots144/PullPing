import Foundation
import PadinaDesignSystem
import PullPingCore

/// The open pop-up's words: the sentence in its header, the folded lines, and an opened row's details. Pure, plain sentences.
enum LookText {
    /// How things are, in one sentence. `needs` of `open` items need me.
    static func headline(needs: Int, open: Int, accounts: Bool, firstSync: Bool, failed: Bool) -> String {
        if !accounts { return "Welcome!" }
        if open == 0 && firstSync { return failed ? "Nothing loaded yet" : "Getting your pull requests" }
        if needs == 0 && failed { return "Clear, but not all loaded" }
        return PDSentence.needsYou(needs, of: open)
    }

    /// A folded group's one line.
    static func fold(_ title: String, _ count: Int) -> String {
        switch title {
        case "Waiting on Others": "\(count) waiting on others"
        case "Reviewed": "\(count) reviewed by you"
        case "Drafts": "\(count) \(count == 1 ? "draft" : "drafts")"
        default: "\(count) in \(title)"
        }
    }

    /// The chip's words after its count: short, so the filters fit one line.
    static func chip(_ filter: Filter, _ count: Int) -> String {
        switch filter {
        case .needsMe: count == 1 ? "Needs Me" : "Need Me"
        case .reviews where count == 1: "Review"
        case .issues where count == 1: "Issue"
        case .discussions where count == 1: "Discussion"
        case .myPRs: "Mine"
        case .mutedHidden: "Muted"
        default: filter.title
        }
    }

    /// The next step in words ("Review it"); nil when it doesn't need me.
    static func step(_ pr: TrackedPR, counting: Set<NeedReason>) -> String? {
        guard let reason = Attention.needReason(pr, counting: counting) else { return nil }
        let event = pr.events.last ?? PREvent(id: "", prID: pr.id, kind: .comment, actor: "", at: pr.updatedAt, summary: "", url: nil, isOwn: false)
        return PopupText.next(event, reason: reason, pr: pr)
    }

    /// An opened row: what happened last (unless the row says it), who reviews, the checks, the branch. `me`: the account's login, so
    /// my own review reads "You". `agent`: what an agent does or waits for on it.
    static func details(_ pr: TrackedPR, counting: Set<NeedReason>, me: String?, agent: [String], now: Date) -> [PDFact] {
        var out: [PDFact] = []
        func add(_ heading: String, _ lines: [String?]) {
            let lines = lines.compactMap { $0 }.filter { !$0.isEmpty }
            if !lines.isEmpty { out.append(PDFact(heading, lines)) }
        }
        if let last = pr.events.last, case let said = last.excerpt ?? PopupText.excerpt(last.summary), said != nil || pr.news(pr.pills(counting: counting)) != nil {
            add("Latest", ["\(last.line), \(relativeAge(last.at, now: now)).", said.map { "\u{201C}\($0)\u{201D}" }])
        }
        if pr.isPullRequest {
            add("Reviewers", reviewers(pr, me: me))
            add("Checks", [checks(pr)])
            add("Branch", [pr.headRef, pr.state == .open ? branch(pr) : nil])
        } else {
            add(pr.noun.capitalized, ["Opened by \(pr.authorLogin)" + (pr.category.map { " in \($0)" } ?? "") + ".",
                                      pr.answered.map { $0 ? "An answer is marked." : "No answer is marked yet." }])
        }
        if let at = pr.remindAt { add("Reminder", ["Comes back \(Remind.label(at, now: now))."]) }
        add("Agent", agent)
        return out
    }

    private static func reviewers(_ pr: TrackedPR, me: String?) -> [String] {
        let people = pr.reviewers.map { r -> String in
            let mine = r.login == me
            let who = mine ? "You" : r.login
            if r.requested { return "\(who) \(mine ? "have" : "has") not reviewed yet." }
            switch r.state {
            case "APPROVED": return "\(who) approved."
            case "CHANGES_REQUESTED": return "\(who) asked for changes."
            case "DISMISSED": return mine ? "Your review was dismissed." : "\(who)'s review was dismissed."
            default: return "\(who) commented."
            }
        } + pr.requestedTeams.map { "Team \($0) has not reviewed yet." }
        return people.isEmpty ? ["Nobody is asked to review yet."] : Array(people.prefix(4)) + (people.count > 4 ? ["And \(people.count - 4) more."] : [])
    }

    private static func checks(_ pr: TrackedPR) -> String {
        let failed = pr.checks.filter { $0.state == .failure }.map(\.name), passed = pr.checks.filter { $0.state == .success }.count
        let running = pr.checks.filter { $0.state == .pending }.count, all = pr.checks.count
        if !failed.isEmpty { return "\(failed.prefix(3).joined(separator: ", ")) failed. \(passed) of \(all) passed." }
        if running > 0 { return "\(running) \(running == 1 ? "check is" : "checks are") still running." }
        if all > 0 { return all == 1 ? "The one check passed." : "All \(all) checks passed." }
        switch pr.ci {  // no names, only the overall state
        case .success: return "All checks passed."
        case .failure: return "A check failed."
        case .pending: return "Checks are still running."
        case .none: return "No checks."
        }
    }

    private static func branch(_ pr: TrackedPR) -> String? {
        if pr.autoMerge == true { return "GitHub merges it by itself when it is ready." }
        switch pr.mergeState {
        case "CLEAN", "HAS_HOOKS": return "It can be merged."
        case "BLOCKED": return "It can't be merged yet: a review or a check is missing."
        case "BEHIND": return "It is behind the base branch, so it needs an update."
        case "DIRTY": return "It has conflicts with the base branch."
        case "UNSTABLE": return "It can be merged, but a check is not green."
        default: return nil
        }
    }
}
