import AppKit
import PadinaDesignSystem
import PullPingCore

/// What an agent can do on an item, or does already: the open pop-up shows it on every card, closed and open. The same choice as
/// Handle with Agent's menu: start, resume the linked (or a found) session, or, instead, the run that waits or goes on.
struct AgentStep {
    enum State: Equatable { case offer, starts, running }
    let state: State
    /// The button's words: "Handle with Agent", "Resume Session", "Run Now". A run that goes on has no button, only `words`.
    let title: String
    /// The button's word on a closed card: "Handle", "Resume".
    let short: String
    /// What goes on, in place of the button on a closed card: "Starts at 14:30", "Agent running". With an offer: how the run the user
    /// clicked last ended, "Agent finished 13:53", beside its button.
    var words: String?
    /// The same on a closed card, where the button stands beside it: "Done 13:53".
    var brief: String?
    /// The same in full, on an open card: "Starts at 14:30 · Review", "Review in Background is running".
    var line: String?
    /// The tooltip: which agent, where, and whether it resumes or starts new.
    let help: String
    var run: (@MainActor () -> Void)?
    var cancel: (@MainActor () -> Void)?
    /// Every other choice (`HandlerMenu`).
    var menu: (@MainActor () -> NSMenu)?

    /// The card's button or state (PadinaDesignSystem).
    var action: PDAction {
        PDAction(title, short: short, symbol: "play.fill", tip: help,
                 state: state == .offer ? nil : .init(words ?? "", line: line, symbol: state == .starts ? "clock" : "apple.terminal"),
                 ended: state == .offer ? words.map { .init($0, line: line, brief: brief, symbol: "checkmark.circle") } : nil,
                 runTip: state == .starts ? "Start it now instead of waiting" : nil,
                 extra: cancel.map { .init("Cancel", tip: "Cancel this run: a new event can start another", run: $0) },
                 menu: menu.map { .init("More agent choices", tip: "More agent choices: new session, without showing it, in the background", make: $0) }, run: run)
    }
}

extension Store {
    /// nil: an agent can't handle it (Handle with Agent is off, or not for this kind of item, or it is only on the watch list) and none runs on it.
    func agentStep(_ pr: TrackedPR) -> AgentStep? {
        let id = pr.id
        var menu: (@MainActor () -> NSMenu)?
        if agentMenuShown(for: pr) {
            menu = { [weak self] in
                guard let self else { return NSMenu() }
                return HandlerMenu.nsMenu(store: self, pr: pr, event: nil, scenario: nil)
            }
        }
        let clicked = clickedRuns[id]
        if let clicked, clicked.goesOn {
            let starting = clicked.phase == .starting
            return AgentStep(state: .running, title: "", short: "", words: starting ? "Starting…" : "Agent running",
                             line: starting ? "Starting \(clicked.name) in \(clicked.place)…" : "\(clicked.name) is running in \(clicked.place)",
                             help: starting ? "PullPing starts it in \(clicked.place); reopening a session takes up to 20 seconds" : "\(clicked.name) is running in \(clicked.place)",
                             menu: starting ? nil : menu)
        }
        if let run = backgroundRun(for: pr), run.status?.isActive == true {
            let what = run.background?.title(discussion: pr.isDiscussion) ?? "A background run"
            return AgentStep(state: .running, title: "", short: "", words: "Agent running", line: "\(what) is \(run.status?.word.lowercased() ?? "running")",
                             help: "\(what) is \(run.status?.word.lowercased() ?? "running"). To cancel it, open the card and use its ⌄ menu", menu: menu)
        }
        if let delivery = automationFile.deliveries.last(where: { d in if case .waiting = d.state { false } else { d.prID == id } }) {
            return AgentStep(state: .running, title: "", short: "", words: "Agent running", line: "\(delivery.ruleName) was sent to its session",
                             help: "\(delivery.ruleName) was sent to its session", menu: menu)
        }
        if let next = delayed(id).first {
            // "Starts at 14:30 · Review", or why it would not start now ("Waits: PullPing is paused · Review").
            let when = next.text.components(separatedBy: " · ").first ?? next.text, starts = when.hasPrefix("Starts")
            return AgentStep(state: .starts, title: "Run Now", short: "Run Now", words: starts ? when : "Waits", line: next.text,
                             help: "\(next.text). Open the card to run it now or cancel it",
                             run: { [weak self] in self?.runDelayed(next.id) }, cancel: { [weak self] in self?.cancelDelayed(next.id) }, menu: menu)
        }
        guard var offer = agentOffer(pr, menu: menu) else { return nil }
        if let ended = clicked?.ended, let clicked {
            (offer.words, offer.brief, offer.line) = (ended, clicked.brief, ended + " · " + clicked.name)
        }
        return offer
    }

    /// What a click would start; a pull request that is only on the watch list offers nothing until
    /// the user started a run on it from its menu.
    private func agentOffer(_ pr: TrackedPR, menu: (@MainActor () -> NSMenu)?) -> AgentStep? {
        guard handlerShown(for: pr), handler.startsOn(pr) || clickedRuns[pr.id] != nil else { return nil }
        let id = pr.id
        let place = automationFile.defaultTarget.name, noun = pr.isPullRequest ? "pull request" : pr.noun
        if let link = link(for: pr) {
            return AgentStep(state: .offer, title: "Resume Session", short: "Resume", help: "Resume the \(link.agent.title) session linked to this \(noun), in \(place)",
                             run: { [weak self] in self?.runHandler(prID: id, mode: .resume, event: nil) }, menu: menu)
        }
        if let found = foundSession(for: pr), found.isWeak {  // that one is in the menu, by its name
            return AgentStep(state: .offer, title: "New Session", short: "New", help: "Start a new \(handler.agent.title) session on this \(noun), in \(place)",
                             run: { [weak self] in self?.runHandler(prID: id, mode: .new, event: nil) }, menu: menu)
        }
        if let found = foundSession(for: pr) {
            return AgentStep(state: .offer, title: "Resume Earlier", short: "Resume", help: "Resume the \(found.agent.title) session found for this \(noun) (\(relativeAge(found.modifiedAt, now: now))), in \(place)",
                             run: { [weak self] in self?.resumeFound(found, prID: id, event: nil) }, menu: menu)
        }
        return AgentStep(state: .offer, title: "Handle with Agent", short: "Handle", help: "Start a new \(handler.agent.title) session on this \(noun), in \(place)",
                         run: { [weak self] in self?.runHandler(prID: id, mode: .handle, event: nil) }, menu: menu)
    }
}
