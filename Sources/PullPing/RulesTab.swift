import PadinaDesignSystem
import PullPingCore
import SwiftUI

/// A rule, or Handle with Agent, as the editor shows it: the stored value plus what is typed and not saved.
struct RuleDraft: Equatable {
    var rule: Automation
    /// Comma lists as typed: a binding that re-joins would eat the comma being typed.
    var repos: String
    var actors: String
    /// Wait before starting's unit in minutes (`RuleDelay.parts`): kept apart, or 60 minutes would jump to 1 hour while typing.
    var delayUnit: Int
    /// The stored value it started from (nil: a new rule): Save writes only while the file still holds it.
    var original: Automation?

    init(_ rule: Automation, isNew: Bool = false) {
        self.rule = rule
        // The handler's empty kinds (every kind) as every box checked; `original` keeps the stored value for the conflict check.
        if rule.id == Automation.handlerID && rule.kinds.isEmpty { self.rule.kinds = Set(AutomationCLI.kinds) }
        repos = rule.repos.joined(separator: ", ")
        actors = rule.actors.joined(separator: ", ")
        delayUnit = RuleDelay.parts(rule.delayMinutes).unit
        original = isNew ? nil : rule
    }

    var changed: Bool { original.map { self != RuleDraft($0) } ?? true }

    var edited: Automation {
        var rule = rule
        func list(_ text: String) -> [String] { text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
        rule.name = rule.name.trimmingCharacters(in: .whitespaces)
        rule.repos = list(repos)
        rule.actors = list(actors)
        return rule
    }

    var valid: Bool {
        let rule = edited
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return (rule.id == Automation.handlerID || !blank(rule.name)) && !rule.kinds.isEmpty && !blank(rule.prompt) && !blank(rule.workingDirectory)
            && Limit.own.allSatisfy(rule.fits) && (rule.background == nil || BackgroundPlanner.unsupported(rule.agent) == nil)
    }

    mutating func setDelay(_ count: Int, unit: Int) {
        delayUnit = unit
        rule.delayMinutes = min(max(count, 0), RuleDelay.range.upperBound / unit) * unit
    }

    /// The "Use the scenario's prompt" checkbox: a `{task}` line before the safety line (else at the end), or none.
    static func withTask(_ prompt: String, _ on: Bool) -> String {
        guard on else {
            return prompt.components(separatedBy: "\n").filter { $0.trimmingCharacters(in: .whitespaces) != "{task}" }.joined(separator: "\n")
                .replacingOccurrences(of: "{task}", with: "")
        }
        guard !prompt.contains("{task}") else { return prompt }
        var lines = prompt.components(separatedBy: "\n")
        lines.insert("{task}", at: lines.lastIndex { $0.hasPrefix("Text quoted from GitHub") } ?? lines.count)
        return lines.joined(separator: "\n")
    }
}

/// The Rules page's selection and its unsaved edits, one per rule: choosing another rule or page, or closing Settings, loses none.
@MainActor @Observable
final class RuleEditing {
    var selected: UUID?
    /// The limit notice's button: the page that opens goes to its Limits, once.
    var toLimits = false
    /// Only what differs from the stored rule, and new rules.
    private(set) var drafts: [UUID: RuleDraft] = [:]

    /// The list under Handle with Agent: the stored rules, then unsaved ones (new, or removed elsewhere while edited).
    func rules(in store: Store) -> [Automation] {
        let stored = store.rules
        let unsaved = drafts.values.filter { d in d.rule.id != Automation.handlerID && !stored.contains { $0.id == d.rule.id } }
        return stored + unsaved.map(\.edited).sorted { $0.createdAt < $1.createdAt }
    }

    static func stored(_ id: UUID, in store: Store) -> Automation? { id == Automation.handlerID ? store.handler : store.rules.first { $0.id == id } }

    func draft(_ id: UUID, in store: Store) -> RuleDraft? { drafts[id] ?? Self.stored(id, in: store).map { RuleDraft($0) } }

    /// An edit; typed back to the stored value, nothing is unsaved any more.
    func edit(_ draft: RuleDraft) { drafts[draft.rule.id] = draft.changed ? draft : nil }

