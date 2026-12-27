import Foundation

/// `pullping rule|hook|run|runs|automations|kinds`: everything Settings → Automations does, for agents. The file is the
/// interface, so it works while the app is not running (a running app is told: `ConfigChange`).
/// Exit status: 0 ok, 1 not found, ambiguous, blocked or failed, 2 usage error.
/// One manual run `pullping run` asked for, past the gates (`AutomationCLI.prepareRun`).
public struct RunRequest: Sendable {
    public var automation: Automation
    public var pr: TrackedPR
    /// "manual:<ISO date>", as the app's Run menu records it.
    public var eventID: String
    public var dryRun: Bool
    public var json: Bool
    /// A new Claude session starts with this id (`LaunchPlanner.newSessionID`); `finishRun` links it to the pull request.
    public var newSessionID: String?
    /// `{repo_dir}` and the other folders (`LaunchPlanner.plan`); `hints`: the linked session's folder.
    public var folders = RepoFolders()
    public var hints: [String] = []
    /// Appended to the run's detail: " (folder gone, resumed in …)".
    public var note = ""
    /// `session resume`: Handle with Agent's Resume Session from the shell.
    public var handoff = false
    /// Where it opens (`AutomationFile.target(for:picked:)`); nil = the automation's own app.
    public var target: LaunchTarget? = nil
    /// false: Resume Without Prompt (`--no-prompt`).
    public var prompt = true
    /// Fills `{task}` (`Scenario.derive`, `--scenario`) with `task`, the text in use.
    public var scenario = Scenario.general
    public var task: String? = nil
    /// `{resume_note}` (`AutomationFile.resumeNote`); nil = the built-in.
    public var resumeNote: String? = nil
    /// Open & Show or Open Without Showing (`--focus`; default `AutomationFile.focus`, the setting an automatic run would use).
    public var focus = OpenFocus.show
    /// The session was open and got the event over its live connection: nothing was started.
    public var delivered = false
    /// `run now`: the event the run waited for.
    public var event: PREvent? = nil
}

public enum AutomationCLI {
    /// `reviewReminder` and `reminder` are PullPing's own (a repeat, Remind Me), never a poll event.
    public static let kinds = EventKind.allCases.filter { ![.reviewReminder, .reminder].contains($0) }

    /// Keep `pullping session set` in it as one unbroken literal (no interpolation): ~/Scripts/pullping-link-pr greps the binary for it.
    public static let help = """
        Usage: pullping <command> [options]

        Everything in Settings → Automations and Rules, from the command line: rules and agent hooks start Claude Code or Codex
        in a terminal when a pull request event arrives. Works while PullPing is not running; a running app applies
        changes at once.

        Commands:
          setup guide|prompt|status|install|uninstall  Let your agent set all of this up with you: setup guide.
          rule add|edit|show|list|enable|disable|rm   Rules: act on events across your pull requests.
          hook add|edit|show|list|enable|disable|rm   Hooks: follow up on one pull request, issue or discussion.
          session set|show|list|rm|find|resume|prune  The agent session linked to a pull request (Resume Session).
          live status|show|test|listen                The live connection to an agent session that is open.
          handler show|set|on|off|run                 The Handle with Agent button on notifications.
          targets list|add|edit|default|rm            Open With: where agent sessions open; the first is the default.
          prompts list|show|set|reset                 The task text of each scenario (review, CI failed, …) and the resume note.
          background status|on|off|set|run|list|cancel  Headless reviews and summaries that end in a draft.
          drafts list|show|discard                    Background run results; you post them in the app, never from here.
          run <id> [--pr <ref>] [--dry-run]           Run a rule or hook now, like the Run Automation menu.
          run now|cancel <id>                         A run its rule still delays (runs --waiting): start it now, or drop it.
          runs [--limit <n> | --all | --waiting]      Recent runs, newest first; --waiting: the ones that start later.
          activity [--since <time>] [--pr <ref>]      What PullPing saw and did: every event, notification and run.
          analytics [--since <time>] [--json]         What you do with pop-ups and how automations run (local only).
          automations status|on|off|focus|folders|repos  The Run Automations switch, automatic-run focus, where {repo_dir} looks.
          kinds                                       The event kinds --on accepts.
          settings list|describe|get|set|reset|path   Every setting, automations' too, e.g. settings set ignoreBots true.
          settings export|import                      All of them with the rules in one file: a copy, or another Mac.
          accounts list|enable|disable                The GitHub accounts PullPing polls (never their tokens).
          dismiss <ref> | undismiss <ref>             Take an item out of Needs Me until something new happens on it.
          pr mute|unmute|snooze|read                  A tracked pull request, issue or discussion, as its menu does.
          repos watch|unwatch                         Watch a repository or owner/*: new items, or --everything there.
          repos mute|unmute|exclude|include           Mute a repository; leave one out of the watched ones.
          launchers                                   The terminal apps --launcher accepts.
          --version                                   PullPing's version.

        From inside a Claude Code session, whenever it creates, reviews or touches a pull request:
          pullping session set --pr <url> --session "$CLAUDE_CODE_SESSION_ID" --agent claude --quiet

        <id> is a unique id prefix of at least 4 characters (see rule list, hook list). Readers and writers take --json:
        the shape automations.json stores. `pullping <command> --help` has the details.

        Automations live in ~/Library/Application Support/PullPing/automations.json (PULLPING_AUTOMATIONS overrides it).
        Not here: tokens and sign-in (Settings → Accounts).
        Exit status: 0 ok, 1 not found, ambiguous, blocked or failed, 2 usage error.
        """

    /// The limits a rule or hook may have for itself, but `--repeat`.
    private static let limitOptions = Limit.own.dropFirst().map { l in
        "  " + "--\(l.option) <n>".padding(toLength: 36, withPad: " ", startingAt: 0)
            + "\(l.title()): \(l.unit(2).isEmpty ? "" : l.unit(2) + ", ")\(l.allowed)" + (Limit.ofHook.contains(l) ? "" : "; rules only")
    }.joined(separator: "\n")

    /// Shared by `rule --help` and `hook --help`.
    static let options = """
        Options for add and edit (edit changes only the ones given; "" clears a list or text):
          --name <text>                       rules: required on add · hooks: default "<repo> #<n> hook"
          --on <kind,…>                       required on add (pullping kinds)
          --prompt <text>                     rules: default the prompt below · hooks: required on add
          --prompt-file <path | ->            the prompt from a file; - reads stdin
          --cwd <dir>                         rules: default {repo_dir}; ~ and placeholders stay as typed
                                              hooks: default the folder the --session Claude session started in, else
                                              the current directory; without --session {repo_dir}
          --scope any|mine|others             rules only; default any
          --applies-to <involved,watched,issues,discussions>
                                              rules only: the kinds of item it runs on. involved: pull requests that
                                              involve you; watched: the ones you only watch (trackPullRequests, you have no
                                              part in them); default involved,issues. A rule never touches discussions or
                                              pull requests you only watch until you add them here
          --repos <owner/name,owner/*,…>      rules only; default every repository. !owner/name or !owner/* leaves those
                                              out: '!octo-org/*' = every repository but octo-org's
          --actors <login,…>                  only events by these logins; default anyone
          --my-review none|changes-requested|approved|commented|not-approved|any
                                              rules only: trigger only while my own review is in this state (none:
                                              not reviewed, or dismissed; pull requests I opened count as none;
                                              not-approved: changes requested or commented); default any
          --ask | --auto                      ask first (a Run button; default) or start at once
          --delay 30m|2h|1d|0                 rules only: wait before starting, up to 7d; 0 (default) = start at once.
                                              Automatic runs only (with --ask there is nothing to wait for). Counted from
                                              the first event; more events in that time are the same run. When it is over
                                              PullPing checks the pull request again and starts only if it still asks for it
                                              (pullping runs --waiting)
          --agent claude|codex                default claude
          --command <exe>                     runs instead of claude/codex (a wrapper or shell function)
          --target <id> | default             where it opens (pullping targets); default: the first target, also after
                                              you change it
          --launcher <id>                     older form of --target: the target with that id or app, created when
                                              there is room (custom: with --custom-command, the target with that exact
                                              line; placeholders {script} {cwd} {title} {prompt_file} {agent_command})
          --custom-command <line>
          --repeat <n> | none | default       successful runs per pull request, 1 to 1000. none: no limit, every matching event
                                              starts an agent, which uses your agent plan. default (a new rule): what
                                              limits.maxRunsPerPR says, 10 unless you change it. A new hook: 1
          Its own numbers for the other limits, each <n> or default (settings describe limits.<name>, for example
          pullping settings set limits.minutesBetweenRuns 5):
        \(limitOptions)
          --pr <url | owner/repo#n>           hooks only; required on add. A discussion only by its URL: owner/repo#n is
                                              the pull request or issue of that number
          --session <id> | linked             hooks: resume this session (Claude Code: $CLAUDE_CODE_SESSION_ID; Codex: the
                                              thread id) and link it to the pull request. linked (rules too): the pull
                                              request's linked session (pullping session), skipped where there is none
                                              (a rule with --my-review other than none starts a new session there).
                                              Without it a new session starts; edit: "" = new session
          --expires <days>                    hooks only, 1 to 365; default limits.hookDays, 14 unless you change it
          --enable | --disable                default enabled
          --by <text>                         who wrote it, shown in Settings; default $CLAUDE_CODE_SESSION_ID
          --background review|summarize|triage|off
                                              rules only: run headless and end in a draft (pullping background), instead
                                              of a session in a terminal (Claude Code only, for now); --target,
                                              --session and --prompt are not used
          --focus show|keep|default           whether its automatic runs bring the session they open to the front (show)
                                              or open it without showing (keep: its app does not come forward); default: the
                                              linked session's choice, else pullping automations focus. A click picks it
                                              on its button. A custom command target always opens as its line says
          --json                              print the saved automation as JSON

        Prompt placeholders: {pr_url} {pr_number} {repo} {repo_owner} {repo_name} {repo_dir} {repo_root} {main_dir}
        {worktree_dir} {is_issue} {item} (pull request, issue or discussion) {head_sha} {event} {event_label} {account}
        {session_id} {cwd} {automation}. Text
        written by others on GitHub (cleaned, shortened; never in --cwd): {title} {author} {actor} {summary} {branch}.
        Prompt only: {task} the scenario's task text (pullping prompts; a prompt without it is used exactly as
        written), {scenario} {scenario_label}, {resume_note} (a sentence on a resume, else empty; pullping prompts set resume),
        {session_life_note} (what to do when a round ends; pullping prompts set sessionLife), {lost_session_name}
        {lost_session_id} {lost_agent} {lost_session_dir} {lost_reason} {lost_transcript} (only when a new session takes
        over; else empty), {event_url} (the
        comment or review, else {pr_url}), {reviewed_sha} (the commit of your last review).
        {repo_dir}: the clone of the repository, found by its git remote under the repository folders (pullping
        automations folders, 3 levels deep; pullping automations repos overrides it), else the first <folder>/<repo
        name>, else the fallback folder. {repo_root}: the repository folder holding it. {main_dir}: its main worktree.
        {worktree_dir}: the worktree with the pull request's branch ({branch}) checked out, else {main_dir}. The
        default prompt of a rule:

        \(Automation.defaultPrompt.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))

        PullPing never adds permission-bypass flags: the agent starts exactly as you would start it in a terminal.
        """

    public static let ruleHelp = """
        Usage: pullping rule <command> [options]

        A rule starts an agent when one of its events arrives on a pull request, issue or (--applies-to) discussion it
        covers: Any, Mine or Others, optionally only some repositories and logins. The same rules as Settings →
        Rules.

        Commands:
          add      --name <text> --on <kind,…> [options]
          edit     <id> [options]
          show     <id> [--json]
          list     [--json]
          enable   <id>, disable <id>
          rm       <id>

        \(options)

        Examples:
          pullping rule add --name "Fix failing CI" --on ciFailed --scope mine --repos 'octo-org/*'
          pullping rule add --name "Triage new issues" --on issueOpened --repos 'octo-org/*'
          pullping rule add --name "New discussions" --on discussionOpened --applies-to discussions
          pullping rule add --name "New pull requests" --on pullOpened --applies-to watched --repos octo-org/widgets
        (issueOpened fires only on issues opened by others, so --scope mine never matches it.)
        """

    public static let hookHelp = """
        Usage: pullping hook <command> [options]

        Attach a follow-up to one pull request, issue or discussion: when one of the chosen events arrives, PullPing opens a
        terminal running your agent (Claude Code or Codex) with the prompt. By default it asks first (a Run button
        on the notification and in the pull request's menu); --auto starts it at once. One run, then the hook is
        removed (--repeat for more); an unused hook expires after 14 days (limits.hookDays).

        Commands:
          add      --pr <url | owner/repo#n> --on <kind,…> (--prompt <text> | --prompt-file <path | ->) [options]
          edit     <id> [options]
          show     <id> [--json]
          list     [--pr <ref>] [--json]
          enable   <id>, disable <id>
          rm       <id> | --pr <ref> --all
          kinds    The event kinds --on accepts.

        \(options)

        Example, from inside a Claude Code session:
          pullping hook add --pr "$(gh pr view --json url -q .url)" --on reviewApproved,reviewChangesRequested,comment \\
            --session "$CLAUDE_CODE_SESSION_ID" --prompt "Review what changed on {pr_url} since my last turn and act on it."
        """

    public static let runHelp = """
        Usage: pullping run <id> [--pr <url | owner/repo#n>] [--scenario <id>] [--focus show|keep] [--dry-run] [--json]
               pullping run now <waiting id> [--scenario <id>] [--focus show|keep] [--dry-run] [--json]
               pullping run cancel <waiting id>

        Runs a rule or hook now on a pull request PullPing tracks, like Run Automation in its menus: Run Automations
        must be on, the automation enabled, and its runs per pull request not used up. A rule needs --pr; a hook runs
        on its own pull request. The run shows in Recent Runs (pullping runs). --dry-run prints the working directory,
        the repository folder and how it was found (override, hint, remote, name or fallback; when a folder
        placeholder is used), terminal title, launch line and prompt, and starts and records nothing. --scenario picks
        the task text for {task} (pullping prompts); default: what the pull request needs from you now. --focus: show
        brings the session to the front, keep opens it without showing; default what an automatic run of it would do.

        now, cancel: a run that its rule's --delay still holds (its id: pullping runs --waiting). now starts it at once, with
        the same checks as above; cancel drops it, and only a new event on the pull request brings one back.
        """

    public static let runsHelp = """
        Usage: pullping runs [--limit <n> | --all | --waiting] [--json]

        Recent runs, newest first: the last 10 (as in Settings), the last <n>, or all of them (the ledger keeps 500).
        --waiting: the runs that have not started because their rule waits first (rule --delay), the next one first: id, pull
        request, rule, when it starts and why it waits. pullping run now|cancel <id> starts or drops one.
        """

    static let analyticsHelp = """
        Usage: pullping analytics [--since <time>] [--json]

        What you do with pop-ups, from the activity log (kept as long as Settings → General → Keep activity for): per reason
        and per event kind, how many showed, how many you acted on (Open, Run, Resume, New Session, Snooze, Mute), ignored
        (closed or hidden on their own) or PullPing took away (handled elsewhere, no longer asks), the top actions and the
        median time to act; runs per automation (ok, failed, not started); main window opens. Local only: nothing leaves
        this Mac, and no titles or comment text are stored. --since as in pullping activity.
        """

    public static let activityHelp = """
        Usage: pullping activity [--limit <n>] [--since <time>] [--pr <url | owner/repo#n>] [--json]

        The activity log, newest first (the last 20, or --limit): every event PullPing saw on a tracked pull request,
        issue or discussion and what it did with it (banner, alert, phone, or not shown and why: your own, notifications off,
        paused, muted, snoozed, off in Settings, a bot), review reminders, and every run it started. A newly tracked pull
        request's earlier history is not logged. --since: an ISO date (2026-11-01 or 2026-11-01T09:00:00Z) or a
        number with m, h or d (30m, 2d). --json prints the entries as stored.

        The log is ~/Library/Application Support/PullPing/activity.jsonl (PULLPING_ACTIVITY overrides it): one JSON
        object per line, kept for 30 days (Settings → General) and at most 5000 entries.
        """

