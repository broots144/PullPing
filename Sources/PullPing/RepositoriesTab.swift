import AppKit
import PadinaDesignSystem
import PullPingCore
import SwiftUI

/// Every repository-level setting on one pane: what is watched and where, how much of it alerts, and the muted repositories.
struct RepositoriesTab: View {
    @Bindable var store: Store
    /// Typed, not added yet: added on Return, Add, when the field loses focus and when Settings closes.
    @State private var adding = ""
    @State private var rejected: [String] = []
    @FocusState private var addingFocused: Bool
    /// Excluded Repositories as typed; parsed and saved the same way (SET-4).
    @State private var excluded: String
    @State private var rejectedExcluded: [String] = []
    @FocusState private var excludedFocused: Bool
    @State private var window: NSWindow?

    init(store: Store) {
        self.store = store
        _excluded = State(initialValue: store.settings.excludedIssueRepos.joined(separator: ", "))
    }

    private var nothingTracked: Bool { !store.settings.trackIssues && !store.settings.trackPullRequests && !store.settings.trackDiscussions }
    /// My repositories have no entry of their own: an account's are `login/*`.
    private var mine: [String] { store.accounts.map { $0.login.lowercased() + "/*" } }

    var body: some View {
        PDPane {
            PDGroup("What to Watch", caption: "Every open one in the repositories below, with one notification when someone opens a new one. What you are part of is tracked anywhere: your pull requests always, your issues with Track Issues. Watched pull requests and discussions you have no part in never need you, and rules and Handle with Agent leave them alone unless you tick them under Applies to. A fine-grained token needs “Discussions: Read”.") {
                PDToggle("Track Issues", isOn: $store.settings.trackIssues)
                    .onChange(of: store.settings.trackIssues) { store.refresh() }  // the next poll adds or drops them
                PDToggle("Track Pull Requests", isOn: $store.settings.trackPullRequests)
                    .onChange(of: store.settings.trackPullRequests) { store.refresh() }
                PDToggle("Track Discussions", isOn: $store.settings.trackDiscussions)
                    .onChange(of: store.settings.trackDiscussions) { store.refresh() }
            }
            watched
            otherLists
            muted
        }
        // `pullping` or an import changed it: the text here is not the user's, so it must not be written back when Settings closes.
        .onChange(of: store.settings.excludedIssueRepos) { _, list in if !excludedFocused { excluded = list.joined(separator: ", ") } }
        // Another page, or Settings closing (red button, ⌘W), ends no editing: commit what was typed.
        .onDisappear(perform: commit)
        .background(WindowReader { window = $0 })
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.willCloseNotification)) { note in
            if let window, note.object as? NSWindow === window { commit() }
        }
    }

    private func commit() {
        add()
        if excluded != store.settings.excludedIssueRepos.joined(separator: ", ") { commitExcluded() }  // the focus may be gone already
    }

    private var watched: some View {
        PDGroup("Watched Repositories", caption: "New Items tells you when someone opens something. Everything also tells you what other people do on it later: the events ticked under Settings › Notifications › Updates, or the repository's own list under Events. Bots stay quiet. A repository's own entry wins over owner/*, and both win over My Repositories. To watch only some of your own, exclude the rest.") {
            Group {
                row(title: "My Repositories", patterns: mine, everything: $store.settings.everythingInMine, on: store.settings.watchOwnedIssues) {
                    Toggle("Watch my repositories", isOn: $store.settings.watchOwnedIssues).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        .onChange(of: store.settings.watchOwnedIssues) { store.refresh() }
                }
                ForEach(store.settings.watchedIssueRepos, id: \.self) { repo in
                    row(title: repo, patterns: [repo], everything: everything(repo), on: true) {
                        Button { remove(repo) } label: { Image(systemName: "minus").frame(height: 10) }
                            .pdButton(small: true, tip: "Stop watching \(repo)").accessibilityLabel(Text(verbatim: "Stop watching \(repo)"))
                    }
                }
                PDField("Add Repository", text: $adding, prompt: "owner/name or owner/*",
                        problem: rejected.isEmpty ? "" : "Not added: \(rejected.joined(separator: ", ")). Use owner/name, or owner/* for every repository of an owner (at most \(IssueWatch.maxRepos)).") {
                    Button("Add", action: add).pdButton(small: true, tip: "Watch this repository (↩)").disabled(adding.trimmingCharacters(in: .whitespaces).isEmpty)
                }
                .focused($addingFocused)
                .onSubmit(add)
                .onChange(of: addingFocused) { if !addingFocused { add() } }
                PDField("Excluded Repositories", text: $excluded, prompt: "owner/name",
                        problem: rejectedExcluded.isEmpty ? "" : "Not excluded: \(rejectedExcluded.joined(separator: ", ")). Use owner/name (at most \(IssueWatch.maxRepos)).", width: 300)
                    .focused($excludedFocused)
                    .onSubmit(commitExcluded)
                    .onChange(of: excludedFocused) { if !excludedFocused { commitExcluded() } }
            }
            .disabled(nothingTracked)
        }
    }

    private func row(title: String, patterns: [String], everything: Binding<Bool>, on: Bool, @ViewBuilder end: () -> some View) -> some View {
        PDLine(title) {
            HStack(spacing: 8) {
                Picker("Notify about", selection: everything) {
                    Text("New Items").tag(false)
                    Text("Everything").tag(true)
                }
                .labelsHidden().frame(width: 118, alignment: .trailing).disabled(!on)
                .accessibilityLabel(Text(verbatim: "Notify about, \(title)"))
                .onChange(of: everything.wrappedValue) { store.applyLevels() }
                EventsButton(store: store, title: title, patterns: patterns).frame(width: 96, alignment: .trailing).disabled(!on)
                end().frame(width: 34, alignment: .trailing)
            }
        }
    }

    /// Lists for repositories without a row above: set with `pullping`, or left from an entry that was removed. They still count.
    @ViewBuilder private var otherLists: some View {
        let shown = Set(store.settings.watchedIssueRepos + mine)
        let others = store.settings.updateKindsByRepo.keys.filter { !shown.contains($0) }.sorted()
        if !others.isEmpty {
            PDGroup("Other Repositories with Their Own Events") {
                ForEach(others, id: \.self) { repo in PDLine(repo) { EventsButton(store: store, title: repo, patterns: [repo]) } }
            }
        }
    }

    private var muted: some View {
        PDGroup("Muted Repositories", caption: "Pull requests and issues in a muted repository stay listed, but never notify, never count and never start automations on their own, new ones included. To mute one, right-click a pull request or issue and choose Mute owner/name. Edit > Undo reverses it.") {
            let muted = store.mutedRepos
            if muted.isEmpty { PDNothing("No Muted Repositories") }
            ForEach(muted, id: \.self) { repo in
                PDLine(repo) {
                    Button("Unmute") { store.setReposMuted([repo], false) }.pdButton(small: true, tip: "Let it notify and count again").accessibilityLabel(Text(verbatim: "Unmute \(repo)"))
                }
            }
        }
    }

    private func everything(_ repo: String) -> Binding<Bool> {
        Binding(get: { store.settings.everythingRepos.contains(repo) }, set: { on in
            store.settings.everythingRepos.removeAll { $0 == repo }
            if on { store.settings.everythingRepos.append(repo) }
        })
    }

    private func remove(_ repo: String) {
        store.settings.watchedIssueRepos.removeAll { $0 == repo }
        store.settings.everythingRepos.removeAll { $0 == repo }
        store.applyLevels()
        store.refresh()
    }

    private func add() {
        guard !adding.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        let parsed = IssueWatch.parse((store.settings.watchedIssueRepos + [adding]).joined(separator: ","))
        rejected = parsed.rejected
        adding = ""
        guard parsed.patterns != store.settings.watchedIssueRepos else { return }
        store.settings.watchedIssueRepos = parsed.patterns
        store.refresh()
    }

    private func commitExcluded() {
        let parsed = IssueWatch.parse(excluded, wildcards: false)
        rejectedExcluded = parsed.rejected
        excluded = parsed.patterns.joined(separator: ", ")
        guard parsed.patterns != store.settings.excludedIssueRepos else { return }
        store.settings.excludedIssueRepos = parsed.patterns
        store.applyLevels()
        store.refresh()
    }
}