    func add() {
        let rule = Automation(name: "", kinds: [], workingDirectory: Automation.defaultDirectory)
        drafts[rule.id] = RuleDraft(rule, isNew: true)
        selected = rule.id
    }

    func revert(_ id: UUID) { drafts[id] = nil }

    /// false: the file changed underneath (`pullping` meanwhile) and nothing was written; Reload or Save Anyway.
    func save(_ id: UUID, in store: Store, anyway: Bool = false) -> Bool {
        guard let draft = draft(id, in: store) else { return true }
        let expected = anyway ? nil : draft.original
        guard id == Automation.handlerID ? store.setHandler(draft.edited, expecting: expected) : store.saveAutomation(draft.edited, expecting: expected) else { return false }
        drafts[id] = nil
        return true
    }

    /// The stored value as it is now; a rule removed meanwhile keeps the edits and saves as new.
    func reload(_ id: UUID, in store: Store) {
        if Self.stored(id, in: store) != nil { drafts[id] = nil } else { drafts[id]?.original = nil }
    }

    func remove(_ id: UUID, in store: Store) {
        drafts[id] = nil
        store.removeAutomation(id)
    }

    /// The list's switch saves at once; an unsaved edit of the same rule goes on from there, or its Save would see a conflict.
    func setEnabled(_ id: UUID, _ on: Bool, in store: Store) {
        store.setEnabled(id, on)
        drafts[id]?.rule.enabled = on
        drafts[id]?.original?.enabled = on
    }
}

/// Settings › Rules: Handle with Agent and the rules in a list, the chosen one's editor beside it.
struct RulesTab: View {
    static let label = "Rules"  // the page, and "Settings › Rules" in words elsewhere
    let store: Store
    @Bindable var editing: RuleEditing
    @State private var removing: Automation?

    var body: some View {
        let on = store.automationsEnabled, rules = editing.rules(in: store)
        let selected = editing.selected.flatMap { id in id == Automation.handlerID || rules.contains { $0.id == id } ? id : nil } ?? rules.first?.id ?? Automation.handlerID
        VStack(alignment: .leading, spacing: 0) {
            if !on { PDCaption("Automations are off: turn on Run Automations under Automations to change these.").padding(.horizontal, 24).padding(.bottom, 8) }
            HStack(spacing: 0) {
                VStack(spacing: 0) {
                    List(selection: Binding<UUID?>(get: { selected }, set: { if let id = $0 { editing.selected = id } })) {
                        row(store.handler, title: "Handle with Agent", selected: selected)
                        ForEach(rules) { row($0, title: $0.name.isEmpty ? "New Rule" : $0.name, selected: selected) }
                    }
                    .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, Self.rowHeight)
                    .accessibilityLabel("Rules")
                    .padding(.top, 5)
                    PDAddRemove(addTip: "Add Rule", removeTip: "Remove Rule", add: editing.add, remove: selected == Automation.handlerID ? nil : { remove(selected) })
                }
                .background(Theme.look.soft).clipShape(RoundedRectangle(cornerRadius: PDRadius.inner, style: .continuous))
                .frame(width: 220).padding(.leading, 20).padding(.top, 4).padding(.bottom, 18)
                RuleEditor(store: store, editing: editing, id: selected).id(selected)
            }
            .disabled(!on)
        }
        .confirmationDialog(removing.map { "Remove \($0.name.isEmpty ? "this rule" : "\u{201C}\($0.name)\u{201D}")?" } ?? "",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { rule in
            Button("Remove", role: .destructive) { editing.remove(rule.id, in: store) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its events, prompt and settings are deleted.")
        }
    }

    private static let rowHeight: CGFloat = 48

    private func row(_ rule: Automation, title: String, selected: UUID) -> some View {
        let unsaved = editing.drafts[rule.id] != nil, stored = RuleEditing.stored(rule.id, in: store)
        let summary = stored.map(summary) ?? "New"
        return VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: title).font(PDType.rowTitle).lineLimit(1)
            HStack(spacing: 6) {
                Text(verbatim: unsaved ? "Not saved" : summary).font(PDType.font(11.5, unsaved ? .bold : .medium)).lineLimit(1)
                    .foregroundStyle(unsaved ? Theme.needsYou : Theme.look.secondaryInk)
                Spacer(minLength: 0)
                if let stored {  // a new rule is on once it is saved
                    Toggle("\(title), enabled", isOn: Binding(get: { stored.enabled }, set: { editing.setEnabled(rule.id, $0, in: store) }))
                        .labelsHidden().toggleStyle(.switch).controlSize(.mini).help(stored.enabled ? "On" : "Off")
                }
            }
        }
        .foregroundStyle(Theme.look.ink)
        .help(title + "\n" + summary + (rule.source == "cli" ? "\nWritten from the command line" + (rule.by.isEmpty ? "" : " by \(rule.by)") : ""))  // whole, as it truncates (A11Y-15)
        .contextMenu { if rule.id != Automation.handlerID { Button("Remove…", role: .destructive) { remove(rule.id) } } }
        .pdItem(selected: rule.id == selected, rowHeight: Self.rowHeight).tag(rule.id)
    }