    public static let automationsHelp = """
        Usage: pullping automations status | on | off [--json]
               pullping automations focus [show | keep] [--json]
               pullping automations folders list [--json] | folders add <dir> | folders rm <dir>
               pullping automations fallback [<dir>]
               pullping automations repos list [--json] | repos set <owner/repo> <dir> | repos rm <owner/repo>

        status, on, off: the Run Automations switch in Settings → Automations. Off: no rule or hook starts or offers
        a run, and pullping run refuses. Prints the status: on · 2 rules (1 automatic) · 1 hook · 14 runs, last … OK.

        focus: Settings → Automations → Automatic runs. keep (default): a run that starts on its own opens its
        session without showing it (its app does not come forward); show brings it to the front. Rules,
        hooks (--focus) and linked sessions (session set --focus) can choose their own. Buttons you click open and show,
        unless you click Open Without Showing. Ghostex keeps the new session off-screen; Terminal, iTerm2 and Ghostty open
        the window without bringing the app forward (if that app is already in front, its new window takes the
        keyboard); a custom command opens as its line says. focus alone prints it.

        folders, fallback: Settings → Automations → Repository Folders. {repo_dir}, the default working directory, is
        the clone whose git remote is the repository (owner/repo, any host or SSH alias), whatever its folder is
        called, up to 3 levels below these folders in list order (main worktrees first); else the first
        <folder>/<repo name> that exists (any case); else the fallback folder, so a run never fails only because the
        repository isn't cloned. Default folders: ~/Code; fallback: ~. fallback alone prints it. folders list also
        prints how many clones PullPing finds (--json: each one). PullPing never creates worktrees.

        repos: a folder for one repository that wins over the lookup, for a clone outside these folders.
        """

    public static let sessionHelp = """
        Usage: pullping session set|show|list|rm|find|resume|prune [options]

        A linked session is the agent session that last touched a pull request, issue or discussion: Handle with Agent then offers
        Resume Session, and a rule or hook with --session linked resumes it. One per pull request; the last writer
        wins. PullPing also links every new Claude Code session it starts on a pull request.

        Commands:
          set     --pr <url | owner/repo#n> --session <id> [--agent claude|codex] [--cwd <dir>] [--focus show|keep|default]
                  [--name <text>] [--by <text>] [--quiet] [--json]
          show    --pr <ref> [--json]
          list    [--json]
          rm      --pr <ref>
          find    --pr <ref> [--link] [--days <n>] [--exclude <id>] [--json]
          resume  --pr <ref> [--prompt <text> | --prompt-file <path | -> | --no-prompt] [--target <id>]
                  [--scenario <id>] [--focus show|keep] [--force] [--by <text>] [--json]
          prune   [--older-than <days>] [--dry-run] [--json]

        Options for set:
          --session <id>     Claude Code: $CLAUDE_CODE_SESSION_ID; Codex: the thread id
          --agent            default claude
          --cwd <dir>        where the session resumes; default the folder the Claude Code session was started in (read
                             from its transcript), else the current directory
          --focus            show or keep: whether an automatic run that resumes this session brings it to the front;
                             default (or leaving it out on a new link): the rule's choice. Relinking the same session
                             without --focus keeps its choice
          --name <text>      the session's name, at most 80 characters; with the PullPing plugin it fills itself
          --by <text>        who linked it; default $CLAUDE_CODE_SESSION_ID
          --quiet            print nothing on success

        A Ghostex coordinator session (GHOSTEX_COORDINATOR_ROLE=coordinator) can't link itself (exit 1): it would
        hold the link while its threads do the work. It can still link a thread's session id.

        <ref>: a URL, or owner/repo#n for a pull request or an issue; a discussion only by its URL.
        Works while PullPing is not running and before it tracks the pull request. A link is dropped 30 days after
        it was set, and an hour after a tracked pull request is merged or closed.

        prune: drops the links of pull requests, issues and discussions merged or closed at least --older-than days ago (default:
        settings sessionCleanupDays, 14), looking up on GitHub, with your PullPing accounts, the ones PullPing no longer
        tracks. One no account can look up stays and is listed, as is one whose session is open now.
        --dry-run only lists. The app does the same once a day (settings sessionCleanup, on by default).

        find: which local session last worked on the pull request. Searches your Claude Code transcripts
        ($CLAUDE_CONFIG_DIR and ~/.claude: projects/) and Codex sessions (~/.codex/sessions) for, best first: the
        record Claude writes when a session creates the pull request (pr-link), one PullPing gave the item or that ran a
        command acting on it (worked), a prompt that names its URL or owner/repo#n (asked), a session launched on its
        branch that names the repository (branch), one that only read it or wrote about it (mention). What was written
        before the item was opened does not count, nor do files, command output and lists. Newest first, the last 60 days
        (--days), at most 1.5 GB or 10 s of reading. Prints up to 3 with their transcript path; exit 1 when
        none. --exclude: your own session (default $CLAUDE_CODE_SESSION_ID). --link links the best one (not a mere
        mention) with source found. Reads only; nothing leaves your Mac. Runs whatever Look for earlier sessions says.

        resume: Resume Session from the shell. Hands Handle with Agent's task to the linked session, like the button:
        a session that is open and connected gets it at once, one that is not running is resumed after a second look
        (10 seconds), and one that is open without a live connection is never started twice: "unreachable", exit 1.
        Needs Run Automations and Handle with Agent on, a linked session whose transcript still exists, and PullPing
        tracking the pull request. On an item Handle with Agent does not apply to (pullping handler set --applies-to) it
        works only for a session you or an agent linked, not for one PullPing started. Refuses the calling session itself
        and a second hand-off on the pull request within a minute. --force does nothing any more. --prompt replaces the handler's prompt for this run;
        --no-prompt resumes it with no prompt at all (Resume Without Prompt); --target opens it with another Open
        With target than the default (pullping targets); --scenario picks the task text (pullping prompts; default:
        what the pull request needs from you now); --focus show brings the session to the front, keep opens it without
        showing (default: the link's choice, else pullping automations
        focus); --by (default $CLAUDE_CODE_SESSION_ID) is shown in Recent Runs.
        After a hand-off, say "handed off to session <id>" and stop: never keep editing the same worktree.

        Example, from inside a Claude Code session:
          pullping session set --pr "$(gh pr view --json url -q .url)" --session "$CLAUDE_CODE_SESSION_ID" --agent claude --quiet
          pullping session find --pr https://github.com/octo-org/widgets/pull/12 --link && pullping session resume --pr https://github.com/octo-org/widgets/pull/12
        """

    public static let handlerHelp = """
        Usage: pullping handler show | set [options] | on | off [--json]
               pullping handler run --pr <ref> --dry-run [--new | --resume] [--no-prompt] [--target <id>] [--scenario <id>]
                                    [--focus show|keep] [--json]

        Handle with Agent: a button on the notifications you pick (--on) and an item in the pull request's menu that
        starts your agent on it when you click. With a linked session (pullping session) it becomes Resume Session and New
        Session. It opens with the default Open With target (pullping targets); the pull request's menu offers the others
        and Resume Without Prompt. Off by default; never runs on its own.

        run --dry-run: what a click would start on a pull request PullPing tracks (working directory, launch line, the
        whole prompt), with the same gates; writes and starts nothing. --new / --resume: New Session / Resume Session
        (default: resume when the pull request has a linked session). Without --dry-run it is refused: start real runs
        from the app or with pullping session resume.

        Options for set (only the given ones change; "" clears --command and --custom-command):
          --on <kind,…|all>                   the notifications that show the buttons (pullping kinds; reviewRequested
                                              covers its reminders); default all but ciPassed, newCommits,
                                              conflicts, readyToMerge, convertedToDraft, merged,
                                              closed, retitled, labeled, answered
          --applies-to <involved,issues,discussions>
                                              the kinds of item that get the buttons and the menu item; default
                                              involved,issues (discussions only once you add them)
          --agent claude|codex
          --command <exe>                     runs instead of claude/codex (a wrapper or shell function)
          --launcher <id>                     older form of pullping targets default: makes the target with that id or
                                              app (custom: with --custom-command, that exact line) the default, created
                                              when there is room
          --custom-command <line>
          --cwd <dir>                         default {repo_dir}; ~ and placeholders stay as typed
          --prompt <text> | --prompt-file <path | ->
          --find-sessions on|off              with no linked session, look for an earlier one (pullping session find)
                                              for a notification or the pull request's details; default off
          --repeat <n> | none                 clicks on one pull request that may start or resume an agent, 1 to 1000;
                                              default none
          --hours-waiting <n> | default       hours a click's event waits for its session, 1 to 168
          --background-minutes <n> | default  minutes a background run from the menu may take, 1 to 240
          --by <text>                         who wrote it, shown in Settings; default $CLAUDE_CODE_SESSION_ID

        The default prompt ({task}: the scenario's task text, pullping prompts):

        \(Automation.defaultHandlerPrompt.split(separator: "\n").map { "  " + $0 }.joined(separator: "\n"))
        """

    public static let targetsHelp = """
        Usage: pullping targets list [--json]
               pullping targets add <id> --launcher <id> [--name <text>] [--custom-command <line>] [--first] [--json]
               pullping targets edit <id> [--name <text>] [--launcher <id>] [--custom-command <line>] [--json]
               pullping targets default <id>
               pullping targets rm <id>

        Open With (Settings → Automations): where agent sessions open, at most \(LaunchTarget.maxCount). The first one is the
        default: notification buttons, pullping session resume and rules without --target use it; the pull request's
        menu offers every one.

        Options:
          <id>                       a-z, 0-9 and -, at most 32 characters; what rules (--target) and menus refer to
          --launcher <id>            an installed app (pullping launchers) or custom
          --name <text>              the menu title, at most 40 characters; default the app's name
          --custom-command <line>    custom only: the launch line; placeholders, inserted already quoted: {script} {cwd}
                                     {title} {prompt_file} {agent_command}
          --reuse on|off             from older versions: accepted and ignored
          --first                    add it as the default
          --by <text>                who wrote it, shown in Settings; default $CLAUDE_CODE_SESSION_ID

        default moves a target to the front. rm refuses the last one; rules using it fall back to the default.
        """

    public static let promptsHelp = """
        Usage: pullping prompts list [--json]
               pullping prompts show <scenario> [--json]
               pullping prompts set <scenario> (--text <text> | --file <path | ->)
               pullping prompts reset <scenario>

        Every agent prompt is a frame (the handler's or a rule's prompt) with a {task} line; {task} becomes the task text
        of the run's scenario: what the pull request needs from you (a review, changes requested, CI failed, …). The
        built-in texts explain and propose, then wait for your OK; set replaces one with yours (at most
        \(Scenario.maxTaskLength) characters; the frame keeps the safety line), reset goes back to the built-in. Task texts
        take the prompt placeholders too. Three are notes, not tasks: `resume` is the {resume_note} sentence, which only a
        resumed session gets; `sessionLife` is {session_life_note}, what a session does when a round ends; `takeOver`
        takes the {resume_note} place in a Handle with Another Session run, and may use {lost_session_name}
        {lost_session_id} {lost_agent} {lost_session_dir} {lost_reason} {lost_transcript}.

        Scenarios:
        \(Scenario.allCases.map { "  " + $0.rawValue.padding(toLength: 18, withPad: " ", startingAt: 0) + $0.label }.joined(separator: "\n"))
          resume            Resume note
          sessionLife       Session life note
          takeOver          Take-over note
        """

    public static let setupHelp = """
        Usage: pullping setup guide | prompt | status [--json]
               pullping setup install | uninstall --claude [--print]

        guide: the setup guide for an agent (Claude Code, Codex) that configures PullPing's agent automations with you:
        the questions to ask, the pullping commands for each answer, and how to verify. The copy that matches this
        version of PullPing (also docs/agent-setup.md on GitHub).
        prompt: the text to paste into your agent to start it (Settings → Automations → Copy Setup Prompt).
        status: what is set today, in one snapshot.
        install: adds (or, run again after an update, updates) the Claude Code plugin that ships inside the app, with your
        own `claude`. It keeps a live connection, so events reach sessions that are already open. uninstall removes it.
        --print shows the commands and runs nothing.
        """

    public static let backgroundHelp = """
        Usage: pullping background status | on | off [--json]
               pullping background set --daily-cap <n>
               pullping background run review|summarize|triage --pr <url | owner/repo#n> [--dry-run] [--json]
                 (a discussion: its url)
               pullping background list [--json]
               pullping background cancel <run id>

        Background runs (Settings → Automations → Background Runs; off by default): PullPing starts your agent without a
        terminal on one pull request, issue or discussion, and the run ends in a draft. The agent can only read: PullPing
        fetches the diff and the discussion into the run's folder first, and the agent gets read-only file tools on that
        folder and the repository's folder: no shell, no network, no MCP servers, no write tools. Background runs need Claude Code
        (2.1.248 or later) for now: with Codex as the agent, a run is refused. Nothing is posted to GitHub until you click
        Post in PullPing's draft window: no command posts, and an approval or a change request is never automatic.

        review: others' open pull requests that are not drafts, with the Review requested task (Re-review when you
        reviewed an older commit; pullping prompts). summarize: any pull request. triage: an open issue or
        discussion; ends in a draft reply (the New issue task, on a discussion the Discussion activity one: pullping
        prompts show issueTriage, discussion). At most 2 runs at once (limits.backgroundAtOnce) and 10 waiting
        (limits.backgroundWaiting), at most --daily-cap runs (default 20) in 24 hours, automatic and manual together; a run
        stops after 10 minutes (limits.backgroundMinutes). Change them with pullping settings set.
        Runs use Handle with Agent's agent and command (pullping handler set); a rule with --background uses its own.

        on, off, status: the switch. set --daily-cap: 1 to 1000.
        run: queues the run; PullPing (it must be running) starts it within 30 seconds. --dry-run prints the working
        directory, the run folder, the agent's command line and the whole prompt, and writes and starts nothing.
        list: background runs, newest first. cancel: a queued run at once, a running one within 30 seconds.
        The drafts: pullping drafts.
        """

    public static let draftsHelp = """
        Usage: pullping drafts list [--json]
               pullping drafts show <run id> [--json]
               pullping drafts discard <run id>

        What background runs drafted, kept 7 days: a review (summary, suggested verdict, body), a summary or a reply
        (triage, on an issue or a discussion). Read them here; post a review or a reply only in PullPing's draft
        window (the notification's Review Draft…, or the item's Agent Draft section), where you choose Comment,
        Request changes or Approve (a reply posts as a comment). No command posts. discard deletes one.
        <run id>: a unique prefix of at least 4 characters (pullping drafts list).
        """

    private static let helps = ["rule": ruleHelp, "hook": hookHelp, "run": runHelp, "runs": runsHelp, "automations": automationsHelp,
                                "session": sessionHelp, "handler": handlerHelp, "activity": activityHelp, "targets": targetsHelp,
                                "prompts": promptsHelp, "setup": setupHelp, "background": backgroundHelp, "drafts": draftsHelp,
                                "settings": settingsHelp, "analytics": analyticsHelp, "accounts": accountsHelp, "pr": prHelp, "dismiss": prHelp, "undismiss": prHelp, "repos": reposHelp,
                                "live": LiveCLI.help]

    struct Usage: Error { let message: String }
    struct Failure: Error, LocalizedError { let message: String; var errorDescription: String? { message } }
    struct HelpRequested: Error {}

    /// The binary is both the app and `pullping`: a first argument without a leading `-` (or `--help`, `-h`), or `pullping` alone,
    /// is a command, never a second app instance; no arguments and `-psn_…` / `-NSDocumentRevisionsDebugMode YES` launch the app.
    public static func isCLIInvocation(_ args: [String], program: String) -> Bool {
        guard let first = args.first else { return URL(fileURLWithPath: program).lastPathComponent == "pullping" }
        return !first.hasPrefix("-") || ["--help", "-h", "--version"].contains(first)
    }

    private static let writeOptions = Set(["name", "on", "prompt", "prompt-file", "cwd", "scope", "repos", "actors", "my-review", "agent", "command",
                                                    "launcher", "custom-command", "repeat", "pr", "session", "expires", "by", "target", "background", "applies-to",
                                                    "focus", "delay"] + Limit.own.map(\.option))
    private static let writeFlags: Set<String> = ["ask", "auto", "enable", "disable", "json"]

    /// `args` without the program name: `["rule", "add", …]`, `["runs"]` or `["--help"]`. `run` is `prepareRun` (the app launches).
    /// An unreadable file or a failed save is one stderr line and exit 1 whatever the command printed, also with `--quiet`.
    /// `installed`: whether a launcher's app is installed (the app asks NSWorkspace); `--launcher` takes only those.
    /// `state`: the tracked pull requests, read only when a command needs them (`session find`). `version`: the app's
    /// (`--version`, `setup status`). `prefs`: the app's preferences (`settings`, `accounts`; the app passes `Prefs.domain()`).
    /// `appRunning`: whether PullPing runs, for what `pr` and `repos` say about their queued change.
    public static func run(_ args: [String], store: AutomationStore, env: [String: String], now: Date,
                           installed: @escaping (Launcher) -> Bool = { _ in true },
                           state: () -> TrackedState = { TrackedState() }, version: String = "", prefs: Prefs = .memory(),
                           appRunning: () -> Bool = { false }) -> (output: String, error: String, status: Int32) {
        let result = dispatch(args, store: store, env: env, now: now, installed: installed, state: state, version: version, prefs: prefs,
                              appRunning: appRunning)
        return store.failure.map { ("", "pullping: \($0)", 1) } ?? result
    }

