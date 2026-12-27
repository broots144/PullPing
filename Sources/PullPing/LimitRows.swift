import PadinaDesignSystem
import PullPingCore
import SwiftUI

/// A whole number, typed or stepped, with its unit. `live`: every keystroke is in `value`, also one out of range (the rule editor's
/// draft, whose Save checks it); else a number in the range is stored once the typing stops.
struct NumberField: View {
    let title: String, range: ClosedRange<Int>, unit: String, live: Bool
    @Binding var value: Int
    @State private var text: String
    @FocusState private var focused: Bool

    init(_ title: String, value: Binding<Int>, in range: ClosedRange<Int>, unit: String, live: Bool = false) {
        (self.title, _value, self.range, self.unit, self.live) = (title, value, range, unit, live)
        _text = State(initialValue: "\(value.wrappedValue)")
    }

    var body: some View {
        HStack(spacing: 6) {
            TextField(title, text: $text).labelsHidden().multilineTextAlignment(.trailing).focused($focused).onSubmit(settle).pdField(width: 60)
                .accessibilityLabel(title).accessibilityHint("\(range.lowerBound) to \(range.upperBound)").help("\(range.lowerBound) to \(range.upperBound)")
            Stepper(title, value: $value, in: range).labelsHidden().accessibilityHidden(true)
            if !unit.isEmpty { Text(verbatim: unit) }
        }
        .onChange(of: text) { if live { value = Int(text) ?? 0 } }
        .onChange(of: value) { if Int(text) != value, !(live && focused && text.isEmpty) { text = "\(value)" } }
        .onChange(of: focused) { if !focused { settle() } }
        .task(id: text) {
            guard !live, (try? await Task.sleep(for: .milliseconds(700))) != nil, let n = Int(text), range.contains(n), n != value else { return }
            value = n
        }
    }

    /// The nearest number in the range; nothing typed: back to what was there.
    private func settle() {
        if let n = Int(text) { value = min(max(n, range.lowerBound), range.upperBound) } else if !range.contains(value) { value = range.lowerBound }
        text = "\(value)"
    }
}

/// Settings › Automations: a limit's default.
struct DefaultLimitRow: View {
    let store: Store
    let limit: Limit
    static let cost = "No limit: every matching event starts an agent, and each run uses your agent plan."

    var body: some View {
        let n = store.automationFile.limit(limit), unlimited = n >= Limit.none
        let value = Binding(get: { store.automationFile.limit(limit) }, set: { n in store.mutateAutomationFile { $0.setLimit(limit, n) } })
        PDLine(limit.title(), caption: unlimited ? Self.cost : limit.caption) {
            HStack(spacing: 8) {
                if limit == .maxRunsPerPR {
                    Picker(limit.title(), selection: Binding(get: { unlimited }, set: { value.wrappedValue = $0 ? Limit.none : limit.builtIn })) {
                        Text("At most").tag(false)
                        Text("No limit").tag(true)
                    }
                    .labelsHidden().fixedSize()
                }
                if !unlimited { NumberField(limit.title(), value: value, in: limit.range, unit: limit.unit(n)) }
            }
        }
    }
}

/// The rule editor: the default, or this rule's own number.
struct OwnLimitRow: View {
    let limit: Limit
    @Binding var rule: Automation
    /// The app's default as it is now.
    let fallback: Int

    private enum Choice { case fallback, own, unlimited }

    /// A click on Handle with Agent has no runs limit until it is given one, so there "No limit" is the default.
    private var clicks: Bool { rule.id == Automation.handlerID && limit == .maxRunsPerPR }

    private var choice: Choice { rule.stored(limit).map { $0 >= Limit.none ? .unlimited : .own } ?? (clicks ? .unlimited : .fallback) }

    var body: some View {
        let title = limit.title(rule.itemNoun), choice = choice
        PDLine(title, caption: choice == .unlimited && !clicks ? DefaultLimitRow.cost : limit.caption, problem: rule.fits(limit) ? "" : "\(limit.range.lowerBound) to \(limit.range.upperBound)") {
            HStack(spacing: 8) {
                Picker(title, selection: Binding(get: { choice }, set: { set($0) })) {
                    if !clicks { Text(verbatim: "Use the default (\(limit.words(fallback)))").tag(Choice.fallback) }
                    Text("Own number").tag(Choice.own)
                    if limit == .maxRunsPerPR { Text("No limit").tag(Choice.unlimited) }
                }
                .labelsHidden().fixedSize()
                if choice == .own {
                    NumberField(title, value: Binding(get: { rule.stored(limit) ?? fallback }, set: { rule.setOwn(limit, $0) }), in: limit.range,
                                unit: limit.unit(rule.stored(limit) ?? fallback), live: true)
                }
            }
        }
    }

    private func set(_ choice: Choice) {
        switch choice {
        case .fallback: rule.setOwn(limit, nil)
        case .own: if self.choice != .own { rule.setOwn(limit, fallback >= Limit.none ? limit.builtIn : fallback) }
        case .unlimited: rule.setOwn(limit, clicks ? nil : Limit.none)
        }
    }
}

private extension Limit {
    /// A few words where the name is not enough.
    var caption: String {
        switch self {
        case .hoursWaiting: "Then the run is dropped"
        case .firstReviewMinutes: "A push meanwhile waits for it"
        case .catchUpMinutes: "A commit with no review and no run"
        case .stackQuietMinutes: "Pull requests based on each other get one run"
        case .backgroundStartMinutes: "While PullPing is not running"
        default: ""
        }
    }
}

extension Automation {
    /// The limits that can matter to it as it is now, for the editor. The command line takes all of them.
    var shownLimits: [Limit] {
        let auto = mode == .auto, reviews = auto && Stacks.reviews(self)
        return (id == Automation.handlerID ? Limit.ofHandler : Limit.own).filter { l in
            if stored(l) != nil { return true }  // what is set is seen
            return switch l {
            case .maxRunsPerPR: true
            case .minutesBetweenRuns, .failedStarts: auto
            case .hoursWaiting: background == nil
            case .stackQuietMinutes, .stackMaxMinutes: reviews
            case .firstReviewMinutes: reviews && (myReview == nil || myReview == .notReviewed)
            case .backgroundMinutes: background != nil || id == Automation.handlerID
            default: false
            }
        }
    }
}

extension View {
    /// Scrolls to the page's Limits when `editing.toLimits` asks for it (a group's title is its id).
    func goesToLimits(_ editing: RuleEditing) -> some View {
        ScrollViewReader { reader in
            task(id: editing.toLimits) {
                guard editing.toLimits else { return }
                try? await Task.sleep(for: .milliseconds(150))  // the page is laid out by then
                reader.scrollTo("Limits", anchor: .top)
                editing.toLimits = false
            }
        }
    }
}