/// "Events…": the repository's own Updates checklist (`AppSettings.updateKindsByRepo`), or the common one.
private struct EventsButton: View {
    let store: Store
    let title: String
    let patterns: [String]
    @State private var open = false

    var body: some View {
        Button(own ? "Own Events…" : "Events…") { open = true }
            .pdButton(small: true, tip: "Choose what Everything tells you here")
            .accessibilityLabel(Text(verbatim: "Events, \(title)"))
            .popover(isPresented: $open, arrowEdge: .trailing) { RepoEvents(store: store, title: title, patterns: patterns) }
    }

    private var own: Bool { patterns.contains { store.settings.updateKindsByRepo[$0] != nil } }
}

struct RepoEvents: View {
    let store: Store
    let title: String
    /// More than one: My Repositories with several accounts, changed together.
    let patterns: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: title).font(PDType.title)
            Picker("Events", selection: own) {
                Text("As in Settings › Notifications › Updates").tag(false)
                Text("Its own list").tag(true)
            }
            .pickerStyle(.radioGroup).labelsHidden()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(UpdateGroup.allCases, id: \.self) { group in
                    Toggle(group.title, sources: patterns.flatMap { p in group.kinds.map { ticked(p, $0) } }, isOn: \.self).toggleStyle(.checkbox)
                }
            }
            .padding(.leading, 20)
            .disabled(!own.wrappedValue)
        }
        .font(PDType.font(13)).foregroundStyle(Theme.look.ink).tint(Theme.look.accent)
        .padding(16)
        .frame(width: 320, alignment: .leading)
    }

    private var own: Binding<Bool> {
        Binding(get: { patterns.contains { store.settings.updateKindsByRepo[$0] != nil } }, set: { on in
            // Its own list starts as what applies now, so choosing it changes nothing by itself.
            for p in patterns { store.settings.updateKindsByRepo[p] = on ? store.settings.updateKindsByRepo[p] ?? kinds(p) : nil }
        })
    }

    private func kinds(_ pattern: String) -> Set<EventKind> { store.settings.updates.kinds(for: pattern) }

    private func ticked(_ pattern: String, _ kind: EventKind) -> Binding<Bool> {
        Binding(get: { kinds(pattern).contains(kind) }, set: { on in
            var list = kinds(pattern)
            if on { list.insert(kind) } else { list.remove(kind) }
            store.settings.updateKindsByRepo[pattern] = list
        })
    }
}

/// The window a view is in: a page knows when its own closes.
struct WindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    final class Probe: NSView {
        var found: (NSWindow?) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            let window = window
            DispatchQueue.main.async { [found] in found(window) }  // not while SwiftUI is updating
        }
    }
    func makeNSView(context: Context) -> Probe { let view = Probe(); view.found = found; return view }
    func updateNSView(_ view: Probe, context: Context) {}
}