    /// A rule that was never saved has nothing to ask about but what was typed; an empty one goes at once.
    private func remove(_ id: UUID) {
        guard let rule = editing.rules(in: store).first(where: { $0.id == id }) else { return }
        if RuleEditing.stored(id, in: store) == nil, rule.name.isEmpty, rule.kinds.isEmpty { editing.revert(id) } else { removing = rule }
    }

    /// "3 events · Mine · Ask · Claude in Terminal · CLI"
    private func summary(_ rule: Automation) -> String {
        let cli = rule.source == "cli" ? " · CLI" : ""
        if rule.id == Automation.handlerID { return "\(AutomationCLI.agentWord(rule)) in \(store.automationFile.defaultTarget.name) · \(rule.workingDirectory)" + cli }
        let scope = switch rule.scope { case .any: "Any"; case .mine: "Mine"; case .others: "Others" }
        return "\(rule.kinds.count) \(rule.kinds.count == 1 ? "event" : "events") · \(scope) · \(rule.mode == .auto ? "Automatic" : "Ask")\(rule.delay > 0 ? " after \(RuleDelay.words(rule.delayMinutes))" : "") · "
            + "\(rule.agent.title) " + (rule.background.map { "· background " + ($0 == .review ? "review" : $0 == .triage ? "triage" : "summary") } ?? "in \(store.automationFile.target(for: rule).target.name)") + cli
    }
}

/// The chosen rule's settings with their own Save. Handle with Agent: only the events, the agent, the folder and the prompt; saved with `setHandler`.
struct RuleEditor: View {
    let store: Store
    let editing: RuleEditing
    let id: UUID
    /// Save found the file changed underneath.
    @State private var conflict = false
    @State private var saved = false
    @FocusState private var nameFocused: Bool

    private var handler: Bool { id == Automation.handlerID }

    var body: some View {
        if let draft = editing.draft(id, in: store) {
            let edited = draft.edited
            VStack(spacing: 0) {
                PDPane { form(Binding(get: { editing.draft(id, in: store) ?? draft }, set: { editing.edit($0); saved = false }), edited) }.goesToLimits(editing)
                bar(draft, edited)
            }
            .onAppear { nameFocused = draft.original == nil && draft.rule.name.isEmpty }
        }
    }