    private static func dispatch(_ args: [String], store: AutomationStore, env: [String: String], now: Date,
                                 installed: @escaping (Launcher) -> Bool, state: () -> TrackedState, version: String, prefs: Prefs,
                                 appRunning: () -> Bool) -> (output: String, error: String, status: Int32) {
        let group = args.first ?? "--help"
        do {
            let command = args.dropFirst().first ?? "--help"
            let rest = Array(args.dropFirst(2))
            switch group {
            case "rule", "hook": return try automations(hook: group == "hook", command, rest, store: store, env: env, now: now, installed: installed)
            case "session": return try session(command, rest, store: store, env: env, now: now, state: state)
            case "live": return try LiveCLI.run(Array(args.dropFirst()), store: store, env: env, now: now)
            case "handler": return (try handler(command, rest, store: store, env: env, now: now, installed: installed), "", 0)
            case "runs": return (try runs(Array(args.dropFirst()), store: store, now: now, state: state), "", 0)
            case "activity": return (try activity(Array(args.dropFirst()), env: env, now: now), "", 0)
            case "analytics": return (try analytics(Array(args.dropFirst()), env: env, now: now), "", 0)
            case "automations": return (try master(command, rest, store: store, env: env), "", 0)
            case "kinds": return (try kindList(Array(args.dropFirst())), "", 0)
            case "launchers": return (try launcherList(Array(args.dropFirst()), installed: installed), "", 0)
            case "targets": return (try targets(command, rest, store: store, env: env, installed: installed), "", 0)
            case "prompts": return (try prompts(command, rest, store: store, env: env), "", 0)
            case "setup": return (try setup(command, rest, store: store, env: env, installed: installed, version: version), "", 0)
            case "background": return (try background(command, rest, store: store, env: env, now: now, state: state), "", 0)
            case "drafts": return (try drafts(command, rest, store: store, env: env, now: now), "", 0)
            case "settings": return try settings(command, rest, prefs: prefs, store: store, env: env, now: now, installed: installed)
            case "accounts": return (try accounts(command, rest, prefs: prefs), "", 0)
            case "dismiss", "undismiss":  // the item is where a command usually is
                return (try queue("pr", group, [command] + rest, prefs: prefs, store: store, env: env, now: now, state: state, appRunning: appRunning), "", 0)
            case "pr", "repos": return (try queue(group, command, rest, prefs: prefs, store: store, env: env, now: now, state: state, appRunning: appRunning), "", 0)
            case "--version", "version": return (version.isEmpty ? "unknown (a development build)" : version, "", 0)
            case "--help", "help", "-h": return (help, "", 0)
            default: throw Usage(message: "unknown command '\(group)'")
            }
        } catch {
            return outcome(error, group: group)
        }
    }

    /// Output, error text and exit status for an error `run` or `prepareRun` threw.
    public static func outcome(_ error: Error, group: String) -> (output: String, error: String, status: Int32) {
        switch error {
        // `session set` promises scripts one stderr line.
        case let usage as Usage where group == "session": ("", "pullping: \(usage.message) (see pullping session --help)", 2)
        case let usage as Usage: ("", "pullping: \(usage.message)\nRun `pullping \(helps[group] == nil ? "" : group + " ")--help` for usage.", 2)
        case let failure as Failure: ("", "pullping: \(failure.message)", 1)
        case is HelpRequested: (helps[group] ?? help, "", 0)
        default: ("", "pullping: \(error.localizedDescription)", 1)
        }
    }

    /// `--key value` options and bare `--flag`s; anything else is positional. `--help` anywhere prints the help.
    static func parse(_ args: [String], options: Set<String>, flags: Set<String>) throws -> (values: [String: String], flags: Set<String>, positional: [String]) {
        var values: [String: String] = [:], set: Set<String> = [], positional: [String] = []
        var i = 0
        while i < args.count {
            let arg = args[i]
            i += 1
            guard arg.hasPrefix("--") else { positional.append(arg); continue }
            let name = String(arg.dropFirst(2))
            if name == "help" { throw HelpRequested() }
            if flags.contains(name) { set.insert(name); continue }
            guard options.contains(name) else { throw Usage(message: "unknown option \(arg)") }
            guard i < args.count else { throw Usage(message: "\(arg) needs a value") }
            values[name] = args[i]
            i += 1
        }
        return (values, set, positional)
    }

    static func noArguments(_ positional: [String]) throws {
        if let extra = positional.first { throw Usage(message: "unexpected argument \(extra)") }
    }