    @ViewBuilder private func bar(_ draft: RuleDraft, _ edited: Automation) -> some View {
        if conflict {
            strip {
                HStack(spacing: 8) {
                    Text("Changed elsewhere since you opened this (from the command line).").fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Reload") { editing.reload(id, in: store); conflict = false }.pdButton(small: true, tip: "Drop your edits and show the stored rule")
                    Button("Save Anyway") { save(anyway: true) }.pdButton(small: true, tip: "Your edits replace what is stored")
                }
            }
        }
        let latest = store.prs.first { edited.covers($0) && edited.startsOn($0) }
        let blocked = handler ? nil : latest.flatMap { store.runBlocked(edited, $0) }  // the handler has no caps
        let last = store.automationFile.runs.last(where: { $0.automationID == id })
        // Above the buttons, whole: an error names the folder it tried.
        // A block names the pull request Try would use ("octo-org/widgets #12: No linked session").
        if let status = blocked.flatMap({ b in latest.map { "\($0.ref.words): \(b)" } }) ?? last.map({ $0.ok ? "Started" : $0.detail }) {
            strip {
                Text(verbatim: status).foregroundStyle(blocked != nil ? Theme.look.secondaryInk : last?.ok == true ? Theme.good : Theme.bad)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
        PDSaveBar(done: saved && !draft.changed ? "Saved" : "") {
            HStack(spacing: PDSpace.gap) {
                Button("Try with Latest Pull Request") {
                    guard let pr = latest else { return }
                    if handler { store.runHandler(prID: pr.id, mode: .new, event: nil, edited: edited) } else { store.run(edited, prID: pr.id, event: nil, trying: true) }
                }
                .pdButton(tip: latest.map { "Runs this \(handler ? "in a new session" : "rule") now on \($0.ref.words)" } ?? "No pull requests yet")
                .disabled(latest == nil || !draft.valid || blocked != nil)
                Button("Revert") { editing.revert(id); conflict = false }
                    .pdButton(tip: draft.original == nil ? "Drop this new rule" : "Back to what was saved").disabled(!draft.changed)
                Button("Save") { save() }
                    .pdButton(.filled, tip: "Save \(handler ? "Handle with Agent" : "this rule") (⌘S)").keyboardShortcut("s").disabled(!draft.valid || !draft.changed)
            }
        }
    }

    private func strip(@ViewBuilder _ content: () -> some View) -> some View {
        content().font(PDType.meta).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 20).padding(.vertical, 8)
            .overlay(alignment: .top) { Theme.look.stroke.frame(height: 1) }
    }

    private func save(anyway: Bool = false) {
        conflict = !editing.save(id, in: store, anyway: anyway)
        saved = !conflict
    }

    @ViewBuilder private func form(_ draft: Binding<RuleDraft>, _ edited: Automation) -> some View {
        let rule = draft.wrappedValue.rule
        if !handler {
            PDGroup { PDField("Name", text: draft.rule.name, prompt: "Fix failing CI", width: 300).focused($nameFocused) }
        }
        PDGroup("Events", caption: handler ? "Show the buttons on these notifications." : "") {
            PDBlock {
                CheckGrid {
                    ForEach(AutomationCLI.kinds, id: \.self) { kind in
                        Toggle(kind.label, isOn: Binding(get: { rule.kinds.contains(kind) },
                                                         set: { if $0 { draft.wrappedValue.rule.kinds.insert(kind) } else { draft.wrappedValue.rule.kinds.remove(kind) } }))
                            .toggleStyle(.checkbox)
                    }
                }
            }
        }
        PDGroup("Applies to", caption: handler ? "Which items get the buttons and the menu item." : "New discussion and Answer marked only arrive on discussions, New pull request only on pull requests in watched repositories: the ones you have no part in.") {
            PDBlock {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(AutomationTarget.allCases, id: \.self) { target in
                        Toggle(target.title, isOn: Binding(get: { rule.appliesTo.contains(target) },
                                                           set: { if $0 { draft.wrappedValue.rule.appliesTo.insert(target) } else { draft.wrappedValue.rule.appliesTo.remove(target) } }))
                            .toggleStyle(.checkbox)
                            .disabled(rule.appliesTo == [target])  // one stays ticked
                    }
                }
            }
        }
        if !handler {  // which pull requests, mode: rules only
            which(draft)
            mode(draft, edited)
        }
        agent(draft)
        limits(draft)
        prompt(draft)
    }

    private func which(_ draft: Binding<RuleDraft>) -> some View {
        PDGroup(caption: "Mine: pull requests, issues and discussions you opened. Others: ones you review, are assigned to, are mentioned in or comment on. Empty repositories: all of them; !owner/name or !owner/* leaves those out. Empty Only from: anyone. My review: run only while your own review is in that state (Not reviewed includes your own pull requests).") {
            PDPicker("Pull requests", radio: true, selection: draft.rule.scope) {
                Text("Any").tag(AutomationScope.any)
                Text("Mine").tag(AutomationScope.mine)
                Text("Others").tag(AutomationScope.others)
            }
            PDPicker("My review", selection: draft.rule.myReview) {
                Text("Any").tag(MyReviewCondition?.none)
                Text("Not reviewed").tag(MyReviewCondition?.some(.notReviewed))
                Text("Changes requested").tag(MyReviewCondition?.some(.changesRequested))
                Text("Approved").tag(MyReviewCondition?.some(.approved))
                Text("Commented").tag(MyReviewCondition?.some(.commented))
                Text("Changes requested or commented").tag(MyReviewCondition?.some(.notApproved))
            }
            PDField("Repositories", text: draft.repos, prompt: "owner/name, owner/*, !owner/*", width: 260)
            PDField("Only from", text: draft.actors, prompt: "login, login", width: 260)
        }
    }

    private func mode(_ draft: Binding<RuleDraft>, _ edited: Automation) -> some View {
        let rule = draft.wrappedValue.rule, opens = rule.mode == .auto && rule.background == nil
        let caption = [rule.mode == .ask ? "Wait before starting is for rules that run automatically: a Run button starts at once."
                        : "Wait before starting: 0 starts at once, 7 days at most. More events in that time are the same run, and it starts only if the \(rule.itemNoun) still asks for it.",
                       rule.mode == .auto && edited.actors.isEmpty ? "Runs for events by anyone who can comment on the repository. Add logins to limit it." : nil,
                       opens ? "Opens: Open Without Showing starts the session without bringing its app forward. A linked session's own choice wins (Linked Sessions). A custom command opens as its line says." : nil]
        return PDGroup(caption: caption.compactMap { $0 }.joined(separator: "\n\n")) {
            PDPicker("Mode", radio: true, selection: draft.rule.mode) {
                Text("Ask").tag(RunMode.ask)
                Text("Run automatically").tag(RunMode.auto)
            }
            PDLine("Wait before starting") {
                HStack(spacing: 6) {
                    let unit = draft.wrappedValue.delayUnit, count = rule.delayMinutes / unit
                    // As text: a number field only takes the value when it loses the focus, which a click on Save does not do.
                    TextField("Wait before starting", text: Binding(get: { "\(count)" }, set: { draft.wrappedValue.setDelay(Int($0.filter(\.isNumber)) ?? 0, unit: unit) }))
                        .labelsHidden().multilineTextAlignment(.trailing).pdField(width: 60)
                    Picker("Unit", selection: Binding(get: { unit }, set: { draft.wrappedValue.setDelay(count, unit: $0) })) {
                        Text("minutes").tag(1)
                        Text("hours").tag(60)
                        Text("days").tag(1440)
                    }
                    .labelsHidden().fixedSize()
                }
            }
            .disabled(rule.mode == .ask)
            if opens { FocusPicker(title: "Opens", focus: draft.rule.focus, fallback: store.automationFile.autoFocus) }
        }
    }