    /// `https://github.com/o/r/pull/12`, `…/issues/12`, `…/discussions/12`, or `o/r#12` (a pull request or an issue). Not an
    /// organization's `/orgs/o/discussions/12`: it doesn't say which repository.
    static func parseRef(_ text: String) -> PRRef? {
        let text = text.trimmingCharacters(in: .whitespaces)
        var repo = "", number: Int?, discussion = false
        if let url = URL(string: text), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme) {
            let parts = url.path.split(separator: "/").map(String.init)
            guard parts.count >= 4, ["pull", "issues", "discussions"].contains(parts[2]), !(parts[0] == "orgs" && parts[2] == "discussions") else { return nil }
            repo = "\(parts[0])/\(parts[1])"
            number = Int(parts[3])
            discussion = parts[2] == "discussions"
        } else if let hash = text.lastIndex(of: "#") {
            repo = String(text[..<hash])
            number = Int(text[text.index(after: hash)...])
        }
        guard let number, number > 0, LaunchPlanner.isValidRepo(repo) else { return nil }
        return PRRef(repo: repo, number: number, discussion: discussion)
    }

    static func ref(_ value: String?) throws -> PRRef? {
        guard let value else { return nil }
        guard let ref = parseRef(value) else { throw Usage(message: "--pr: expected a pull request, issue or discussion URL or owner/repo#number, got \(value)") }
        return ref
    }

    static func list(_ text: String) -> [String] {
        text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Relative to `$PWD`, `~` expanded, `..` resolved.
    static func path(_ raw: String, env: [String: String]) -> String {
        let home = env["HOME"] ?? NSHomeDirectory()
        var path = raw
        if path == "~" { path = home } else if path.hasPrefix("~/") { path = home + path.dropFirst() }
        if !path.hasPrefix("/") { path = (env["PWD"] ?? FileManager.default.currentDirectoryPath) + "/" + path }
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    // MARK: rule / hook

    private static func automations(hook: Bool, _ command: String, _ args: [String], store: AutomationStore, env: [String: String],
                                    now: Date, installed: (Launcher) -> Bool) throws -> (output: String, error: String, status: Int32) {
        let noun = hook ? "hook" : "rule"
        switch command {
        case "add", "edit", "enable", "disable":
            let (parsed, flags, positional) = try parse(["add", "edit"].contains(command) ? args : args + ["--\(command)"],
                                                        options: writeOptions, flags: writeFlags)
            var values = parsed
            try readPromptFile(&values, env: env)
            let saved: Automation
            if command == "add" {
                try noArguments(positional)
                var a = try defaults(values, hook: hook, hookDays: store.load().limit(.hookDays), env: env, now: now)
                try apply(values, flags, to: &a, hook: hook, env: env, now: now, installed: installed)
                saved = try store.mutate { file in
                    Result {
                        try selectTarget(values, for: &a, in: &file)
                        a.defaults = file.limits ?? [:]  // for the line it prints
                        file.automations.append(a)
                        if let link = sessionLink(a, values, env: env, now: now) { file.setLink(link) }
                        return a
                    }
                }.get()
            } else {
                guard positional.count == 1 else { throw Usage(message: "\(command) takes one id prefix") }
                guard !values.isEmpty || !flags.subtracting(["json"]).isEmpty else { throw Usage(message: "edit needs an option to change") }
                saved = try store.mutate { file in
                    Result {
                        var a = try resolve(positional[0], in: file.automations, hook: hook)
                        try apply(values, flags, to: &a, hook: hook, env: env, now: now, installed: installed)  // on a copy: a failed check changes nothing
                        try selectTarget(values, for: &a, in: &file)
                        file.automations[file.automations.firstIndex { $0.id == a.id }!] = a
                        if let link = sessionLink(a, values, env: env, now: now) { file.setLink(link) }
                        return a
                    }
                }.get()
            }
            let output = flags.contains("json") ? try encode(saved) : summary(saved, verb: command == "add" ? "Added" : "Updated", on: values["on"])
            // The rule editor's warning.
            let note = saved.mode == .ask && saved.delayMinutes > 0 ? "note: --delay has no effect until the rule runs automatically (--auto): a Run button starts at once"
                : saved.mode == .auto && saved.actors.isEmpty
                ? "note: \(saved.usesLinkedSession ? "resumes the pull request's linked session" : "runs") for events by anyone who can comment on the repository; add --actors to limit it" : ""
            let alone = kinds.filter { [.discussionOpened, .answered].contains($0) && saved.kinds.contains($0) }.map(\.rawValue)
            let never = saved.isHook || saved.appliesTo.contains(.discussions) || alone.isEmpty ? ""
                : "note: \(alone.joined(separator: " and ")) only \(alone.count == 1 ? "arrives" : "arrive") on discussions, which this rule does not apply to (--applies-to discussions)"
            let unseen = saved.isHook || saved.appliesTo.contains(.watched) || !saved.kinds.contains(.pullOpened) ? ""
                : "note: pullOpened only arrives on pull requests you only watch, which this rule does not apply to (--applies-to watched)"
            return (output, [note, never, unseen].filter { !$0.isEmpty }.joined(separator: "\n"), 0)
        case "show":
            let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
            guard positional.count == 1 else { throw Usage(message: "show takes one id prefix") }
            let a = try resolve(positional[0], in: store.load().automations, hook: hook)
            return (flags.contains("json") ? try encode(a) : show(a), "", 0)
        case "list":
            let (values, flags, positional) = try parse(args, options: hook ? ["pr"] : [], flags: ["json"])
            try noArguments(positional)
            let filter = try ref(values["pr"])
            let items = store.load().automations.filter { a in
                guard a.isHook == hook else { return false }
                return filter.map { f in a.pr?.matches(f) ?? false } ?? true
            }
            if flags.contains("json") { return (try encode(items), "", 0) }
            guard !items.isEmpty else { return ("No \(noun)s.", "", 0) }
            return (items.map(row).joined(separator: "\n"), "", 0)
        case "rm":
            return (try remove(args, hook: hook, store: store), "", 0)
        case "kinds" where hook:
            return (try kindList(args), "", 0)
        case "--help", "help":
            throw HelpRequested()
        default:
            throw Usage(message: "unknown \(noun) command \(command)")
        }
    }

    /// `--prompt-file` becomes `--prompt`; read before the lock: stdin may take its time.
    private static func readPromptFile(_ values: inout [String: String], env: [String: String]) throws {
        guard let file = values.removeValue(forKey: "prompt-file") else { return }
        guard values["prompt"] == nil else { throw Usage(message: "use --prompt or --prompt-file, not both") }
        values["prompt"] = try contents(file, option: "--prompt-file", env: env)
    }

    /// A file's text, relative to `$PWD`; `-` reads stdin.
    static func contents(_ file: String, option: String, env: [String: String]) throws -> String {
        let data = file == "-" ? FileHandle.standardInput.readDataToEndOfFile() : FileManager.default.contents(atPath: path(file, env: env))
        guard let data, let text = String(data: data, encoding: .utf8) else { throw Usage(message: "can't read \(option) \(file)") }
        return text
    }

    /// `--target <id | default>`, or the older `--launcher` (`--custom-command` alone on a custom one): the target with that id
    /// or app (custom: that exact line), created when there is room. `handler`: that target becomes the default instead.
    /// Checks everything before it changes `file`; then sets the target's app on `a`, as a save mirrors it.
    static func selectTarget(_ values: [String: String], for a: inout Automation, in file: inout AutomationFile, handler: Bool = false) throws {
        if let id = values["target"] {
            guard values["launcher"] == nil else { throw Usage(message: "use --target or --launcher, not both") }
            guard id == "default" || file.targets.contains(where: { $0.id == id }) else {
                throw Usage(message: "--target \(id): no such target (pullping targets list)")
            }
            a.target = id == "default" ? nil : id
        } else if values["launcher"] != nil || (values["custom-command"] != nil && a.launcher == .custom) {
            // `apply` set and checked `a.launcher` / `a.customCommand`.
            func line(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
            let match = a.launcher == .custom
                ? file.targets.first { $0.launcher == .custom && line($0.customCommand) == line(a.customCommand) }
                : file.targets.first { $0.id == a.launcher.rawValue } ?? file.targets.first { $0.launcher == a.launcher }
            var id = match?.id
            if id == nil {
                guard file.targets.count < LaunchTarget.maxCount else {
                    throw Usage(message: "--launcher: there are already \(LaunchTarget.maxCount) targets; pick one with --target, or remove one (pullping targets)")
                }
                var t = file.newTarget(a.launcher, customCommand: a.customCommand)
                (t.source, t.by) = ("cli", a.by)
                file.targets.append(t)
                id = t.id
            }
            if handler { file.makeDefault(id!) } else { a.target = id }
        }
        let t = file.target(for: a).target
        (a.launcher, a.customCommand) = (t.launcher, t.customCommand)
    }

    /// `hook add|edit --session <id>` also links the session to the hook's pull request, in the hook's folder (never a Ghostex
    /// coordinator linking itself: the hook is kept, the link is not).
    private static func sessionLink(_ a: Automation, _ values: [String: String], env: [String: String], now: Date) -> SessionLink? {
        guard values["session"] != nil, let pr = a.pr, let id = a.sessionID, !a.usesLinkedSession, !coordinatorSelfLink(id, env: env) else { return nil }
        return SessionLink(pr: pr, agent: a.agent, sessionID: id, cwd: a.workingDirectory, setAt: now, source: "cli", by: a.by)
    }

    /// What `add` starts from (the rule editor's new rule, or a hook's defaults), after checking what add requires.
    private static func defaults(_ values: [String: String], hook: Bool, hookDays: Int, env: [String: String], now: Date) throws -> Automation {
        for key in hook ? ["pr", "on", "prompt"] : ["name", "on"] where values[key] == nil {
            throw Usage(message: key == "prompt" ? "--prompt or --prompt-file is required" : key == "on" ? "--on is required (see pullping kinds)" : "--\(key) is required")
        }
        var a = Automation(name: "", kinds: [], workingDirectory: Automation.defaultDirectory, createdAt: now)
        guard hook, let pr = try ref(values["pr"]) else { return a }
        if values["session"] == "" {
            throw Usage(message: "--session is empty ($CLAUDE_CODE_SESSION_ID is set only inside Claude Code); leave it out for a new session")
        }
        a.name = "\(pr.words) hook"
        a.maxRunsPerPR = 1
        a.expiresAt = now.addingTimeInterval(Double(hookDays) * 86_400)
        // Resuming needs the session's folder (`apply` looks it up; else here); a new session runs in the repository's folder.
        if values["cwd"] == nil, let session = values["session"], session != Automation.linkedSession {
            a.workingDirectory = try directory(env["PWD"] ?? FileManager.default.currentDirectoryPath, hook: true, env: env)
        }
        return a
    }

    /// Sets the given options on `a` and checks the result like the rule editor's Save. Every write is the CLI's: `source`, `by`,
    /// and a due notice when this write makes the automation run automatically.
    static func apply(_ values: [String: String], _ flags: Set<String>, to a: inout Automation, hook: Bool, env: [String: String], now: Date,
                      installed: (Launcher) -> Bool = { _ in true }) throws {
        let wasAutomatic = a.mode == .auto && a.enabled
        if let other = (hook ? ["scope", "applies-to", "repos", "my-review"] : ["pr", "expires"]).first(where: { values[$0] != nil }) {
            throw Usage(message: hook ? "--\(other) is for rules only: a hook matches its one pull request"
                                      : other == "expires" ? "--expires is for hooks only: rules don't expire" : "--\(other) is for hooks only")
        }
        if hook && values["delay"] != nil { throw Usage(message: "--delay is for rules only: a hook starts at once") }
        if hook && values["background"] != nil { throw Usage(message: "--background is for rules only: a hook always opens a session") }
        if !hook, let session = values["session"], !["", Automation.linkedSession].contains(session) {
            throw Usage(message: "--session on a rule can only be linked (the pull request's linked session): a rule covers many pull requests")
        }
        for (one, two) in [("ask", "auto"), ("enable", "disable")] where flags.contains(one) && flags.contains(two) {
            throw Usage(message: "use --\(one) or --\(two), not both")
        }
        if let name = values["name"] { a.name = PromptTemplate.clean(name, max: 200) }
        if let on = values["on"] { a.kinds = try a.id == Automation.handlerID && on == "all" ? [] : kindSet(on) }  // the handler's [] = every kind
        if let prompt = values["prompt"] { a.prompt = prompt }
        if let cwd = values["cwd"] { a.workingDirectory = try directory(cwd, hook: hook, env: env) }
        if let scope = values["scope"] { a.scope = try choice(scope, "--scope") }
        if let targets = values["applies-to"] {
            let names = list(targets)
            guard !names.isEmpty else { throw Usage(message: "--applies-to needs at least one of involved, watched, issues or discussions") }
            a.appliesTo = Set(try names.map { raw in
                guard let target = AutomationTarget(rawValue: raw) else { throw Usage(message: "--applies-to must be involved, watched, issues or discussions (comma separated), got \(raw)") }
                return target
            })
        }
        if let review = values["my-review"] {
            guard review == "any" || MyReviewCondition(rawValue: review) != nil else {
                throw Usage(message: "--my-review must be none, changes-requested, approved, commented, not-approved or any")
            }
            a.myReview = MyReviewCondition(rawValue: review)  // any: nil
        }
        if let repos = values["repos"] {
            a.repos = list(repos)
            if let bad = a.repos.first(where: { $0.wholeMatch(of: #/!?[A-Za-z0-9_.-]+\/([A-Za-z0-9_.-]+|\*)/#) == nil }) {
                throw Usage(message: "--repos: expected owner/name, owner/* or either with a leading ! (leave out), got \(bad)")
            }
        }
        if let actors = values["actors"] { a.actors = list(actors) }
        if flags.contains("ask") { a.mode = .ask }
        if flags.contains("auto") { a.mode = .auto }
        if let raw = values["delay"] {
            guard let minutes = RuleDelay.parse(raw) else { throw Usage(message: "--delay must be a number with m, h or d, at most 7d (30m, 2h, 1d), or 0 for no wait") }
            a.delayMinutes = minutes
        }
        if let agent = values["agent"] { a.agent = try choice(agent, "--agent") }
        if let command = values["command"] { a.agentCommand = command }
        if let launcher = values["launcher"] {
            a.launcher = try choice(launcher, "--launcher")
            guard installed(a.launcher) else { throw Usage(message: "--launcher \(launcher): \(a.launcher.title) is not installed (see pullping launchers)") }
        }
        if let custom = values["custom-command"] { a.customCommand = custom }
        for l in Limit.own {
            guard let raw = values[l.option] else { continue }
            if hook && !Limit.ofHook.contains(l) { throw Usage(message: "--\(l.option) is for rules only: a hook \(l == .backgroundMinutes ? "always opens a session" : "is never a first review")") }
            guard raw == "default" || l.parse(raw) != nil else { throw Usage(message: "--\(l.option) must be \(l.allowed) or default") }
            a.setOwn(l, l.parse(raw))
        }
        if let pr = try ref(values["pr"]) { a.pr = pr }
        if let session = values["session"] {
            guard session.isEmpty || LaunchPlanner.isValidSessionID(session) else {
                throw Usage(message: "--session may only contain letters, digits, '.', '_' and '-' (at most 128)")
            }
            a.sessionID = session.isEmpty ? nil : session
            // `claude --resume` finds a session only from the folder it was started in.
            if hook, values["cwd"] == nil, a.agent == .claude, !session.isEmpty, !a.usesLinkedSession,
               let found = ClaudeSessions.launchDirectory(sessionID: session, env: env), let dir = try? directory(found, hook: true, env: env) {
                a.workingDirectory = dir
            }
        }
        if let raw = values["expires"] {
            guard let days = Int(raw), (1...365).contains(days) else { throw Usage(message: "--expires must be 1 to 365 days") }
            a.expiresAt = now.addingTimeInterval(Double(days) * 86_400)
        }
        if let raw = values["background"] {
            guard raw == "off" || BackgroundAction(rawValue: raw) != nil else { throw Usage(message: "--background must be review, summarize, triage or off") }
            a.background = BackgroundAction(rawValue: raw)
        }
        if let raw = values["focus"] { a.focus = try focusChoice(raw, allowDefault: true) }
        if flags.contains("enable") { a.enabled = true }
        if flags.contains("disable") { a.enabled = false }
        func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        if blank(a.name) { throw Usage(message: "the name is empty") }
        if blank(a.prompt) { throw Usage(message: "the prompt is empty") }
        if a.launcher == .custom && blank(a.customCommand) { throw Usage(message: "--launcher custom needs --custom-command") }
        if a.background != nil, let reason = BackgroundPlanner.unsupported(a.agent) { throw Usage(message: "\(reason): --background needs --agent claude") }
        if wasAutomatic && a.source != "cli" { a.autoNoticeAt = a.autoNoticeAt ?? now }  // made automatic in Settings: no CLI notice
        a.source = "cli"
        a.by = PromptTemplate.clean(values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64)
        if !wasAutomatic && a.mode == .auto && a.enabled { a.autoNoticeAt = nil }
    }

    /// `--focus show|keep` (and `default` = nil where a setting falls back to the next one).
    static func focusChoice(_ raw: String, allowDefault: Bool) throws -> OpenFocus? {
        if allowDefault && raw == "default" { return nil }
        guard let focus = OpenFocus(rawValue: raw) else { throw Usage(message: "--focus must be show or keep" + (allowDefault ? " (or default)" : "")) }
        return focus
    }

    /// "keep (Open Without Showing)".
    static func focusWord(_ focus: OpenFocus) -> String { "\(focus.rawValue) (\(focus.title))" }

    private static func kindSet(_ text: String) throws -> Set<EventKind> {
        let names = list(text)
        guard !names.isEmpty else { throw Usage(message: "--on needs at least one kind (see pullping kinds)") }
        return Set(try names.map { raw in
            guard let kind = EventKind(rawValue: raw), kinds.contains(kind) else { throw Usage(message: "unknown event kind \(raw) (see pullping kinds)") }
            return kind
        })
    }

    private static func choice<T: CaseIterable & RawRepresentable>(_ raw: String, _ option: String) throws -> T where T.RawValue == String {
        guard let value = T(rawValue: raw) else {
            let names = T.allCases.map(\.rawValue)
            throw Usage(message: "\(option) must be \(names.dropLast().joined(separator: ", ")) or \(names.last!)")
        }
        return value
    }

    /// Hooks: resolved against `$PWD`. Rules: `/…`, `~…` and anything with a placeholder stay as typed (as in the rule editor),
    /// the rest resolves against `$PWD`. Without a placeholder it must be a folder PullPing can start the agent in.
    private static func directory(_ raw: String, hook: Bool, env: [String: String]) throws -> String {
        if !hook && raw.contains("{") { return raw }
        let path = !hook && (raw.hasPrefix("/") || raw.hasPrefix("~")) ? raw : path(raw, env: env)
        guard (try? LaunchPlanner.directory(path, home: env["HOME"] ?? NSHomeDirectory())) != nil else {
            throw Usage(message: "--cwd is not an existing directory: \(path)")
        }
        return path
    }

    /// A unique id prefix (at least 4 characters, any case) among hooks (`hook` true), rules (false) or both (nil).
    static func resolve(_ prefix: String, in automations: [Automation], hook: Bool?) throws -> Automation {
        let noun = hook.map { $0 ? "hook" : "rule" } ?? "automation"
        guard prefix.count >= 4 else { throw Usage(message: "the id prefix needs at least 4 characters") }
        let found = automations.filter { a in (hook.map { $0 == a.isHook } ?? true) && a.id.uuidString.lowercased().hasPrefix(prefix.lowercased()) }
        guard !found.isEmpty else { throw Failure(message: "no \(noun) matches \(prefix)") }
        guard found.count == 1 else { throw Failure(message: "\(prefix) matches \(found.count) \(noun)s; use more characters") }
        return found[0]
    }

    private static func remove(_ args: [String], hook: Bool, store: AutomationStore) throws -> String {
        let (values, flags, positional) = try parse(args, options: hook ? ["pr"] : [], flags: hook ? ["all"] : [])
        if let pr = try ref(values["pr"]) {
            guard flags.contains("all"), positional.isEmpty else { throw Usage(message: "rm --pr needs --all, and no id") }
            let count = store.mutate { file -> Int in
                let before = file.automations.count
                file.automations.removeAll { $0.pr?.matches(pr) ?? false }
                return before - file.automations.count
            }
            return "Removed \(count) \(count == 1 ? "hook" : "hooks") on \(pr.words)."
        }
        guard positional.count == 1, !flags.contains("all") else { throw Usage(message: hook ? "rm takes one id prefix, or --pr <ref> --all" : "rm takes one id prefix") }
        let removed = try store.mutate { file in
            Result {
                let a = try resolve(positional[0], in: file.automations, hook: hook)
                file.automations.removeAll { $0.id == a.id }
                return a
            }
        }.get()
        guard let pr = removed.pr else { return "Removed rule \(shortID(removed)) (\(removed.name))." }
        return "Removed hook \(shortID(removed)) on \(pr.words)."
    }

    // MARK: Output

    private static func encode(_ value: some Encodable) throws -> String { String(decoding: try AutomationStore.encoder.encode(value), as: UTF8.self) }

    static func json(_ object: Any) -> String {
        String(decoding: (try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])) ?? Data(), as: UTF8.self)
    }

    private static func kindNames(_ a: Automation) -> [String] { kinds.filter(a.kinds.contains).map(\.rawValue) }

    /// "involved,issues": a rule's or the handler's targets in fixed order.
    private static func targetNames(_ a: Automation) -> String { AutomationTarget.allCases.filter(a.appliesTo.contains).map(\.rawValue).joined(separator: ",") }

    /// One line per automation, two-space separated.
    private static func row(_ a: Automation) -> String {
        let tail = [a.enabled ? "on" : "off", a.source.isEmpty ? "-" : a.source]
        if let pr = a.pr {
            return ([shortID(a), pr.words, kindNames(a).joined(separator: ","), agentWord(a), sessionWord(a), a.mode.rawValue,
                     a.expiresAt.map { "expires \($0.formatted(.iso8601.year().month().day()))" } ?? ""] + tail).joined(separator: "  ")
        }
        return ([shortID(a), a.name, kindNames(a).joined(separator: ","), a.scope.rawValue + (a.appliesTo == Automation.defaultTargets ? "" : " " + targetNames(a)), a.repos.isEmpty ? "all" : a.repos.joined(separator: ","),
                 a.mode.rawValue, agentWord(a), sessionWord(a), a.background.map { "background \($0.rawValue)" } ?? a.launcher.title, a.limit(.maxRunsPerPR) >= Limit.none ? "no limit" : "\(a.limit(.maxRunsPerPR))/pr" + (a.own(.maxRunsPerPR) == nil ? " (default)" : "")]
                 + (a.delayMinutes > 0 ? ["delay \(RuleDelay.short(a.delayMinutes))"] : []) + tail).joined(separator: "  ")
    }

    /// `key  value` lines in field order (then `extra`), then the prompt indented.
    private static func show(_ a: Automation, extra: [(String, String)] = []) -> String {
        let focus: String = a.focus.map(focusWord) ?? "default"
        let fields: [(String, String)] = [
            ("id", a.id.uuidString.lowercased()), ("name", a.name), ("enabled", a.enabled ? "on" : "off"), ("kinds", a.kinds.isEmpty && a.id == Automation.handlerID ? "all" : kindNames(a).joined(separator: ",")),
            ("scope", a.scope.rawValue), ("applies to", a.isHook ? "" : targetNames(a)), ("repos", a.repos.joined(separator: ",")), ("actors", a.actors.joined(separator: ",")),
            ("my review", a.myReview?.rawValue ?? "any"), ("mode", a.mode.rawValue), ("agent", a.agent.rawValue), ("command", a.agentCommand), ("target", a.target ?? "default"),
            ("launcher", a.launcher.rawValue), ("custom command", a.customCommand), ("cwd", a.workingDirectory),             ("pr", a.pr?.text ?? ""), ("session", a.sessionID ?? ""), ("expires", a.expiresAt?.ISO8601Format() ?? ""),
            ("focus", focus), ("source", a.source), ("by", a.by), ("created", a.createdAt.ISO8601Format()),
        ]
        let limits = (a.id == Automation.handlerID ? Limit.ofHandler : a.isHook ? Limit.ofHook : Limit.own).map { l in
            ("\(l.rawValue)", l.words(a.limit(l)) + (a.own(l) == nil ? " (default)" : ""))
        }
        let rows = fields + limits + (a.isHook || a.id == Automation.handlerID ? [] : [("delay", RuleDelay.short(a.delayMinutes))]) + (a.background.map { [("background", $0.rawValue)] } ?? []) + extra
        return (table(rows) + ["prompt:"] + a.prompt.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }).joined(separator: "\n")
    }

    private static func table(_ rows: [(String, String)]) -> [String] {
        rows.map { key, value in (key.padding(toLength: max(16, key.count + 2), withPad: " ", startingAt: 0) + value).trimmingCharacters(in: .whitespaces) }
    }

    /// "3 runs", "10 runs (the default)", "no limit on runs".
    private static func runWords(_ a: Automation) -> String {
        let n = a.limit(.maxRunsPerPR)
        return (n >= Limit.none ? "no limit on runs" : "\(n) \(n == 1 ? "run" : "runs")") + (a.own(.maxRunsPerPR) == nil ? " (the default)" : "")
    }

    /// "Added rule 1a2b3c4d: Fix failing CI — ciFailed on mine (octo-org/*) → claude in Terminal, ask, 3 runs per pull request."
    /// `on`: the kinds in the order given.
    private static func summary(_ a: Automation, verb: String, on: String?) -> String {
        var seen = Set<String>()
        let names = on.map { list($0).filter { seen.insert($0).inserted } } ?? kindNames(a)
        let end = a.enabled ? "." : ", off."
        if let pr = a.pr {
            return "\(verb) hook \(shortID(a)): \(names.joined(separator: ", ")) on \(pr.words) → "
                + "\(agentWord(a)) (\(sessionWord(a))) in \(a.launcher.title), \(a.mode.rawValue)" + end
        }
        let repos = a.repos.isEmpty ? "" : " (\(a.repos.joined(separator: ", ")))"
        let items = a.appliesTo == Automation.defaultTargets ? "" : ", only \(targetNames(a))"
        let runs = a.background.map { "\(agentWord(a)) \($0 == .review ? "reviews" : $0 == .triage ? "triages" : "summarizes") in the background (a draft)" }
            ?? "\(agentWord(a))\(a.usesLinkedSession ? " (linked session)" : "") in \(a.launcher.title)"
        return "\(verb) rule \(shortID(a)): \(a.name) — \(names.joined(separator: ", ")) on \(a.scope.rawValue)\(repos)\(items) → \(runs), \(a.mode.rawValue)\(a.delay > 0 ? " after \(RuleDelay.words(a.delayMinutes))" : ""), \(runWords(a)) per \(a.itemNoun)" + end
    }

    private static func kindList(_ args: [String]) throws -> String {
        let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
        try noArguments(positional)
        if flags.contains("json") { return json(kinds.map { ["kind": $0.rawValue, "label": $0.label] }) }
        return kinds.map { $0.rawValue.padding(toLength: 24, withPad: " ", startingAt: 0) + $0.label }.joined(separator: "\n")
    }

    /// Every launcher, the ones whose app is missing marked; `--launcher` refuses those.
    private static func launcherList(_ args: [String], installed: (Launcher) -> Bool) throws -> String {
        let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
        try noArguments(positional)
        if flags.contains("json") { return json(Launcher.allCases.map { ["id": $0.rawValue, "title": $0.title, "installed": installed($0)] as [String: Any] }) }
        return Launcher.allCases.map { $0.rawValue.padding(toLength: 12, withPad: " ", startingAt: 0) + $0.title + (installed($0) ? "" : " (not installed)") }
            .joined(separator: "\n")
    }

    // MARK: run

    /// `args` after `run`. Resolves the id among rules and hooks and the pull request among the tracked ones, then the Run Automation
    /// menu's gates in its order and words: Run Automations, enabled and unexpired (read fresh by id), then duplicate and runs per pull
    /// request. Like every manual run it skips the cooldown and the failure cap, and pause, mute, snooze and Dismiss.
    /// A linked-session automation resumes the pull request's link (none: refused), as in the app.
    public static func prepareRun(_ args: [String], store: AutomationStore, state: TrackedState, env: [String: String], now: Date) throws -> RunRequest {
        guard !args.isEmpty else { throw HelpRequested() }
        let (values, flags, positional) = try parse(args, options: ["pr", "scenario", "focus"], flags: ["dry-run", "json"])
        let held = positional.first == "now"
        guard positional.count == (held ? 2 : 1) else { throw Usage(message: held ? "run now takes one id prefix (pullping runs --waiting)" : "run takes one id prefix") }
        if held, values["pr"] != nil { throw Usage(message: "run now takes no --pr: the waiting run has its pull request") }
        let picked = try values["scenario"].map(scenario)
        let focus = try values["focus"].flatMap { try focusChoice($0, allowDefault: false) }
        let file = store.load()
        if let failure = store.failure { throw Failure(message: failure) }
        let waiting = held ? try waitingRun(positional[1], in: file) : nil
        let a = try waiting.map { try resolve($0.automationID.uuidString, in: file.automations, hook: false) } ?? resolve(positional[0], in: file.automations, hook: nil)
        guard let target = try ref(values["pr"]) ?? waiting?.delay?.item ?? a.pr else { throw Usage(message: "--pr is required to run a rule") }
        guard let pr = tracked(target, in: state) else {
            throw Failure(message: "PullPing is not tracking \(target.words) yet")
        }
        guard file.enabled else { throw Failure(message: "Automations are off (pullping automations on)") }
        guard AutomationMatcher.current(a.id, in: file.automations, now: now) != nil else {
            throw Failure(message: a.enabled ? "\(a.name) has expired" : "\(a.name) is off (pullping \(a.isHook ? "hook" : "rule") enable \(shortID(a)))")
        }
        if let reason = a.refusal(on: pr) { throw Failure(message: reason + (a.isHook ? "" : " (pullping rule edit \(shortID(a)) --applies-to)")) }
        let eventID = waiting?.event.id ?? "manual:\(now.ISO8601Format())"
        if let reason = AutomationMatcher.blocked(a, prID: pr.id, eventID: eventID, runs: file.runs, now: now, manual: true) {
            throw Failure(message: reason)
        }
        let resolved = try file.resolved(a, item: pr.ref, headRef: pr.headRef, env: env)
        let scenario = picked ?? Scenario.derive(events: waiting.map { [$0.event] } ?? [], pr: pr)
        if let id = waiting?.delay?.id, !flags.contains("dry-run") { try takeWaiting(store) { RuleDelay.take(id, from: &$0) } }
        return RunRequest(automation: resolved.automation, pr: pr, eventID: eventID, dryRun: flags.contains("dry-run"), json: flags.contains("json"),
                          newSessionID: LaunchPlanner.newSessionID(for: resolved.automation), folders: file.repoFolders,
                          hints: file.link(for: pr.ref).map { [$0.cwd] } ?? [], note: resolved.note,
                          target: resolved.target, scenario: scenario, task: file.task(scenario), resumeNote: file.resumeNote,
                          focus: focus ?? file.focus(for: resolved.automation, item: pr.ref), event: waiting?.event)
    }

    /// `run cancel <id>`, and `run now <id>` of a background rule (queued for the app, like `background run`); nil = `prepareRun`'s.
    /// `log` writes the Activity line.
    public static func waiting(_ args: [String], store: AutomationStore, state: TrackedState, now: Date, log: (QueuedRun, Automation, TrackedPR?) -> Void) throws -> String? {
        guard let command = args.first, ["now", "cancel"].contains(command) else { return nil }
        let (_, flags, positional) = try parse(Array(args.dropFirst()), options: command == "now" ? ["scenario", "focus"] : [], flags: command == "now" ? ["dry-run", "json"] : [])
        guard positional.count == 1 else { throw Usage(message: "run \(command) takes one id prefix (pullping runs --waiting)") }
        let file = store.load()
        if let failure = store.failure { throw Failure(message: failure) }
        let q = try waitingRun(positional[0], in: file), id = q.delay!.id, item = q.delay!.item.words, name = q.delay!.rule
        let rule = file.automations.first { $0.id == q.automationID }, pr = state.prs[q.event.prID]
        if command == "cancel" {
            try takeWaiting(store) { RuleDelay.cancel(id, in: &$0, head: pr?.headOID, now: now) }
            log(q, rule ?? Automation(id: q.automationID, name: name, kinds: [], workingDirectory: ""), pr)
            return "Cancelled \(name) on \(item)."
        }
        guard let rule, let action = rule.backgroundAction else { return nil }
        if flags.contains("dry-run") { throw Usage(message: "--dry-run: \(name) runs in the background; pullping background run --dry-run shows such a run") }
        guard let pr else { throw Failure(message: "PullPing is not tracking \(item) yet") }
        guard file.enabled else { throw Failure(message: "Automations are off (pullping automations on)") }
        guard rule.enabled else { throw Failure(message: "\(name) is off (pullping rule enable \(shortID(rule)))") }
        if let reason = AutomationMatcher.blocked(rule, prID: pr.id, eventID: q.event.id, runs: file.runs, now: now, manual: true)
            ?? BackgroundPlanner.unsupported(rule.agent) ?? BackgroundQueue.eligible(action, pr: pr) { throw Failure(message: reason) }
        let runID = UUID().uuidString.lowercased()
        let refusal = store.mutate { file -> String? in
            if let reason = BackgroundQueue.admit(action, pr: pr, settings: file.background, waiting: file.limit(.backgroundWaiting), runs: file.runs, now: now, auto: false) { return reason }
            guard RuleDelay.take(id, from: &file) != nil else { return alreadyTaken }
            file.runs.append(.background(action, pr: pr, rule: rule, eventID: q.event.id, runID: runID, at: now))
            return nil
        }
        if let refusal { throw Failure(message: refusal) }
        if flags.contains("json") { return json(["runID": runID, "status": "queued", "action": action.rawValue, "pr": "\(pr.repo)#\(pr.number)"]) }
        return "Queued \(name) on \(item) (run \(runID.prefix(8))). PullPing starts it within 30 seconds."
    }

    private static let alreadyTaken = "that run started or was cancelled a moment ago"

    /// Takes a waiting run out of the file under its lock: the app, or another command, may have been first.
    private static func takeWaiting(_ store: AutomationStore, _ take: (inout AutomationFile) -> QueuedRun?) throws {
        guard store.mutate(take) != nil else { throw Failure(message: store.failure ?? alreadyTaken) }
    }

    /// The delayed run whose id starts with `prefix` (at least 4 characters).
    private static func waitingRun(_ prefix: String, in file: AutomationFile) throws -> QueuedRun {
        guard prefix.count >= 4 else { throw Usage(message: "the id prefix needs at least 4 characters") }
        let found = file.queuedRuns.filter { $0.delay?.id.uuidString.lowercased().hasPrefix(prefix.lowercased()) == true }
        guard let first = found.first else { throw Failure(message: "no waiting run matches \(prefix) (pullping runs --waiting)") }
        guard found.count == 1 else { throw Failure(message: "\(prefix) matches \(found.count) waiting runs; use more characters") }
        return first
    }

    /// `--scenario <id>`: a `Scenario` raw value.
    private static func scenario(_ raw: String) throws -> Scenario {
        guard let s = Scenario(rawValue: raw) else { throw Usage(message: "unknown scenario \(raw) (pullping prompts list)") }
        return s
    }

    /// `--target <id>` on a single run: an existing target.
    private static func checkTarget(_ id: String?, in file: AutomationFile) throws {
        if let id, !file.targets.contains(where: { $0.id == id }) { throw Usage(message: "--target \(id): no such target (pullping targets list)") }
    }

    /// `session resume` (args after it): the panel's Resume Session from the shell, as a handler run with the same gates and
    /// ledger, one line each, in this order: Run Automations, Handle with Agent, a link, a tracked pull request, the transcript,
    /// no hand-off on this pull request in the last minute. Whether it is open is the router's business (`DeliveryDesk`). `--focus`: default the link's choice, else Settings' automatic-run default (agents hand off
    /// with this command, mostly from runs nobody clicked).
    public static func prepareHandlerRun(_ args: [String], store: AutomationStore, state: TrackedState, env: [String: String], now: Date) throws -> RunRequest {
        let (parsed, flags, positional) = try parse(args, options: ["pr", "prompt", "prompt-file", "by", "target", "scenario", "focus"],
                                                    flags: ["force", "json", "no-prompt"])
        try noArguments(positional)
        var values = parsed
        if flags.contains("no-prompt"), values["prompt"] != nil || values["prompt-file"] != nil { throw Usage(message: "use --prompt or --no-prompt, not both") }
        try readPromptFile(&values, env: env)
        guard let target = try ref(values["pr"]) else { throw Usage(message: "--pr is required") }
        let picked = try values["scenario"].map(scenario)
        let file = store.load()
        if let failure = store.failure { throw Failure(message: failure) }
        try checkTarget(values["target"], in: file)
        guard file.enabled else { throw Failure(message: "Automations are off (pullping automations on)") }
        guard file.handler.enabled else { throw Failure(message: "Handle with Agent is off (pullping handler on)") }
        guard let link = file.link(for: target) else {
            throw Failure(message: "No session linked to \(target.words) (pullping session find --pr <url> --link)")
        }
        // Never a hand-off to the caller itself: that would be a second terminal on this very session.
        if link.sessionID == env["CLAUDE_CODE_SESSION_ID"] { throw Failure(message: "Session \(link.sessionID.prefix(8))… is this session; continue here") }
        guard let pr = tracked(target, in: state) else {
            throw Failure(message: "PullPing is not tracking \(target.words) yet")
        }
        // A session somebody linked there by hand (or found and linked) may be resumed where the handler doesn't apply: the link is the
        // choice. One PullPing started itself is no such choice.
        if link.source == "app", let reason = file.handler.refusal(on: pr) { throw Failure(message: reason + " (pullping handler set --applies-to)") }
        let transcript = SessionFinder.transcript(agent: link.agent, sessionID: link.sessionID, env: env)
        if transcript == nil, link.agent == .claude, !ClaudeSessions.projectDirectories(env: env).isEmpty { throw LaunchError.sessionGone(link.sessionID) }
        // shortcut: a hand-off is a handler run labelled "(resume …)" (Store and finishRun both write it); a field on RunRecord if that label ever changes.
        if let last = file.runs.last(where: { $0.automationID == Automation.handlerID && $0.prID == pr.id && $0.ok && $0.label.contains(" (resume ") }),
           now.timeIntervalSince(last.at) < 60 {
            throw Failure(message: "Handed off \(max(0, Int(now.timeIntervalSince(last.at)))) s ago")
        }
        if let reason = AutomationMatcher.blocked(file.handler, prID: pr.id, eventID: "manual:", runs: file.runs, now: now, manual: true) { throw Failure(message: reason) }
        let focus = try values["focus"].flatMap { try focusChoice($0, allowDefault: false) } ?? link.focus ?? file.autoFocus
        var handler = file.handler
        handler.sessionID = Automation.linkedSession
        if let prompt = values["prompt"] { handler.prompt = prompt }
        let resolved = try file.resolved(handler, target: values["target"], item: pr.ref, headRef: pr.headRef, env: env)
        let by = PromptTemplate.clean(values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64)
        let scenario = picked ?? Scenario.derive(events: [], pr: pr)
        return RunRequest(automation: resolved.automation, pr: pr, eventID: "manual:\(now.ISO8601Format())", dryRun: false, json: flags.contains("json"),
                          newSessionID: nil, folders: file.repoFolders, hints: [link.cwd], note: resolved.note + (by.isEmpty ? "" : " · by \(by)"), handoff: true,
                          target: resolved.target, prompt: !flags.contains("no-prompt"), scenario: scenario, task: file.task(scenario), resumeNote: file.resumeNote,
                          focus: focus)
    }

    /// `handler run` (args after it): what a Handle with Agent click would start, as a dry run only (a real run from the shell is
    /// `session resume`). Gates: Run Automations, Handle with Agent, a tracked pull request; `--resume` needs a link.
    public static func prepareHandlerDryRun(_ args: [String], store: AutomationStore, state: TrackedState, env: [String: String], now: Date) throws -> RunRequest {
        let (values, flags, positional) = try parse(args, options: ["pr", "target", "scenario", "focus"], flags: ["dry-run", "new", "resume", "no-prompt", "json"])
        try noArguments(positional)
        guard flags.contains("dry-run") else {
            throw Usage(message: "handler run needs --dry-run: real runs start from the app or with pullping session resume")
        }
        if flags.isSuperset(of: ["new", "resume"]) { throw Usage(message: "use --new or --resume, not both") }
        if flags.isSuperset(of: ["new", "no-prompt"]) { throw Usage(message: "--no-prompt is for a resume: a new session needs its prompt") }
        guard let ref = try ref(values["pr"]) else { throw Usage(message: "--pr is required") }
        let picked = try values["scenario"].map(scenario)
        let file = store.load()
        if let failure = store.failure { throw Failure(message: failure) }
        try checkTarget(values["target"], in: file)
        guard let pr = tracked(ref, in: state) else { throw Failure(message: "PullPing is not tracking \(ref.words) yet") }
        guard file.enabled else { throw Failure(message: "Automations are off (pullping automations on)") }
        guard file.handler.enabled else { throw Failure(message: "Handle with Agent is off (pullping handler on)") }
        if let reason = file.handler.refusal(on: pr) { throw Failure(message: reason + " (pullping handler set --applies-to)") }
        if let reason = AutomationMatcher.blocked(file.handler, prID: pr.id, eventID: "manual:", runs: file.runs, now: now, manual: true) { throw Failure(message: reason) }
        let link = file.link(for: pr.ref)
        let resume = flags.contains("resume") || (!flags.contains("new") && link != nil)
        if flags.contains("no-prompt") && !resume { throw Failure(message: "No session linked to \(pr.ref.words): --no-prompt resumes one") }
        var handler = file.handler
        handler.sessionID = resume ? Automation.linkedSession : nil
        let resolved = try file.resolved(handler, target: values["target"], item: pr.ref, headRef: pr.headRef, env: env)
        let scenario = picked ?? Scenario.derive(events: [], pr: pr)
        return RunRequest(automation: resolved.automation, pr: pr, eventID: "manual:\(now.ISO8601Format())", dryRun: true, json: flags.contains("json"),
                          newSessionID: LaunchPlanner.newSessionID(for: resolved.automation), folders: file.repoFolders,
                          hints: link.map { [$0.cwd] } ?? [], note: resolved.note, target: resolved.target, prompt: !flags.contains("no-prompt"),
                          scenario: scenario, task: file.task(scenario), resumeNote: file.resumeNote,
                          focus: try values["focus"].flatMap { try focusChoice($0, allowDefault: false) } ?? .show)  // a click: Open & Show
    }

    /// Records the run as the app's Run menu does (Recent Runs, runs per pull request and the failure cap count it) and reports it.
    /// `error` nil = started, in `cwd`: a new Claude session (`request.newSessionID`) becomes the pull request's linked session.
    public static func finishRun(_ request: RunRequest, runID: String, error: String?, store: AutomationStore, now: Date,
                                 cwd: String? = nil) -> (output: String, error: String, status: Int32) {
        let a = request.automation, pr = request.pr, detail = error ?? (request.delivered ? "Live connection" : a.launcher.title) + request.note
        let name = runName(a, scenario: request.scenario, prompt: request.prompt)  // as the app records it
        store.mutate {
            $0.runs.append(RunRecord(automationID: a.id, prID: pr.id, eventID: request.eventID, at: now, ok: error == nil, detail: detail,
                                     label: "\(name) · \(pr.ref.words)", head: pr.headOID))
            if error == nil, let id = request.newSessionID, let cwd {
                $0.setLink(SessionLink(pr: pr.ref, agent: .claude, sessionID: id, cwd: cwd, setAt: now, source: "cli", by: ""))
            }
        }
        var object: [String: Any] = ["ok": error == nil, "runID": runID, "automation": a.id.uuidString, "pr": pr.ref.text, "detail": detail]
        if request.handoff { object["session"] = a.sessionID ?? "" }
        let started = request.delivered
            ? "Sent to \(agentWord(a)) \((a.sessionID ?? "").prefix(8))…, which is open, for \(pr.ref.words)."
            : request.handoff
            ? "Resumed \(agentWord(a)) \((a.sessionID ?? "").prefix(8))… on \(pr.ref.words) in \(a.launcher.title) (\(tilde(cwd ?? a.workingDirectory, home: NSHomeDirectory())))."
            : "Started \(a.name) on \(pr.ref.words) in \(a.launcher.title)."
        let output = request.json ? json(object) : error == nil ? started : ""
        let failure = error ?? store.failure  // started but not recorded is a failure too
        return (output, failure.map { "pullping: \($0)" } ?? "", failure == nil ? 0 : 1)
    }

    /// `run --dry-run`, `handler run --dry-run`: what the run would do. Nothing is written, started or recorded. `request` adds
    /// where it opens and the scenario.
    public static func dryRun(_ plan: LaunchPlan, json asJSON: Bool, request: RunRequest? = nil) -> String {
        let repo = plan.repo.map { ["repo         \($0.repoDir) (\($0.source))"] } ?? []
        let target = request?.target.map { ["target       \($0.id) (\($0.name))"] } ?? []
        let scenario = request.map { ["scenario     \($0.scenario.rawValue) (\($0.scenario.label))"] } ?? []
        if asJSON {
            var object: [String: Any] = ["cwd": plan.cwd, "title": plan.title, "launchLine": plan.launchLine, "prompt": plan.promptText, "focus": plan.focus.rawValue]
            object.merge(plan.repo.map { ["repo": $0.repoDir, "repoSource": $0.source] } ?? [:]) { $1 }
            if let request { object["scenario"] = request.scenario.rawValue; object["target"] = request.target?.id }
            return json(object)
        }
        let prompt = plan.promptPath.isEmpty ? ["prompt       none (resume without prompt)"]
            : ["prompt:"] + plan.promptText.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }
        return (["cwd          \(plan.cwd)"] + repo + target + scenario + ["title        \(plan.title)", "focus        \(focusWord(plan.focus))",
                                                                   "launch line  \(plan.launchLine)"] + prompt)
            .joined(separator: "\n")
    }

    // MARK: runs / automations

    private static func runs(_ args: [String], store: AutomationStore, now: Date, state: () -> TrackedState) throws -> String {
        let (values, flags, positional) = try parse(args, options: ["limit"], flags: ["all", "json", "waiting"])
        try noArguments(positional)
        if flags.contains("waiting") {
            guard values["limit"] == nil, !flags.contains("all") else { throw Usage(message: "--waiting lists every waiting run: no --limit or --all") }
            return waitingRuns(store.load(), state: state(), now: now, json: flags.contains("json"))
        }
        if values["limit"] != nil && flags.contains("all") { throw Usage(message: "use --limit or --all, not both") }
        let limit = try values["limit"].map { raw in
            guard let n = Int(raw), n >= 1 else { throw Usage(message: "--limit must be a number from 1") }
            return n
        } ?? 10
        let all = store.load().runs
        let runs = Array((flags.contains("all") ? all[...] : all.suffix(limit)).reversed())
        if flags.contains("json") { return try encode(runs) }
        guard !runs.isEmpty else { return "No runs yet." }
        return runs.map { run in
            [stamp(run.at), run.ok ? "OK  " : "FAIL", run.label.isEmpty ? String(run.automationID.uuidString.lowercased().prefix(8)) : run.label, run.detail]
                .joined(separator: "  ")
        }.joined(separator: "\n")
    }

    /// `runs --waiting`: the next one first.
    private static func waitingRuns(_ file: AutomationFile, state: TrackedState, now: Date, json asJSON: Bool) -> String {
        let runs: [(run: QueuedRun, delay: QueuedRun.Delay, rule: Automation, at: Date)] = file.queuedRuns.compactMap { q in
            guard let delay = q.delay, let a = file.automations.first(where: { $0.id == q.automationID }) else { return nil }
            return (run: q, delay: delay, rule: a, at: RuleDelay.startsAt(q, a, pr: state.prs[q.event.prID]))
        }.sorted { $0.at < $1.at }
        func why(_ q: QueuedRun, _ a: Automation) -> String {
            let due = RuleDelay.due(q, a, pr: nil)
            return !file.enabled ? "Run Automations is off" : due > now ? "its rule waits \(RuleDelay.words(a.delayMinutes))"
                : (state.prs[q.event.prID]?.snoozedUntil ?? .distantPast) > now ? "the pull request is snoozed"
                : (q.until ?? .distantPast) > now ? "it ran on this pull request a few minutes ago" : "its wait is over"
        }
        if asJSON {
            return json(runs.map { q, delay, a, at in
                ["id": delay.id.uuidString.lowercased(), "automation": a.id.uuidString.lowercased(), "rule": a.name, "repo": delay.item.repo, "number": delay.item.number, "discussion": delay.item.discussion == true,
                 "event": q.event.kind.rawValue, "since": delay.since.ISO8601Format(), "startsAt": at.ISO8601Format(), "why": why(q, a)] as [String: Any]
            })
        }
        guard !runs.isEmpty else { return "No waiting runs." }
        return runs.map { q, delay, a, at in
            [String(delay.id.uuidString.lowercased().prefix(8)), delay.item.words, a.name, RuleDelay.words(startsAt: at, now: now), why(q, a)].joined(separator: "  ")
        }.joined(separator: "\n")
    }

    private static func activity(_ args: [String], env: [String: String], now: Date) throws -> String {
        let (values, flags, positional) = try parse(args, options: ["limit", "since", "pr"], flags: ["json"])
        try noArguments(positional)
        let limit = try values["limit"].map { raw in
            guard let n = Int(raw), n >= 1 else { throw Usage(message: "--limit must be a number from 1") }
            return n
        } ?? 20
        let since = try values["since"].map { raw in
            guard let date = sinceDate(raw, now: now) else { throw Usage(message: "--since: expected an ISO date or a number with m, h or d (30m, 2d), got \(raw)") }
            return date
        }
        let pr = try ref(values["pr"])
        let entries = Array(ActivityLog.read(ActivityLog.defaultURL(env)).reversed()
            .filter { e in e.kind != .action && (since.map { e.at >= $0 } ?? true) && (pr.map { $0.matches(e.ref) } ?? true) }.prefix(limit))
        if flags.contains("json") { return try encode(entries) }
        guard !entries.isEmpty else { return "No activity." }
        return entries.map { e in [stamp(e.at), e.prID == nil ? "-" : e.ref.words, e.what, "→ \(e.outcome)", e.title].joined(separator: "  ") }.joined(separator: "\n")
    }

    private static func analytics(_ args: [String], env: [String: String], now: Date) throws -> String {
        let (values, flags, positional) = try parse(args, options: ["since"], flags: ["json"])
        try noArguments(positional)
        let since = try values["since"].map { raw in
            guard let date = sinceDate(raw, now: now) else { throw Usage(message: "--since: expected an ISO date or a number with m, h or d (30m, 2d), got \(raw)") }
            return date
        }
        let report = UsageReport.make(ActivityLog.read(ActivityLog.defaultURL(env)), since: since)
        return flags.contains("json") ? try encode(report) : report.text
    }

    /// `30m`, `1h`, `2d`, `2026-11-01` (local midnight) or a full ISO-8601 date.
    static func sinceDate(_ text: String, now: Date) -> Date? {
        let units: [Character: Double] = ["m": 60, "h": 3600, "d": 86_400]
        if let unit = text.last.flatMap({ units[$0] }), let n = Int(text.dropLast()), n >= 0 { return now.addingTimeInterval(-Double(n) * unit) }
        if let date = try? Date(text, strategy: .iso8601) { return date }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX")
        day.dateFormat = "yyyy-MM-dd"
        return day.date(from: text)
    }

    /// Local time, minutes: "2026-11-01 14:02".
    static func stamp(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private static func master(_ command: String, _ args: [String], store: AutomationStore, env: [String: String]) throws -> String {
        if ["folders", "fallback", "repos"].contains(command) { return try folders(command, args, store: store, env: env) }
        let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
        if command == "focus" {
            guard positional.count <= 1 else { throw Usage(message: "focus takes show or keep") }
            let focus = try positional.first.flatMap { try focusChoice($0, allowDefault: false) }
            let file = focus.map { f in store.mutate { $0.autoFocus = f; return $0 } } ?? store.load()
            return flags.contains("json") ? json(["autoFocus": file.autoFocus.rawValue]) : "Automatic runs: \(focusWord(file.autoFocus))"
        }
        try noArguments(positional)
        let file: AutomationFile
        switch command {
        case "status": file = store.load()
        case "on", "off": file = store.mutate { $0.enabled = command == "on"; return $0 }
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown automations command \(command)")
        }
        let rules = file.automations.filter { !$0.isHook }
        if flags.contains("json") {
            return json(["enabled": file.enabled, "rules": rules.count, "hooks": file.automations.count - rules.count, "runs": file.runs.count,
                         "handler": file.handler.enabled, "sessions": file.sessions.count, "findSessions": file.findSessions,
                         "autoFocus": file.autoFocus.rawValue])
        }
        func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
        let automatic = rules.filter { $0.enabled && $0.mode == .auto }.count
        return "\(file.enabled ? "on" : "off") · \(count(rules.count, "rule"))" + (automatic > 0 ? " (\(automatic) automatic)" : "")
            + " · \(count(file.automations.count - rules.count, "hook")) · \(count(file.runs.count, "run"))"
            + (file.runs.last.map { ", last \(stamp($0.at)) \($0.ok ? "OK" : "FAIL")" } ?? "") + " · handler \(file.handler.enabled ? "on" : "off")"
            + (file.findSessions ? " · find sessions on" : "") + (file.autoFocus == .show ? " · automatic runs show" : "")
    }

    /// `folders list|add <dir>|rm <dir>`, `fallback [<dir>]`, `repos list|set|rm`: where `{repo_dir}` looks (`RepoFolders`).
    private static func folders(_ command: String, _ args: [String], store: AutomationStore, env: [String: String]) throws -> String {
        let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
        /// As --cwd: `~…` and `/…` stay as typed, the rest resolves against $PWD; an existing folder, no `..`.
        func folder(_ raw: String) throws -> String {
            guard !raw.contains("{") else { throw Usage(message: "a folder can't hold placeholders: \(raw)") }
            return try directory(raw, hook: false, env: env)
        }
        func same(_ a: String, _ b: String) -> Bool { path(a, env: env) == path(b, env: env) }
        if command == "repos" { return try repos(positional, json: flags.contains("json"), store: store, env: env, folder: folder) }
        if command == "fallback" {
            guard positional.count <= 1 else { throw Usage(message: "fallback takes one folder") }
            guard let raw = positional.first else { return store.load().repoFolders.fallback }
            let dir = try folder(raw)
            store.mutate { $0.repoFolders.fallback = dir }
            return "Fallback folder: \(dir)."
        }
        switch (positional.first ?? "--help", positional.count) {
        case ("list", 1):
            let folders = store.load().repoFolders, started = Date()
            let index = RepoIndex.scan(roots: folders.roots, home: env["HOME"] ?? NSHomeDirectory(), now: started)
            if flags.contains("json") {
                return json(["folders": folders.roots, "fallback": folders.fallback, "truncated": index.truncated,
                             "index": index.entries.map { ["path": $0.path, "main": $0.main, "branch": $0.branch ?? NSNull(), "keys": $0.keys] as [String: Any] }])
            }
            let scanned = "repos scanned: \(index.entries.count) (\(Int(Date().timeIntervalSince(started) * 1000)) ms\(index.truncated ? ", stopped at the limit" : ""))"
            return (folders.roots + ["fallback: \(folders.fallback)", scanned]).joined(separator: "\n")
        case ("add", 2):
            let dir = try folder(positional[1])
            let added = store.mutate { file -> Bool in
                guard !file.repoFolders.roots.contains(where: { same($0, dir) }) else { return false }
                file.repoFolders.roots.append(dir)
                return true
            }
            return added ? "Added \(dir) to the repository folders." : "\(dir) is already a repository folder."
        case ("rm", 2):
            let removed = store.mutate { file -> Bool in
                let before = file.repoFolders.roots.count
                file.repoFolders.roots.removeAll { same($0, positional[1]) }
                return file.repoFolders.roots.count < before
            }
            guard removed else { throw Failure(message: "\(positional[1]) is not a repository folder") }
            return "Removed \(positional[1]) from the repository folders."
        case ("--help", _), ("help", _): throw HelpRequested()
        default: throw Usage(message: "expected folders list, folders add <dir> or folders rm <dir>")
        }
    }

    /// `repos list | set <owner/repo> <dir> | rm <owner/repo>`: `RepoFolders.overrides`, keys lowercased.
    private static func repos(_ positional: [String], json asJSON: Bool, store: AutomationStore, env: [String: String],
                              folder: (String) throws -> String) throws -> String {
        func key(_ raw: String) throws -> String {
            guard LaunchPlanner.isValidRepo(raw) else { throw Usage(message: "expected owner/repo, got \(raw)") }
            return raw.lowercased()
        }
        switch (positional.first ?? "--help", positional.count) {
        case ("list", 1):
            let overrides = store.load().repoFolders.overrides
            if asJSON { return json(overrides) }
            guard !overrides.isEmpty else { return "No repository overrides." }
            let home = env["HOME"] ?? NSHomeDirectory()
            return overrides.sorted { $0.key < $1.key }.map { repo, dir in
                "\(repo)  \(dir)" + ((try? LaunchPlanner.directory(dir, home: home)) == nil ? "  (missing)" : "")
            }.joined(separator: "\n")
        case ("set", 3):
            let repo = try key(positional[1]), dir = try folder(positional[2])
            store.mutate { $0.repoFolders.overrides[repo] = dir }
            return "\(repo) → \(dir)."
        case ("rm", 2):
            let repo = try key(positional[1])
            guard store.mutate({ $0.repoFolders.overrides.removeValue(forKey: repo) != nil }) else { throw Failure(message: "No override for \(repo)") }
            return "Removed the override for \(repo)."
        case ("--help", _), ("help", _): throw HelpRequested()
        default: throw Usage(message: "expected repos list, repos set <owner/repo> <dir> or repos rm <owner/repo>")
        }
    }

    // MARK: session / handler

    /// A Ghostex coordinator linking itself (`session set`, `hook --session`): it touches many pull requests and never stops
    /// running, so linked to one, every linked-session run there became "session is running in Ghostex: asked instead" and the
    /// thread that did the work was never resumed.
    static func coordinatorSelfLink(_ id: String, env: [String: String]) -> Bool {
        env["GHOSTEX_COORDINATOR_ROLE"] == "coordinator" && id == env["CLAUDE_CODE_SESSION_ID"]
    }

    private static func session(_ command: String, _ args: [String], store: AutomationStore, env: [String: String], now: Date,
                                state: () -> TrackedState) throws -> (output: String, error: String, status: Int32) {
        let options: Set<String> = switch command {
        case "set": ["pr", "session", "agent", "cwd", "by", "focus", "name"]
        case "find": ["pr", "days", "exclude", "by"]
        default: ["pr"]
        }
        let (values, flags, positional) = try parse(args, options: options,
                                                    flags: command == "set" ? ["quiet", "json"] : command == "find" ? ["link", "json"] : command == "rm" ? [] : ["json"])
        try noArguments(positional)
        func required() throws -> PRRef {
            guard let pr = try ref(values["pr"]) else { throw Usage(message: "--pr is required") }
            return pr
        }
        switch command {
        case "set":
            let pr = try required()
            guard let id = values["session"] else { throw Usage(message: "--session is required") }
            guard !id.isEmpty else { throw Usage(message: "--session is empty ($CLAUDE_CODE_SESSION_ID is set only inside Claude Code)") }
            guard LaunchPlanner.isValidSessionID(id), id != Automation.linkedSession else {
                throw Usage(message: "--session may only contain letters, digits, '.', '_' and '-' (at most 128)")
            }
            if coordinatorSelfLink(id, env: env) {
                throw Failure(message: "not linked: this is a Ghostex coordinator session; link the thread that works on the pull request instead")
            }
            let agent: AgentKind = try values["agent"].map { try choice($0, "--agent") } ?? .claude
            let live = Live.agent(holding: id, in: Live.directory(env: env))
            let found = values["cwd"] == nil && agent == .claude ? ClaudeSessions.launchDirectory(sessionID: id, env: env) : nil
            let cwd = try directory(values["cwd"] ?? found ?? live.flatMap { $0.cwd.isEmpty ? nil : $0.cwd } ?? env["PWD"] ?? FileManager.default.currentDirectoryPath, hook: true, env: env)
            var link = SessionLink(pr: pr, agent: agent, sessionID: id, cwd: cwd, setAt: now, source: "cli",
                                   by: PromptTemplate.clean(values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64))
            link.name = (values["name"] ?? live?.name).map { PromptTemplate.clean($0, max: 80) }.flatMap { $0.isEmpty ? nil : $0 }
            link.focus = try values["focus"].flatMap { try focusChoice($0, allowDefault: true) }
            // --focus default clears it; no --focus keeps the session's choice (`setLink`).
            link = store.mutate { file in
                file.setLink(link)
                if values["focus"] == "default" { file.sessions[file.sessions.count - 1].focus = nil }
                return file.sessions[file.sessions.count - 1]
            }
            if flags.contains("quiet") { return ("", "", 0) }
            return (flags.contains("json") ? try encode(link) : "Linked \(pr.words) → \(agent.rawValue) \(id.prefix(8))… in \(cwd).", "", 0)
        case "show":
            let pr = try required()
            guard let link = store.load().link(for: pr) else { throw Failure(message: "No session linked to \(pr.words)") }
            if flags.contains("json") { return (try encode(link), "", 0) }
            return (table([("repo", link.pr.repo), ("number", "\(link.pr.number)"), ("agent", link.agent.rawValue), ("session", link.sessionID),
                           ("cwd", link.cwd), ("set", link.setAt.ISO8601Format()), ("source", link.source), ("by", link.by),
                           ("focus", link.focus.map(focusWord) ?? "default")] + (link.name.map { [("name", $0)] } ?? [])
                          + [("state", DeliveryDesk.states([link], env: env, now: now)[link.sessionID] ?? "")]).joined(separator: "\n"), "", 0)
        case "list":
            let links = store.load().sessions.sorted { $0.setAt > $1.setAt }
            if flags.contains("json") { return (try encode(links), "", 0) }
            guard !links.isEmpty else { return ("No linked sessions.", "", 0) }
            let home = env["HOME"] ?? NSHomeDirectory(), states = DeliveryDesk.states(links, env: env, now: now)
            return (links.map { link in
                ([link.pr.words, link.agent.rawValue, "\(link.sessionID.prefix(8))…", tilde(link.cwd, home: home), stamp(link.setAt), link.source,
                  states[link.sessionID] ?? ""]
                    + (link.name.map { ["\u{201C}\($0)\u{201D}"] } ?? []) + (link.focus.map { ["focus \($0.rawValue)"] } ?? [])).joined(separator: "  ")
            }.joined(separator: "\n"), "", 0)
        case "rm":
            let pr = try required()
            let removed = store.mutate { file -> Bool in
                let before = file.sessions.count
                file.sessions.removeAll { $0.pr.matches(pr) }
                return file.sessions.count < before
            }
            guard removed else { throw Failure(message: "No session linked to \(pr.words)") }
            return ("Unlinked \(pr.words).", "", 0)
        case "find":
            return try find(required(), raw: values["pr"] ?? "", values: values, link: flags.contains("link"), json: flags.contains("json"),
                            store: store, env: env, now: now, state: state())
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown session command \(command)")
        }
    }

    /// `session find`: `SessionFinder` on the pull request (its tracked URL and branch, else the URL given or built), then `--link`.
    private static func find(_ target: PRRef, raw: String, values: [String: String], link: Bool, json asJSON: Bool, store: AutomationStore,
                             env: [String: String], now: Date, state: TrackedState) throws -> (output: String, error: String, status: Int32) {
        let days = try values["days"].map { raw in
            guard let n = Int(raw), (1...365).contains(n) else { throw Usage(message: "--days must be 1 to 365") }
            return n
        } ?? 60
        let tracked = Self.tracked(target, in: state)
        let pr = tracked?.ref ?? target
        let url = tracked?.url ?? pageURL(raw) ?? URL(string: "https://github.com/\(pr.repo)/\(pr.discussion == true ? "discussions" : "pull")/\(pr.number)")!
        let exclude = (values["exclude"] ?? env["CLAUDE_CODE_SESSION_ID"]).flatMap { $0.isEmpty ? nil : $0 }
        let started = Date()
        let found = SessionFinder.find(url: url, repo: pr.repo, number: pr.number, headRef: tracked?.isPullRequest == true ? tracked?.headRef : nil,
                                       created: tracked?.createdAt, env: env,
                                       exclude: exclude, days: days, now: now)
        let seconds = Date().timeIntervalSince(started)
        // A session that only talked about it: shown, never linked by itself.
        let best = found.candidates.first.flatMap { $0.isWeak ? nil : $0 }
        let made = link ? best?.link(pr: pr, now: now, by: PromptTemplate.clean(values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64)) : nil
        if let made { store.mutate { $0.setLink(made) } }
        let linked = made != nil, status: Int32 = found.candidates.isEmpty ? 1 : 0
        if asJSON {
            struct Result: Encodable { var candidates: [SessionCandidate], scanned: Int, truncated: Bool, linked: Bool }
            return (try encode(Result(candidates: found.candidates, scanned: found.scanned, truncated: found.truncated, linked: linked)), "", status)
        }
        guard !found.candidates.isEmpty else {
            return ("No earlier session found for \(pr.words) (scanned \(found.scanned) transcripts\(found.truncated ? ", stopped at the limit" : "")).", "", 1)
        }
        let home = env["HOME"] ?? NSHomeDirectory()
        var lines = found.candidates.flatMap { c -> [String] in
            let notes = [c.tier, ago(now.timeIntervalSince(c.modifiedAt))] + (c.mayBeOpen ? ["may be open"] : [])
            let title = c.title.isEmpty ? "" : " \"\(c.title)\""
            return ["Found \(c.agent.rawValue) \(c.sessionID.prefix(8))… (\(notes.joined(separator: ", ")))\(title) launched in \(tilde(c.launchDir, home: home)), last in \(tilde(c.workDir, home: home))",
                    "  \(c.transcript)"]
        }
        lines.append(String(format: "Scanned %d transcripts in %.1f s%@.", found.scanned, seconds, found.truncated ? ", stopped at the limit" : ""))
        if linked {
            lines += ["Linked.", "Continue it: pullping session resume --pr \(url.absoluteString)"]
        } else if link, best != nil {
            lines.append("Not linked: its folders are gone.")
        } else if link, let first = found.candidates.first {
            lines.append("Not linked: it only mentions the pull request. If it is the one: pullping session set --pr \(url.absoluteString) --session \(first.sessionID) --agent \(first.agent.rawValue)")
        }
        return (lines.joined(separator: "\n"), "", status)
    }

    /// The tracked pull request `ref` names (any case of the repository); nil when PullPing doesn't track it.
    static func tracked(_ ref: PRRef, in state: TrackedState) -> TrackedPR? { state.prs.values.first { ref.matches($0) } }

    /// `https://host/owner/repo/pull/12/files` → `https://host/owner/repo/pull/12`; nil when `text` is not such a URL.
    private static func pageURL(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme, let host = url.host else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 4 else { return nil }
        return URL(string: "\(scheme)://\(host)/\(parts[0...3].joined(separator: "/"))")
    }

    /// "40 s ago", "12 min ago", "2 h ago", "3 d ago".
    static func ago(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        return s < 60 ? "\(s) s ago" : s < 3600 ? "\(s / 60) min ago" : s < 86_400 ? "\(s / 3600) h ago" : "\(s / 86_400) d ago"
    }

    /// `~/…` for paths under `home`.
    static func tilde(_ path: String, home: String) -> String {
        path == home || path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    // MARK: targets / prompts / setup

    /// `targets list|add|edit|default|rm`: Settings → Automations → Open With.
    private static func targets(_ command: String, _ args: [String], store: AutomationStore, env: [String: String],
                                installed: (Launcher) -> Bool) throws -> String {
        let (values, flags, positional) = try parse(args, options: command == "add" || command == "edit" ? ["name", "launcher", "custom-command", "reuse", "by"] : ["by"],
                                                    flags: command == "add" ? ["first", "json"] : ["json"])
        func one() throws -> String {
            guard positional.count == 1 else { throw Usage(message: "\(command) takes one target id") }
            return positional[0]
        }
        func missing(_ id: String) -> Failure { Failure(message: "no target \(id) (pullping targets list)") }
        let by = PromptTemplate.clean(values["by"] ?? env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64)
        switch command {
        case "list":
            try noArguments(positional)
            let file = store.load()
            if flags.contains("json") { return try encode(file.targets) }
            return file.targets.enumerated().map { i, t in
                ([t.id.padding(toLength: 12, withPad: " ", startingAt: 0), t.name, t.summary] + (i == 0 ? ["default"] : []) + (t.source == "cli" ? ["cli"] : []))
                    .joined(separator: "  ")
            }.joined(separator: "\n")
        case "add", "edit":
            let id = try one()
            if command == "add" {
                guard LaunchTarget.isValidID(id), id != "default" else {
                    throw Usage(message: "a target id is a-z, 0-9 and -, at most 32 characters, not default: \(id)")
                }
                guard values["launcher"] != nil else { throw Usage(message: "--launcher is required (pullping launchers)") }
            } else if values.isEmpty {
                throw Usage(message: "edit needs an option to change")
            }
            let saved = try store.mutate { file in
                Result {
                    let index = file.targets.firstIndex { $0.id == id }
                    var t: LaunchTarget
                    if command == "add" {
                        guard index == nil else { throw Usage(message: "there is already a target \(id)") }
                        guard file.targets.count < LaunchTarget.maxCount else {
                            throw Usage(message: "at most \(LaunchTarget.maxCount) targets; remove one first (pullping targets rm <id>)")
                        }
                        t = LaunchTarget(id: id, name: "", launcher: .terminal)
                    } else {
                        guard let index else { throw missing(id) }
                        t = file.targets[index]
                    }
                    if let raw = values["launcher"] {
                        t.launcher = try choice(raw, "--launcher")
                        guard installed(t.launcher) else { throw Usage(message: "--launcher \(raw): \(t.launcher.title) is not installed (see pullping launchers)") }
                    }
                    if let custom = values["custom-command"] {
                        guard t.launcher == .custom else { throw Usage(message: "--custom-command is for --launcher custom") }
                        t.customCommand = custom
                    }
                    if t.launcher != .custom { t.customCommand = "" }
                    guard t.launcher != .custom || !t.customCommand.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                        throw Usage(message: "--launcher custom needs --custom-command")
                    }
                    // Accepted and ignored: released in older versions, so scripts still pass it.
                    if let reuse = values["reuse"], !["on", "off"].contains(reuse) { throw Usage(message: "--reuse must be on or off") }
                    if let name = values["name"] { t.name = PromptTemplate.clean(name, max: 40) }
                    if t.name.isEmpty { t.name = t.launcher.title }
                    (t.source, t.by) = ("cli", by)
                    if let index { file.targets[index] = t } else if flags.contains("first") { file.targets.insert(t, at: 0) } else { file.targets.append(t) }
                    return (t, file.targets.first?.id == t.id)
                }
            }.get()
            if flags.contains("json") { return try encode(saved.0) }
            return "\(command == "add" ? "Added" : "Updated") target \(saved.0.id): \(saved.0.name) · \(saved.0.summary)\(saved.1 ? " (default)" : "")."
        case "default":
            let id = try one()
            let t = try store.mutate { file in
                Result {
                    guard let i = file.targets.firstIndex(where: { $0.id == id }) else { throw missing(id) }
                    (file.targets[i].source, file.targets[i].by) = ("cli", by)
                    file.makeDefault(id)
                    return file.targets[0]
                }
            }.get()
            return "\(t.name) is the default: notification buttons, pullping session resume and rules without --target open there."
        case "rm":
            let id = try one()
            let (moved, fallback) = try store.mutate { file in
                Result {
                    guard file.targets.contains(where: { $0.id == id }) else { throw missing(id) }
                    guard file.targets.count > 1 else { throw Failure(message: "\(id) is the only target; add another first") }
                    let moved = file.removeTarget(id)
                    return (moved, file.defaultTarget.name)
                }
            }.get()
            return "Removed target \(id)" + (moved == 0 ? "." : "; \(moved) \(moved == 1 ? "rule uses" : "rules use") the default (\(fallback)) now.")
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown targets command \(command)")
        }
    }

    /// `prompts list|show|set|reset`: Settings → Automations → Prompts.
    private static func prompts(_ command: String, _ args: [String], store: AutomationStore, env: [String: String]) throws -> String {
        let (values, flags, positional) = try parse(args, options: command == "set" ? ["text", "file"] : [], flags: ["json"])
        // The scenarios' task texts, then the notes (`AutomationFile.promptNotes`); all live in `scenarioPrompts`.
        typealias Entry = (key: String, label: String, builtIn: String)
        let entries: [Entry] = Scenario.allCases.map { ($0.rawValue, $0.label, $0.builtIn) } + AutomationFile.promptNotes.map { ($0.key, $0.label, $0.builtIn) }
        func text(_ e: Entry, _ file: AutomationFile) -> String {
            Scenario(rawValue: e.key).map(file.task) ?? AutomationFile.promptNotes.first { $0.key == e.key }.map(file.note) ?? e.builtIn
        }
        func one() throws -> Entry {
            guard positional.count == 1 else { throw Usage(message: "\(command) takes one scenario (pullping prompts list)") }
            guard let e = entries.first(where: { $0.key == positional[0] }) else { throw Usage(message: "unknown scenario \(positional[0]) (pullping prompts list)") }
            return e
        }
        func object(_ e: Entry, _ file: AutomationFile) -> [String: Any] {
            ["scenario": e.key, "label": e.label, "custom": text(e, file) != e.builtIn, "text": text(e, file), "builtIn": e.builtIn]
        }
        switch command {
        case "list":
            try noArguments(positional)
            let file = store.load()
            if flags.contains("json") { return json(entries.map { object($0, file) }) }
            return entries.map { e in
                let first = text(e, file).split(separator: "\n").first.map(String.init) ?? ""
                return [e.key.padding(toLength: 18, withPad: " ", startingAt: 0), e.label.padding(toLength: 26, withPad: " ", startingAt: 0),
                        (text(e, file) == e.builtIn ? "built-in" : "custom").padding(toLength: 10, withPad: " ", startingAt: 0),
                        first.count > 60 ? first.prefix(59) + "…" : first].joined(separator: "")
            }.joined(separator: "\n")
        case "show":
            let e = try one(), file = store.load()
            if flags.contains("json") { return json(object(e, file)) }
            let custom = text(e, file) != e.builtIn
            return "\(e.key) — \(e.label) (\(custom ? "custom" : "built-in"))\n\(text(e, file))" + (custom ? "\n\nBuilt-in:\n\(e.builtIn)" : "")
        case "set":
            let e = try one()
            guard (values["text"] == nil) != (values["file"] == nil) else { throw Usage(message: "set needs --text <text> or --file <path | ->") }
            let text = try values["text"] ?? contents(values["file"]!, option: "--file", env: env)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw Usage(message: "the text is empty; pullping prompts reset \(e.key) goes back to the built-in")
            }
            guard text.count <= Scenario.maxTaskLength else { throw Usage(message: "a task text has at most \(Scenario.maxTaskLength) characters (this one \(text.count))") }
            let file = store.mutate { file -> AutomationFile in file.scenarioPrompts[e.key] = text; return file }
            return flags.contains("json") ? json(object(e, file)) : "Set the \(e.label) prompt."
        case "reset":
            let e = try one()
            let had = store.mutate { $0.scenarioPrompts.removeValue(forKey: e.key) != nil }
            return had ? "Reset the \(e.label) prompt to the built-in." : "The \(e.label) prompt is already the built-in."
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown prompts command \(command)")
        }
    }

    /// `setup guide|prompt|status|install|uninstall`: the agent-guided setup and the Claude Code plugin (`AgentSetup`).
    private static func setup(_ command: String, _ args: [String], store: AutomationStore, env: [String: String],
                              installed: (Launcher) -> Bool, version: String) throws -> String {
        let change = command == "install" || command == "uninstall"
        let (_, flags, positional) = try parse(args, options: [], flags: change ? ["claude", "print"] : ["json"])
        try noArguments(positional)
        switch command {
        case "install", "uninstall":
            let install = command == "install"
            guard flags.contains("claude") else { throw Usage(message: "setup \(command) needs --claude (the only agent with a plugin)") }
            let folder = AgentSetup.bundledPlugin()
            guard folder != nil || !install else {
                throw Failure(message: "no plugin inside this build: run the `pullping` of an installed or packaged PullPing.app")
            }
            if flags.contains("print") { return AgentSetup.pluginCommands(install: install, folder: folder ?? "") }
            let ran = try AgentSetup.plugin(install: install, folder: folder ?? "", claude: AgentSetup.shellClaude(environment: env))
            if !install { return ran.isEmpty ? "The plugin is not installed." : "Removed the PullPing plugin from Claude Code." }
            return "Installed the PullPing plugin in Claude Code. New sessions connect by themselves, open ones usually within a minute; restart one that does not."
        case "guide": return AgentSetup.guide
        case "prompt": return AgentSetup.prompt
        case "status":
            let file = store.load(), home = env["HOME"] ?? NSHomeDirectory()
            let clones = RepoIndex.scan(roots: file.repoFolders.roots, home: home, now: Date()).entries.count
            let h = file.handler, rules = file.automations.filter { !$0.isHook }
            let automatic = rules.filter { $0.enabled && $0.mode == .auto }
            let custom = Scenario.allCases.filter { file.task($0) != $0.builtIn }.map(\.rawValue)
                + (file.resumeNote != Scenario.resumeNote ? [AutomationFile.resumeKey] : [])
            let agents = AgentSetup.liveAgents(env: env), plugin = AgentSetup.pluginState(agents, app: version)
            let prompt = h.prompt == Automation.defaultHandlerPrompt ? "default" : h.prompt.contains("{task}") ? "custom" : "custom, no {task}"
            if flags.contains("json") {
                let targets = (try? JSONSerialization.jsonObject(with: AutomationStore.encoder.encode(file.targets))) ?? []
                return json([
                    "version": version, "automations": file.enabled, "findSessions": file.findSessions, "targets": targets,
                    "handler": ["enabled": h.enabled, "agent": h.agent.rawValue, "command": h.agentCommand, "cwd": h.workingDirectory,
                                "kinds": h.kinds.isEmpty ? ["all"] : kindNames(h), "prompt": prompt] as [String: Any],
                    "launchers": Launcher.allCases.filter(installed).map(\.rawValue),
                    "folders": ["roots": file.repoFolders.roots, "fallback": file.repoFolders.fallback, "clones": clones] as [String: Any],
                    "customPrompts": custom, "rules": rules.count, "hooks": file.automations.count - rules.count,
                    "plugin": ["sessions": plugin.sessions, "versions": plugin.versions, "olderThanApp": plugin.older] as [String: Any],
                    "automaticRules": automatic.map { ["id": shortID($0), "name": $0.name] }, "linkedSessions": file.sessions.count,
                    "background": ["enabled": file.background.enabled, "dailyCap": file.background.dailyCap,
                                   "rules": rules.compactMap { $0.background?.rawValue }] as [String: Any],
                ])
            }
            return [
                "PullPing \(version.isEmpty ? "(development build)" : version) · Run Automations \(file.enabled ? "on" : "off")",
                "Handle with Agent: \(h.enabled ? "on" : "off") · \(agentWord(h)) · \(h.workingDirectory) · prompt \(prompt)",
                "Open With: " + file.targets.enumerated().map { i, t in "\(t.name)\(i == 0 ? " (default)" : "") · \(t.summary)" }.joined(separator: "; "),
                "Repository folders: \(file.repoFolders.roots.joined(separator: ", ")) (\(clones) clones) · fallback \(file.repoFolders.fallback)",
                "Look for earlier sessions: \(file.findSessions ? "on" : "off") · custom prompts: \(custom.isEmpty ? "none" : custom.joined(separator: ", "))",
                "Rules: \(rules.count) (\(automatic.count) automatic) · hooks: \(file.automations.count - rules.count) · linked sessions: \(file.sessions.count)",
                "Background runs: \(file.background.enabled ? "on" : "off") · at most \(file.background.dailyCap) a day · \(rules.filter { $0.background != nil }.count) background rules",
                AgentSetup.pluginLine(agents, app: version),
            ].joined(separator: "\n")
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown setup command \(command)")
        }
    }

    /// `set` takes the handler editor's options only (a usage error for the others) and checks them like a rule's.
    private static func handler(_ command: String, _ args: [String], store: AutomationStore, env: [String: String], now: Date,
                                installed: (Launcher) -> Bool) throws -> String {
        let options: Set<String> = command == "set" ? Set(["on", "applies-to", "agent", "command", "launcher", "custom-command", "cwd", "prompt", "prompt-file", "find-sessions", "by"] + Limit.ofHandler.map(\.option))
            : ["on", "off"].contains(command) ? ["by"] : []
        let parsed = try parse(args, options: options, flags: ["json"])
        var values = parsed.values
        try noArguments(parsed.positional)
        let saved: Automation, find: Bool
        switch command {
        case "show": (saved, find) = { ($0.handler, $0.findSessions) }(store.load())
        case "set", "on", "off":
            try readPromptFile(&values, env: env)
            if command == "set" && values.isEmpty { throw Usage(message: "set needs an option to change") }
            let findSessions = try values.removeValue(forKey: "find-sessions").map { raw in
                guard ["on", "off"].contains(raw) else { throw Usage(message: "--find-sessions must be on or off") }
                return raw == "on"
            }
            let toggle: Set<String> = command == "set" ? [] : [command == "on" ? "enable" : "disable"]
            (saved, find) = try store.mutate { file in
                Result {
                    var h = file.handler
                    // on a copy: a failed check changes nothing; only --find-sessions leaves the handler and its provenance alone
                    if !values.isEmpty || !toggle.isEmpty {
                        try apply(values, toggle, to: &h, hook: false, env: env, now: now, installed: installed)
                        try selectTarget(values, for: &h, in: &file, handler: true)
                    }
                    file.handler = h
                    if let findSessions { file.findSessions = findSessions }
                    return (h, file.findSessions)
                }
            }.get()
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown handler command \(command)")
        }
        if parsed.flags.contains("json") { return try encode(saved) }
        return command == "show" ? show(saved, extra: [("find sessions", find ? "on" : "off")]) : handlerLine(saved) + (find ? " · find sessions on" : "")
    }

    /// "Handle with Agent: on · claude in Terminal · ~/Code/{repo_name}"
    public static func handlerLine(_ h: Automation) -> String {
        "\(h.name): \(h.enabled ? "on" : "off") · \(agentWord(h)) in \(h.launcher.title) · \(h.workingDirectory)"
    }

    private static func shortID(_ a: Automation) -> String { String(a.id.uuidString.lowercased().prefix(8)) }
    public static func agentWord(_ a: Automation) -> String { a.agentCommand.isEmpty ? a.agent.rawValue : a.agentCommand }
    public static func sessionWord(_ a: Automation) -> String {
        a.usesLinkedSession ? "linked session" : a.sessionID.map { "resume \($0.prefix(4))…" } ?? "new session"
    }

    /// A run's name in Recent Runs and Activity: a rule's name; for the handler "Handle with Agent (resume 1a2b… · Changes
    /// requested)", "(resume 1a2b…, no prompt)". The hand-off brake finds resumes by " (resume ".
    public static func runName(_ a: Automation, scenario: Scenario?, prompt: Bool = true) -> String {
        guard a.id == Automation.handlerID else { return a.name }
        return "\(a.name) (\(sessionWord(a))" + (!prompt ? ", no prompt" : scenario.map { " · \($0.label)" } ?? "") + ")"
    }
}