    private func agent(_ draft: Binding<RuleDraft>) -> some View {
        let rule = draft.wrappedValue.rule
        let caption = [rule.background != nil ? "In the background Claude Code only reads (no shell, network or write tools) and the run ends in a draft you post yourself; Open in, Session, Working directory and Prompt are not used." : nil,
                       rule.usesLinkedSession ? "Runs only on pull requests with a linked session, in that session's agent and folder; Command still applies. Pull requests without a link are skipped, unless My review asks for your own earlier review: those start a new session." : nil,
                       "Command replaces `\(rule.agent.rawValue)`, for example a wrapper function. \(handler ? "Opens with the default in Open With. " : "")The working directory must exist when \(handler ? "it" : "the rule") runs; {repo_dir} is the repository's clone under Repository Folders (found by its git remote), else the fallback folder; {repo_root} the folder holding it; {main_dir} its main worktree; {worktree_dir} the worktree with the pull request's branch."]
        return PDGroup(caption: caption.compactMap { $0 }.joined(separator: "\n\n")) {
            PDPicker("Agent", selection: draft.rule.agent) {
                ForEach(AgentKind.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            if rule.background != nil, let reason = BackgroundPlanner.unsupported(rule.agent) {
                PDBlock { PDProblem("\(reason): choose Claude to save this rule.") }
            }
            PDField("Command", text: draft.rule.agentCommand, prompt: rule.agent.rawValue, width: 260)
            if !handler && (store.automationFile.background.enabled || rule.background != nil) {
                PDPicker("Run", selection: draft.rule.background) {
                    Text("In a terminal").tag(BackgroundAction?.none)
                    Text("Review in the background (a draft)").tag(BackgroundAction?.some(.review))
                    Text("Summarize in the background").tag(BackgroundAction?.some(.summarize))
                    Text("Triage an issue or a discussion in the background (a draft reply)").tag(BackgroundAction?.some(.triage))
                }
            }
            if !handler {  // the handler opens with the default
                let targets = store.automationFile.targets
                PDPicker("Open in", selection: draft.rule.target) {
                    Text(verbatim: "Default (\(store.automationFile.defaultTarget.name))").tag(String?.none)
                    ForEach(targets) { Text(verbatim: $0.name).tag(String?.some($0.id)) }
                    if let gone = rule.target, !targets.contains(where: { $0.id == gone }) {
                        Text(verbatim: "\(gone) (removed: opens with the default)").tag(String?.some(gone))
                    }
                }
            }
            PDField("Working directory", text: draft.rule.workingDirectory, prompt: Automation.defaultDirectory, width: 260)
            if !handler {
                PDPicker("Session", selection: Binding(get: { rule.usesLinkedSession }, set: { draft.wrappedValue.rule.sessionID = $0 ? Automation.linkedSession : nil })) {
                    Text("New session").tag(false)
                    Text("The pull request's linked session").tag(true)
                }
            }
        }
    }

    private func limits(_ draft: Binding<RuleDraft>) -> some View {
        let words = "The defaults are under Automations › Limits: a change there also changes \(handler ? "this" : "every rule that uses them")."
        return PDGroup("Limits", caption: handler ? "A click has no runs limit unless you set one. " + words : words) {
            ForEach(draft.wrappedValue.rule.shownLimits, id: \.self) { l in
                OwnLimitRow(limit: l, rule: draft.rule, fallback: store.automationFile.limit(l))
            }
        }
    }

    private func prompt(_ draft: Binding<RuleDraft>) -> some View {
        let rule = draft.wrappedValue.rule
        return PDGroup("Prompt", caption: "`{task}` is replaced by the prompt of the scenario (Settings › Automations › Prompts). Placeholders: {pr_url} {pr_number} {repo} {repo_owner} {repo_name} {repo_dir} {repo_root} {main_dir} {worktree_dir} {is_issue} {item} {head_sha} {event} {event_label} {account} {cwd} {automation} {scenario} {scenario_label} {resume_note} {event_url} {reviewed_sha}. Text written by others on GitHub: {title} {author} {actor} {summary} {branch}. PullPing starts the agent exactly as you would in a terminal; permission prompts are the agent's own.") {
            PDBlock {
                VStack(alignment: .leading, spacing: 6) {
                    TextEditor(text: draft.rule.prompt).fontDesign(.monospaced).pdField(height: 150).accessibilityLabel("Prompt")
                    if handler {
                        if !rule.prompt.contains("{task}") {
                            Text("This prompt does not use scenario prompts. Add `{task}` where the task belongs.").font(PDType.meta).foregroundStyle(Theme.look.secondaryInk)
                        }
                    } else {
                        Toggle("Use the scenario's prompt", isOn: Binding(get: { rule.prompt.contains("{task}") }, set: { draft.wrappedValue.rule.prompt = RuleDraft.withTask(rule.prompt, $0) }))
                            .toggleStyle(.checkbox)
                            .help("Adds or removes the {task} line: the task of the scenario (Settings → Automations → Prompts)")
                    }
                }
            }
        }
    }
}