// MARK: background / drafts

extension AutomationCLI {
    /// `background status|on|off|set|run|list|cancel`. `run` only queues (the app starts it); nothing here posts.
    private static func background(_ command: String, _ args: [String], store: AutomationStore, env: [String: String], now: Date,
                                   state: () -> TrackedState) throws -> String {
        let (values, flags, positional) = try parse(args, options: command == "set" ? ["daily-cap"] : command == "run" ? ["pr"] : [],
                                                    flags: command == "run" ? ["dry-run", "json"] : ["json"])
        func status(_ file: AutomationFile) -> String {
            let runs = file.runs.filter { $0.background != nil }
            let day = runs.filter { now.timeIntervalSince($0.at) < 86_400 }.count
            let running = runs.filter { $0.status == .running }.count, queued = runs.filter { $0.status == .queued }.count
            if flags.contains("json") {
                return json(["enabled": file.background.enabled, "dailyCap": file.background.dailyCap, "last24Hours": day, "running": running, "queued": queued])
            }
            return "Background runs: \(file.background.enabled ? "on" : "off") · \(day) of \(file.background.dailyCap) in the last 24 hours · \(running) running, \(queued) waiting"
        }
        switch command {
        case "status", "on", "off":
            try noArguments(positional)
            return status(command == "status" ? store.load() : store.mutate { file in
                if command == "on" && !file.background.enabled { file.background.turnedOnBy = PromptTemplate.clean(env["CLAUDE_CODE_SESSION_ID"] ?? "", max: 64) }
                if command == "off" { file.background.turnedOnBy = nil }
                file.background.enabled = command == "on"
                return file
            })
        case "set":
            try noArguments(positional)
            guard let raw = values["daily-cap"] else { throw Usage(message: "set needs --daily-cap <n>") }
            guard let cap = Int(raw), BackgroundSettings.dailyCapRange.contains(cap) else { throw Usage(message: "--daily-cap must be \(BackgroundSettings.dailyCapRange.lowerBound) to \(BackgroundSettings.dailyCapRange.upperBound)") }
            return status(store.mutate { $0.background.dailyCap = cap; return $0 })
        case "run":
            guard positional.count == 1, let action = BackgroundAction(rawValue: positional[0]) else { throw Usage(message: "run takes review, summarize or triage") }
            guard let ref = try ref(values["pr"]) else { throw Usage(message: "--pr is required") }
            let file = store.load()
            if let failure = store.failure { throw Failure(message: failure) }
            guard let pr = tracked(ref, in: state()) else { throw Failure(message: "PullPing is not tracking \(ref.words) yet") }
            guard file.enabled else { throw Failure(message: "Automations are off (pullping automations on)") }
            if let reason = BackgroundPlanner.unsupported(file.handler.agent) ?? BackgroundQueue.eligible(action, pr: pr) { throw Failure(message: reason) }
            let runID = UUID().uuidString.lowercased()
            if flags.contains("dry-run") {
                let runDir = (store.runsDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())).appendingPathComponent(runID)
                let plan = try BackgroundPlanner.plan(action, pr: pr, file: file, rule: nil, runDir: runDir, sessionID: UUID().uuidString.lowercased(),
                                                      home: env["HOME"] ?? NSHomeDirectory(), index: nil)
                let command = plan.script.split(separator: "\n").last.map(String.init) ?? ""
                if flags.contains("json") {
                    return json(["cwd": plan.cwd, "notCloned": plan.notCloned, "runDir": plan.runDir, "command": command, "prompt": plan.prompt,
                                 "agent": file.handler.agent.rawValue, "sessionID": plan.sessionID ?? ""])
                }
                return (["cwd          \(plan.cwd)" + (plan.notCloned ? " (not cloned here: the \(pr.isDiscussion ? "" : "diff and ")discussion only)" : ""),
                         "run folder   \(plan.runDir) (not created)", "agent        \(agentWord(file.handler))", "command      \(command)", "prompt:"]
                        + plan.prompt.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }).joined(separator: "\n")
            }
            let record = try store.mutate { file in
                Result {
                    if let reason = BackgroundQueue.admit(action, pr: pr, settings: file.background, waiting: file.limit(.backgroundWaiting), runs: file.runs, now: now, auto: false) {
                        throw Failure(message: reason)
                    }
                    let record = RunRecord.background(action, pr: pr, rule: nil, eventID: "manual:\(now.ISO8601Format())", runID: runID, at: now)
                    file.runs.append(record)
                    return record
                }
            }.get()
            if flags.contains("json") { return json(["runID": runID, "status": "queued", "action": action.rawValue, "pr": pr.ref.text]) }
            return "Queued \(record.label) (run \(runID.prefix(8))). PullPing starts it within 30 seconds; pullping background list shows it, pullping drafts shows the result."
        case "list":
            try noArguments(positional)
            let runs = store.load().runs.filter { $0.background != nil }.reversed()
            if flags.contains("json") { return try encode(Array(runs)) }
            guard !runs.isEmpty else { return "No background runs." }
            return runs.map { r in
                [stamp(r.at), (r.status?.word ?? "").padding(toLength: 11, withPad: " ", startingAt: 0), String((r.runID ?? "").prefix(8)), r.label,
                 r.ok ? (r.draft != nil ? "draft" : "") : r.detail].joined(separator: "  ").trimmingCharacters(in: .whitespaces)
            }.joined(separator: "\n")
        case "cancel":
            guard positional.count == 1 else { throw Usage(message: "cancel takes one run id") }
            return try store.mutate { file in
                Result {
                    let i = try runIndex(positional[0], in: file.runs) { _ in true }
                    switch file.runs[i].status {
                    case .queued:
                        (file.runs[i].status, file.runs[i].ok, file.runs[i].detail) = (.cancelled, false, "Cancelled")
                        return "Cancelled \(file.runs[i].label)."
                    case .running:
                        // The app stops the process when it sees this (within 30 seconds).
                        (file.runs[i].status, file.runs[i].ok, file.runs[i].detail) = (.cancelled, false, "Cancelled")
                        return "Cancelling \(file.runs[i].label): PullPing stops it within 30 seconds."
                    default: throw Failure(message: "\(file.runs[i].label) is \(file.runs[i].status?.word ?? "finished") already")
                    }
                }
            }.get()
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown background command \(command)")
        }
    }

    /// The background run whose id starts with `prefix` (at least 4 characters) among those `where` accepts.
    private static func runIndex(_ prefix: String, in runs: [RunRecord], where accept: (RunRecord) -> Bool) throws -> Int {
        guard prefix.count >= 4 else { throw Usage(message: "the run id prefix needs at least 4 characters") }
        let found = runs.indices.filter { runs[$0].background != nil && accept(runs[$0]) && (runs[$0].runID ?? "").hasPrefix(prefix.lowercased()) }
        guard !found.isEmpty else { throw Failure(message: "no background run matches \(prefix)") }
        guard found.count == 1 else { throw Failure(message: "\(prefix) matches \(found.count) runs; use more characters") }
        return found[0]
    }

    /// `drafts list|show|discard`. There is deliberately no `post`: only a click in the app's draft window posts.
    private static func drafts(_ command: String, _ args: [String], store: AutomationStore, env: [String: String], now: Date) throws -> String {
        let (_, flags, positional) = try parse(args, options: [], flags: ["json"])
        let runsDir = store.runsDirectory
        func draft(_ r: RunRecord) -> BackgroundDraft? { runsDir.flatMap { dir in r.runID.flatMap { BackgroundDraft.load(runID: $0, runsDir: dir) } } }
        switch command {
        case "list":
            try noArguments(positional)
            let drafts = store.load().runs.filter { $0.draft != nil }.reversed().compactMap(draft)
            if flags.contains("json") { return try encode(drafts) }
            guard !drafts.isEmpty else { return "No drafts." }
            return drafts.map { d in
                [stamp(d.createdAt), String(d.runID.prefix(8)), d.pr.ref.words, d.result,
                 d.action == .review ? "suggests \(d.verdict.phrase)" : "", d.summary.count > 60 ? d.summary.prefix(59) + "…" : d.summary]
                    .filter { !$0.isEmpty }.joined(separator: "  ")
            }.joined(separator: "\n")
        case "show":
            guard positional.count == 1 else { throw Usage(message: "show takes one run id") }
            let file = store.load()
            guard let d = draft(file.runs[try runIndex(positional[0], in: file.runs) { $0.draft != nil }]) else { throw Failure(message: "the draft is gone") }
            if flags.contains("json") { return try encode(d) }
            let rows = [("run", d.runID), (d.pr.noun, "\(d.pr.ref.words) — \(d.title)"), ("action", d.action.rawValue),
                        ("verdict", d.verdict.phrase), ("commit", d.head), ("account", "@\(d.login)"),
                        ("agent", "\(d.agent.rawValue) · session \(d.sessionID) · \(d.cwd)" + (d.notCloned ? " (not cloned)" : "")),
                        ("drafted", d.createdAt.ISO8601Format()), ("summary", d.summary)]
            return (table(rows) + ["body:"] + d.body.split(separator: "\n", omittingEmptySubsequences: false).map { "  " + $0 }).joined(separator: "\n")
        case "discard":
            guard positional.count == 1 else { throw Usage(message: "discard takes one run id") }
            let (record, gone) = try store.mutate { file in
                Result {
                    let i = try runIndex(positional[0], in: file.runs) { $0.draft != nil }
                    let gone = draft(file.runs[i])
                    file.runs[i].draft = nil
                    return (file.runs[i], gone)
                }
            }.get()
            if let dir = runsDir, let id = record.runID, let url = BackgroundDraft.url(runID: id, runsDir: dir) { try? FileManager.default.removeItem(at: url) }
            // The app's log; a memory store (tests) has none.
            if store.url != nil, let gone {
                ActivityLog.write([ActivityEntry(background: gone.action.title(discussion: gone.isDiscussion), stage: .discarded, pr: gone.pr, account: gone.login, runID: gone.runID, at: now)],
                                  appendingTo: ActivityLog.defaultURL(env))
            }
            return "Discarded the \(gone?.result ?? record.background?.result ?? "draft") of \(record.label)."
        case "--help", "help": throw HelpRequested()
        default: throw Usage(message: "unknown drafts command \(command)")
        }
    }
}
