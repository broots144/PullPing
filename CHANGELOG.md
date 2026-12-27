# Changelog

All notable changes to PullPing are documented here.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added
- **Read-only Sign in with GitHub.** Add Account → Sign in with GitHub has a second choice, Read-Only: PullPing can then read pull requests with their diffs, issues, discussions and checks, but not the rest of your code, and can't change anything. Install its GitHub App on your account or organization to choose the repositories; Settings → Accounts says when that is missing. Drafted reviews and replies still need the Read and Write sign-in or a token. Going back to 0.16.0 or older: a read-only account may have to be added again.
- **Limits: every number that decides how often an agent runs is now a setting.** Settings → Automations → Limits has the defaults: runs per pull request, time between runs, failed starts, how long a run waits for its session, a stack or a first review, when a missed review is caught up, runs started per check, and for background runs how long, how many at once, how many waiting and how many a day. Any whole number in the range works.
- **A rule can have its own numbers** (Settings → Rules → Limits), or **Use the default**: then a change of the default changes that rule too. Agent hooks and Handle with Agent can have theirs as well.
- **No limit** for runs per pull request, as the default or for one rule. Every matching event then starts an agent, which uses your agent plan.
- On the command line: `pullping settings set limits.<name> <n>`, and for `rule`, `hook` and `handler` `--repeat <n>|none|default`, `--minutes-between-runs`, `--failed-starts`, `--hours-waiting`, `--stack-quiet-minutes`, `--stack-max-minutes`, `--first-review-minutes` and `--background-minutes`. Export and import carry them.

### Changed
- **Runs per pull request is 10 by default** (was 3) for new rules. Your rules keep the number they have, and a new hook still runs once.
- The notice at the limit says the number and whether it is the rule's own or the default, and its button goes there. Activity says it too.

### Fixed
- A fine-grained token or GitHub App without Members: Read no longer shows "Missing permission" when a team is asked for a review, and PullPing knows which team it is.
- Add Account: when a sign-in code expires or the connection drops you can start again without closing the window, and a token edited while it was being verified is no longer added unverified.

## [0.17.0] - 2026-12-27

### Changed
- **PullPing no longer needs access to your code.** Classic tokens and Sign in with GitHub work as before, with the `repo` scope. A fine-grained token or GitHub App without Contents: Read now recognises your own pushes, the commit you reviewed and the default branch of private repositories, and shows no "Missing Contents permission". The token instructions list Actions: Read instead, which tells a check that a newer run replaced from a failed one. Thanks to @broots144 (#44, #45).
- **Settings has a sidebar.** Rules have their own page, the list beside the editor: changes stay marked Not saved until you Save (⌘S) or Revert.
- Buttons, switches and menus now have macOS's current style.

## [0.16.0] - 2026-12-26

### Added
- **Dismiss** on every pull request, issue and discussion: one click takes it out of Needs Me and the menu-bar number until someone else does something new on it. It is in the panel, the main window, the menus and on notifications, with Undo, the key D (⇧⌘D) and `pullping dismiss <url>` / `undismiss`. An issue or discussion that waits for your reply says **No Reply Needed**.
- **What an item is, at a glance**: a pull request, an issue and a discussion each have their own tile (colour, shape and icon) and their own word before the repository, in the panel, the window and the notifications. The first pill says why it needs you and is filled in its colour.
- **Track Pull Requests** (Settings → Repositories, off by default) follows every open pull request in your watched repositories, not only those that involve you, with one banner when a person other than you opens a new one (New pull requests, under Settings → Notifications → Updates). What was open before is listed quietly. The ones you have no part in stay under Watching, in a section of their own, and never in Needs Me, and rules, background reviews and Handle with Agent offers leave them alone. Turning it off, or taking the repository off the list, removes them. News on them shows in the list but does not light the menu-bar dot or raise its number. Thanks to [@broots144](https://github.com/broots144) ([#38](https://github.com/roypadina/PullPing/issues/38), [#41](https://github.com/roypadina/PullPing/pull/41)).
- **Everything, per repository.** Each watched repository, and My Repositories, has a level in Settings → Repositories: New Items, as before, or Everything, which also tells you when other people comment, review, merge or close there. The Updates list says which events, and **Events…** gives a repository a list of its own. Bots stay quiet, and only ticked events light the menu-bar dot. It builds on @broots144's Track Pull Requests.
- `pullping repos watch <owner/name | owner/*> [--everything]` and `pullping repos unwatch`; settings `everythingRepos` and `everythingInMine`.
- **Rules for pull requests you only watch**: tick Pull requests in watched repositories under Applies to (`--applies-to watched`), for a rule or for Handle with Agent. Until you do, nothing starts there. New event for rules: New pull request (`pullOpened`). New prompt text: New pull request in a watched repository (`pullping prompts show newPullRequest`).

### Changed
- **Hide is now Dismiss.** Items you hid come back when something new happens on them; use Mute for one that should stay away. `pullping pr hide` still works. Dismissing also marks the item read and stops its review reminders.
- On notifications, Dismiss takes Mute's place (Mute is under Snooze ⌄). Dismiss All, which only closes the notifications, is now called Close All.
- Settings → Repositories has one row per watched repository instead of a line of text, and Track Discussions moved there from Notifications. Issues in My Repositories is now called Issues in Watched Repositories.

### Fixed
- **Handle with Agent no longer resumes a session that has nothing to do with the item.** Look for Earlier Sessions took any place where an item's address stood in a session, even in a file it had read before the item existed. An earlier session now counts only when it worked on the item: Claude Code's own record, a prompt that names it, a command that acts on it, or its branch. One that only mentions it is a second choice, by its name, after New Session. A pull request number alone counts only when the session names its repository, not another owner's of the same name. And New Session always starts a new one: its prompt no longer tells the agent to look for an earlier session and hand over to it.
- A pull request no longer shows and notifies "CI failed" only because a check was cancelled when a newer run of the same workflow replaced it. PullPing now reads up to 100 checks per pull request (was 30), and one it had wrong corrects itself on the first check after the update. Thanks to [@broots144](https://github.com/broots144) ([#43](https://github.com/roypadina/PullPing/pull/43)).
- The Snooze menu of a notification, when opened from the keyboard, is a standard menu: arrows, Return and Esc work.
- Closing Settings no longer undoes a change that `pullping` made to the watched or excluded repositories while it was open.

## [0.15.1] - 2026-12-26

### Fixed
- The menu-bar panel no longer comes back empty. A tooltip that was still about to open when the panel closed brought the panel back without its content.
- A click on **Handle with Agent** or **Resume Session** in the menu-bar panel now says what happens. The card changes to "Starting…" at once and to "Agent running" once its terminal was opened. Before, the button stayed as it was, up to 20 seconds for a closed session, and every further click sent the same request again. Now the same click again starts nothing meanwhile; in Ghostex, a click on a notification's button shows the session that runs.
- When the agent's session has ended, the card says "Agent finished" with the time, for 15 minutes, with the button beside it to resume it. A Claude Code session that is done with its turn but still open says "Agent idle". Codex does not tell, so there the button comes back after a minute and a half.
- The built-in session life note now tells the agent when somebody started the run with a click: it reports the result in a few lines and stays open for the answer, instead of closing at once. A note you edited stays as it is.

## [0.15.0] - 2026-12-26

Going back to 0.14 resets the settings to their defaults, because 0.14 can't read the new ones. Rules, session links and accounts stay, but a rule loses its new choices, such as Applies to and the delay. If you track discussions, 0.14 also starts its list from scratch (read marks, mutes and reminders).

### Added
- **Live connection** for Claude Code: a plugin that ships inside the app keeps each session connected, so a new event reaches the session that handles the pull request at once, whether it is idle or working, without anything being typed into its terminal. Install it with `pullping setup install --claude` (or in Settings → Automations); PullPing never installs it by itself. A closed session is resumed with the event in its prompt. An open one is never started a second time: the event waits and is delivered when the session connects or closes.
- **Notices** when an event can't get through, with the session's name, folder and id and buttons for what you can do: the session has a question open (it reads the event right after you answer), it is open without a live connection, it could not be resumed, it did not read the event, or PullPing stopped trying after 24 hours.
- **Handle with Another Session** on those notices: a new session gets the same prompt, plus a note that it replaces one that could not be reached.
- `pullping live status`, `show`, `retry` and `test` to check the connection, read a delivered event, try a waiting one again and send a test event; `pullping session set --name` names a linked session, and `session show` and `list` say whether it is connected, open without a connection or not running.
- Two prompt texts you can edit in Settings → Automations → Prompts or with `pullping prompts`: `sessionLife` (what the agent does when a round ends, `{session_life_note}` in a prompt) and `takeOver` (the note for Handle with Another Session).
- **Missed runs are caught up.** On each check PullPing also looks at the state: when an automatic review or re-review rule fits an open pull request and its newest commit has had no review and no run, with nothing waiting for it, for 30 minutes, one run is queued the usual way ("missed earlier, starting now" in Activity). At most once per commit, and only for commits that arrive while a rule for them is on: what was there before this update, before an account was added or before a rule was turned on starts nothing, and neither do your own pushes or a rule with Only from. What arrives during a pause is caught up after it. A rule that only listens to review requests runs again this way for a later push, while the request is open and you have not reviewed it.
- **Discussions.** Turn on Track discussions in watched repositories (Settings → Notifications) and PullPing follows the discussions in the repositories you watch: new ones, comments, replies, mentions, marked answers, closed and reopened. They have their own list, and a pop-up for a new discussion, for talk where you wrote and for mentions. What was open before is listed quietly. A fine-grained token needs Discussions: Read.
- **Updates**: a banner when someone else merges, closes or reopens your pull request or issue, or marks an answer. Settings → Notifications → Updates picks the events (pushes, CI results, labels, titles and draft changes are off until you tick them) and whether they come as a banner, an alert or not at all. An update never puts anything in Needs Me.
- **Waiting for My Reply** in Needs Me: open issues and discussions in repositories you own where someone else wrote last. Bots don't count (a switch in Settings → Notifications adds issues a bot opened and nobody answered), and reading an item doesn't take it off, your reply does. It counts in the menu bar like the other reasons, so the number can go up once with this update; Settings → Menu Bar turns it off, in the list too.
- **Applies to** for rules and Handle with Agent: pull requests, issues, discussions (`--applies-to`). Every rule you have, and Handle with Agent, stay on pull requests and issues until you tick Discussions.
- **Draft a Reply in Background** on an open discussion: your agent reads it with read-only tools and writes a reply; you edit it and click Post Comment. Nothing is posted without that click. New prompt text Discussion activity (`pullping prompts show discussion`).
- `pullping session`, `hook`, `pr`, `activity`, `run`, `live` and `background` take a discussion's address. Discussion 43 and issue 43 of one repository are kept apart everywhere.
- **Every setting from the command line.** `pullping settings` now covers the automations' settings, Open With, prompts and the switches it could not reach before (menu bar icon, update checks, usage data, Open at Login). `list` and `describe` show the value, default, allowed values and what it does; `set` takes `a,b,c`, `--add` and `--remove` for lists; `export` and `import` move everything to a file and back, with `--dry-run` and never a token. A refused value names the allowed ones.
- `updateKindsByRepo` gives a repository or owner its own Updates checklist (`pullping settings set updateKindsByRepo …`).
- **Rules can wait before they start.** Wait before starting in the rule editor (`--delay 30m`, `2h`, `1d`, at most 7 days; off by default) holds an automatic run. More events in that time are the same run, and when the time comes it starts only if the pull request still asks for it, on its newest commit; otherwise Activity says why. The pop-up and the details show "Starts at 14:30" with Run Now and Cancel; `pullping runs --waiting` and `pullping run now|cancel <id>` do the same.
- Prompt placeholder `{item}`: pull request, issue or discussion.

### Changed
- **A new look** for the menu-bar panel and the notifications, light and dark. The panel opens with one sentence ("10 of 20 need you") and a ring that shows how much of your list needs you. The first item says what to do next, with its button. **Handle with Agent** (or Resume, or when a waiting run starts) is on every card and every notification an agent can take, closed or open, and leads the buttons. Each item has a circle: its colour says whose turn it is, its icon whether it is a pull request, a review, an issue or a discussion. A click opens an item's details with its buttons on top; in a long list, what waits on others folds into one line; the filters show their counts, a quiet line says how old the list is or that you are offline, and the header shrinks as you scroll. Notifications say what happened in one plain sentence. Their styles and timing are the same. Every button says in a tooltip what it does, with its shortcut; an agent's button also which agent, and whether it resumes or starts new.
- A change made with `pullping` reaches the running app at once instead of within 30 seconds, and a change made in Settings at the same moment no longer replaces a whole list or group: both stay.
- An event for a linked session that is open is handed to it instead of asking you; it is no longer held until you close it. A session that is working takes it at once, also within 10 minutes of the last run.
- PullPing sees open sessions under every `~/.claude*` configuration folder, not only `~/.claude` and `$CLAUDE_CONFIG_DIR`.
- The built-in prompts say what to do when a round ends through `{session_life_note}`. Prompts you edited are left as they are.
- A push to a stack of pull requests (one's base branch is another's head) now starts one automatic run for the whole stack instead of one per pull request. It waits until the pushes have been quiet for 3 minutes (15 minutes at most), covers every pull request that moved, and links them all to the session that does it.
- A re-review rule that resumes the linked session (**My review** approved, commented, changes requested, or changes requested or commented) now starts a new session on a pull request with no linked session.
- **Runs per pull request** goes up to 50 (was 10), in the rule editor and `--repeat`. The defaults are unchanged.
- No review reminders while it is the author's turn: when your last review or comment is newer than the latest commit, the latest review request and the author's last comment, review or reply. They come back once the author does one of those. The pull request stays in Needs Me and in the counts, unread state and automatic runs don't change, and bots and other reviewers don't count.
- Review reminders slow down to one a day for a pull request whose current head commit one of your review rules already started an agent on, stack runs included. A review that found nothing new posts nothing, so the request stayed and the reminder came back every hour. New commits, a new review request or a new comment bring back the usual interval, and the pull request stays in every list and count.

### Removed
- PullPing no longer sends text to a session through Ghostex; Ghostex is only used to open a session and bring its window to the front. The **Go to Session** offer for an open session is gone with it.
- The **Focus the session if it is already running** switch of a Ghostex entry under Open With. `pullping targets --reuse` is still accepted and ignored.
- The **detail card** that opened beside a notification under the pointer: it repeated the notification. What only it had, the checks' result and the approvals, is in the open notification.

### Fixed
- A push, review request or comment within 10 minutes of a rule's last run on the same pull request no longer gets lost. The run waits and starts once, on the first check after the 10 minutes, for the newest commit; several events in that time become one run. Activity says until when it waits. It is dropped, with a line in Activity, if the pull request was closed, merged or muted, the rule no longer matches, or a run already covered that commit. Your own comments and reviews never queue a run.
- A push while the first review of a pull request still runs no longer goes unnoticed. A session with a live connection is told at once; either way the run waits until that review is posted, or 30 minutes after it started (or after the last such notice), then one re-review starts for the newest commit, unless the posted review covers it. If no review was posted, the first review's rule runs again, once. Activity says that it waits and how it ended.
- A push that dismisses your approval (a GitHub setting) now runs the rule for pull requests you approved. It never ran there before, because GitHub shows the review as dismissed.
- A rule whose starts failed 3 times on a pull request no longer stops there without a word, and no longer for good: Activity has a line, one notification shows the last error with **Run Anyway** and **Open Settings** (one for all pull requests that fail with the same error), and a new commit gets three new tries.
- Activity now also says why an automatic rule did not start when Background Runs are off or that review was already done, and when a rule for the linked session finds no link.
- An automatic run stopped by its rule's runs per pull request no longer goes unnoticed: Activity has a line for each, and one notification per pull request and rule says the limit was reached, with **Run Anyway** and **Open Settings**.
- Runs per pull request no longer starts over on an open pull request once 500 newer runs have pushed its runs out of the history.
- Re-review rules no longer skip a pull request without a word once its session link is removed.
- A pop-up says what a waiting run is waiting for, and a review reminder for it has the run's button.
- A GitHub App token (`ghu_`, `ghs_`) no longer shows "Missing repo scope": it has permissions, not scopes. When GitHub refuses part of a refresh to a fine-grained token or a GitHub App, the account now shows "Missing permission", or "Missing Contents permission" when commits on private repositories are refused, instead of "Missing repo scope". Thanks to @broots144 (#39).
- The fine-grained token instructions now list Contents: Read, which commits on private repositories need.
- CI status on private repositories no longer needs access to code: a read-only GitHub App token without Contents (with Checks: Read and Commit statuses: Read) now shows it, for pull requests already tracked from their next update on. Thanks to @broots144 (#40).

## [0.14.1] - 2026-12-22

### Changed
- Usage data (when on) also says how the app was installed (Homebrew or download), Sparkle's update settings, launches and whether the last run quit normally, how often Settings, the Guide and What's New are opened, and more of your settings as on/off, choices or counts (never repositories, accounts, prompts or paths). README › Privacy lists every field.

### Fixed
- Usage data reported the old "Show in the Menu Bar" value instead of the live one.
- A session link, queued run or waiting run with an agent or event kind this version doesn't know (written by a newer PullPing) no longer empties the whole list. The rest stays, and the unknown entry, like an unknown agent or event kind on a rule, is kept in the file instead of being lost on the next save.
- When Ghostex doesn't answer whether a session is already open, PullPing asks once more and then no longer starts a second copy of it: a click reports that Ghostex did not answer, and an automatic run asks instead and waits.

## [0.14.0] - 2026-12-17

### Added

- **Open without showing**: a session PullPing opens can come to the front (Open & Show) or open without bringing its app forward (Open Without Showing). Pop-ups get an eye button next to their main run button, and the Handle with Agent and Run Automation menus get an Open Without Showing section; the plain buttons still open and show. Settings › Automations › Automatic runs sets what runs that start on their own do, and a rule (Opens), an agent hook or a linked session can choose its own (a linked session's choice wins when a run resumes that session). On the command line: `pullping automations focus show|keep`, `--focus show|keep|default` on `rule`, `hook` and `session set`, and `--focus show|keep` on `run`, `session resume` and `handler run --dry-run`; `rule show`, `session show` and dry runs print it. In Ghostex the new session stays off-screen; Terminal, iTerm2 and Ghostty open their window without bringing the app forward (if that app is already in front, its new window takes the keyboard); a custom command opens as its line says.
- Rules: **My review › Changes requested or commented** (`--my-review not-approved`) runs a rule while your latest review of the pull request asked for changes or only commented, so one re-review rule covers the author pushing or re-requesting review after either.

### Changed

- An automatic run that would resume a session already running in Ghostex still shows its offer, and now also waits: it starts once, on the first check after that session is closed in Ghostex (within a day; a sleeping session still counts as open), and shows in Recent Runs and `pullping runs`. It is dropped if the rule no longer matches, or if the rule ran on that pull request in the meantime (for example from the offer's button).

- The support card no longer shows up right after an agent run starts (for example a waiting run starting when you close its Ghostex session); it tries again after your next merge or approval.

### Fixed

- Runs that start on their own no longer bring their new Ghostex session to the front while you work in another session or app: PullPing itself focused every session it created in Ghostex. Automatic runs now open without showing by default (Settings › Automations › Automatic runs brings back Open & Show).
- When Ghostex does not answer, a run that would open a new Ghostex session now says Ghostex did not answer, instead of asking you to open a folder in Ghostex.
- Resuming a session that is already open in Ghostex no longer counts as done when PullPing could not send it the prompt: the run is recorded as failed, the pop-up says so, it does not count toward the rule's or hook's run limit, and `pullping session resume` exits 1 instead of saying it sent the line.
- A run that failed to start (say, Go to Session could not send the prompt) no longer counts as done for its pull request event: a run waiting for that Ghostex session still starts once the session is closed, at least 10 minutes after the failed try.

## [0.13.3] - 2026-12-17

### Fixed

- Rules that resume a pull request's linked session could stop running on it: when a Ghostex coordinator session ran `pullping session set` for itself, it took the link from the thread that did the work, and because a coordinator never stops running, every later run on that pull request became "session is running in Ghostex: asked instead". `pullping session set` now refuses a Ghostex coordinator linking itself (exit 1, one line saying why), and `pullping hook add|edit --session` from a coordinator keeps the hook without the link; a coordinator can still link one of its threads. A link a coordinator already holds stays until a thread links itself or you run `pullping session rm --pr <url>`.

## [0.13.2] - 2026-12-15

### Changed

- What's New now ends with a "Fixes in this update" page that lists the bug fixes of each release, starting with the fixes from 0.13.1.
- Pop-ups now end with a "Next:" line that says what the pull request or issue needs from you ("Review it", "Fix the failing checks, then push", "Update the branch and resolve the conflicts", "Merge it"…), or "Nothing to do" after a merge or close. On a pull request that is already merged or closed, the line says so.
- Merges and closes read as what happened: "sam merged it", "sam closed it without merging" (title "Closed without merging"), and an issue's "closed it as not planned".

### Fixed

- Closing (or merging) a pull request could pop up "Conflicts with base — update the branch" right after: GitHub keeps reporting a closed pull request as conflicting once its base branch moves on. A merged or closed pull request no longer raises conflict, CI, review or ready-to-merge pop-ups, and a conflict or CI pop-up still on screen goes away when its pull request is merged or closed. Comments and mentions on it still notify you. A reopened pull request that conflicts notifies you, once per commit.

## [0.13.1] - 2026-12-14

### Added

- `pullping settings set autoRunsPerPoll <1|2|3|5|10>`: how many automatic runs start per check (default 3); the rest queue.

### Fixed

- When more than 3 automatic runs matched in one check (for example 4 review requests arriving together), the extra ones turned into a Run button and never started on their own. They now queue and start on the next checks, and the Activity log shows a "queued" line for each. The queue survives quitting PullPing. A queued run that no longer fits (rule turned off or removed, already ran, pull request muted, snoozed or no longer tracked, account turned off) leaves the queue; one whose rule now asks first shows its pop-up with the Run button again.

## [0.13.0] - 2026-12-14

### Added

- When several updates are stacked in one pop-up, the header has a **Dismiss All** button that clears every update (also those under "+N more") and closes the pop-up, and each row has its own ✕ (VoiceOver: "Dismiss <title>") that works without opening the row. Dismissing the last row closes the pop-up.

### Fixed

- Building on Xcode 27 works again: the Liquid Glass icon is compiled from an absolute `AppIcon.icon` path (Xcode 27's `actool` fails on a relative one and the build silently shipped without the icon).
- The update window (Check for Updates…) now closes the status panel right away, like every other window opened from it.

## [0.12.2] - 2026-12-13

### Changed

- When an automation or Handle with Agent starts an agent on a pull request, its pop-up (or its row in a group) stops asking: the buttons give way to a status line ("Starting…", then "Agent running · … in Ghostex"), and the pop-up goes about 5 seconds later. If the run can't start, the line shows the error and the pop-up stays until you close it.
- Handle with Agent's default prompt asks a new session to link itself to the pull request, to clean up the branches and worktrees it made, and to end once nothing waits on you (or ask and wait when something does). A prompt you edited stays as written.

## [0.12.1] - 2026-12-13

### Added

- Every pop-up now shows the app's icon and name at its top left, so you can tell which app it comes from.

### Fixed

- The bug report's title hint no longer shows another app's example.

### Changed
- The daily usage report also says which of my other apps are installed on the same Mac (app names from a fixed list, nothing else), so I can see which apps are used together.

## [0.12.0] - 2026-12-12

### Added
- **Report a Bug…** and **Request a Feature…** in the menu: write it in the app and it becomes a GitHub issue, no GitHub account needed. You choose whether to include the app and Mac details (versions, number of accounts, phone push on/off, agent rules on/off).
- Now and then, after a pull request of yours is merged or approved, a small card asks whether anything is broken or missing. "Don't Ask Again" stops it for good.
- Anonymous usage data, sent once a day (app and macOS version, which features are on, counts such as pop-ups shown). Turn it off in Settings → General → Usage Data. Details in the README.

### Changed
- The Ko-fi card now says "at most 3× a year for a tip".
- After you send a bug report, the Ko-fi card waits until the next version or 30 days.
- Tipped on Ko-fi? Add your Ko-fi name to a feature request and it goes to the front of the queue.

## [0.11.0] - 2026-12-11

### Added
- **Pop-ups say who did what, where.** The state line shows who and how long ago; under the title come the repository and number and the head branch (issues: who opened it); then who said it where ("sam mentioned you in a review on src/sync/job.go") and what was said, as plain text (links read as their words, no markdown or bot boilerplate), your @login highlighted and, for a mention, the paragraph that names you first.
- A real sentence per notification type: which checks failed, who approved and how many checks passed, who asked for your review, what was pushed after your review, how long a review has waited, conflicts with the base branch.
- **Hover a pop-up or a group row for a detail card** on its left: the full title, repository, branch, author, the quote at length, and chips for age, CI and approvals. The pop-up itself never resizes.
- **Snooze brings it back.** The pop-up's **Snooze ⌄** menu hides it now and shows the same pop-up again In 15 Minutes, In 1 Hour, In 3 Hours or Tomorrow at 9:00, marked "⏰ Snoozed … ago" (no second phone push); **When it changes** waits for the next update; **Mute this PR…** silences it. The main window's Snooze is unchanged.
- Tooltips on every pop-up button, and the pointing hand on buttons, group rows and menu items.
- **Ignore bots** (`pullping settings set ignoreBots true`): events by bots and CI results stay silent, like your own.
- Rules can depend on your own review (**My review**: none, changes requested, approved, commented; `--my-review`).
- A rule's repositories can leave some out: `!owner/name` and `!owner/*`.
- `pullping settings`, `pullping accounts`, `pullping pr` and `pullping repos`: every app setting and switch from the command line; the app picks up the changes within 30 seconds. `pullping settings list` shortens the ntfy topic; `settings get ntfyTopic` prints it.
- The support receipt also lists **Agent runs started** (rules, Run and background runs that started; hidden at zero).
- `pullping analytics`: local pop-up usage per reason and event kind (shown, acted, ignored, time to act), runs per automation and window opens. Never leaves the Mac; no titles or text.
- **Linked sessions of finished pull requests clean themselves up** (Settings → Automations → Linked Sessions, on, after 14 days): once a day, also for pull requests PullPing no longer tracks (looked up on GitHub; one it can't look up stays); `pullping session prune [--older-than <days>] [--dry-run]` does it now.

### Changed
- **The Island is the default pop-up for every case** and is drawn open (no pill to point at first); the group block has the same dark look. Settings → Pop-ups still offers Hairline and Capsule per case.
- Group rows show the title, repository and branch closed (~80 pt); the row's main button (Resume Session, Handle with Agent) moves into the open part with the rest, under a quote of up to five lines.
- The new-commits guard (offer instead of running a rule automatically) applies only to your own pull requests.
- The support receipt's **Kept quiet** now also counts bot and CI events that Ignore bots kept silent.
- What's New: a page for snoozed pop-ups; the pop-up style pages describe the Island default.

### Fixed
- A pop-up with several updates showed the latest update's text under the title of a different one; the text now comes from the same update as the title, and the rest read "+N more: …".

## [0.10.0] - 2026-12-10

### Changed
- **Several pop-ups at once now arrive as one group; click a row to open it.** Two or more notifications on screen together share one card that never moves other windows: newest first, up to five rows plus "+N more", growing downward from a fixed top. Each row keeps its own buttons (Open, Run, Snooze, Mute, Dismiss); changes requested, CI failures, conflicts, Run offers and PullPing's own messages start open. Choose **Click to expand** (default) or **Always expanded** in Settings → Pop-ups → Updates in a group. A single notification keeps its own style and still opens when you point at it. While you point at a notification, new ones wait (up to 10 seconds), so nothing moves under the pointer.
- The support card's title says what it counts: "N updates pinged since <date>". A card that a notification, a window, sleep or lock closes within 10 seconds no longer counts toward its 3 asks a year.
- PullPing's own messages join the group instead of stacking beside a notification, and **Preview** in Settings → Pop-ups sets a real notification aside until you close the preview.

### Removed
- The push-down stack of notification panels, the Group bursts into a Digest switch (two or more is always a group now; a saved Off is ignored) and the "N more" summary panel with its style setting.

### Fixed
- A notification you were pointing at no longer moves when another one above it hides: only one notification panel is ever on screen.

## [0.9.1] - 2026-12-10

### Changed
- What's New after updates is always on; the Settings switch is gone.

## [0.9.0] - 2026-12-10

### Added
- **Pop-up styles.** Notifications come in three styles: **Hairline** (a full card), **Capsule** (a one-line pill) and **Island** (a dark pill). Point at a pill to open it (the panels below it move down to make room), or click its pin to keep it open. Each kind of notification has its own style: reviews and fixes as a Hairline card, mentions and ready-to-merge as a Capsule, quieter updates as an Island. Change any of them in Settings → Pop-ups, with Preview and Restore Defaults.
- **Digest.** When two or more notifications are on screen together, they share one card: newest first, one row per pull request or issue with its own Open or Run button, and "+N more in the window" past five. A single notification keeps its own style. Turn it off in Settings → Pop-ups → Group bursts into a Digest.

### Changed
- Notification panels use the new styles. State is always shown with a symbol and a word, never colour alone; Increase Contrast, Reduce Transparency and Reduce Motion are honoured.
- The Settings window is wider (650 pt) to fit the new Pop-ups tab.

## [0.8.1] - 2026-12-09

### Fixed
- Resume Session on a session already open in Ghostex works again with newer Ghostex versions, which answer with a "switch to session" notice instead of focusing it. PullPing took that as "not running" and started a second copy, which failed with "session … is open in another process".

## [0.8.0] - 2026-12-08

### Added
- **PullPing Guide.** A short paged tour of the menu-bar panel, accounts, Needs Me, notifications, the window, Remind Me and Handle with Agent. It opens once on a fresh install, after the Welcome window; open it any time with PullPing Guide in the icon's right-click menu, the Help menu, About or Settings → General. Skip closes it on any page.
- **What's New after updates.** When an update brings new features, a short What's New window shows them, once. A launch at login opens nothing; the icon's right-click menu marks "What's New in PullPing" as New until you open it. Turn it off in Settings → General → Show What's New after updates.

### Changed
- The Ko-fi card waits while the Guide is open and for a day after the Guide or What's New opened by itself.

## [0.7.6] - 2026-12-08

### Added
- **Resume note.** The sentence a resumed session gets in `{resume_note}` is now yours to write: Settings → Automations → Prompts → Resume note, or `pullping prompts set resume --text …` (`reset resume` goes back to the built-in). Placeholders work in it as in a task text.

## [0.7.5] - 2026-12-07

### Fixed
- An account no longer shows "Failed: HTTP 502" for a few minutes at busy times of day. PullPing's PR and issue searches went to GitHub as one request, which could take longer than GitHub's 10-second limit; each search now goes as its own short request.

## [0.7.4] - 2026-12-07

### Fixed
- A passing GitHub server error (HTTP 502, 503 or 504) no longer shows "Failed" on an account and pauses its checks: PullPing retries the request once after a few seconds.

## [0.7.3] - 2026-12-07

### Changed
- Resuming a session that is already open in Ghostex now sends it the prompt (with Return) and asks it to recheck the pull request, instead of only typing the line into its input for you to send.

## [0.7.2] - 2026-12-06

### Fixed
- Review reminders no longer arrive minutes after you approved a pull request. A reminder now fires only right after a fresh check of GitHub, on data at most a minute or two old, not up to one check interval old.
- An open notification no longer piles up a "still waiting on your review" line for every reminder; the newest reminder replaces the last one.
- Review notifications left on screen (review requested, reminder, re-review needed) now go away by themselves once the pull request no longer waits on your review (approved, request removed, merged or closed), and the "+N more" count drops those pull requests too.

## [0.7.1] - 2026-12-05

### Fixed
- The menu bar icon no longer has a hover tooltip. On macOS 27 a menu-bar tooltip could get stuck and show up later in the middle of the screen, away from the icon. VoiceOver still reads the icon's state.

## [0.7.0] - 2026-11-15

> **Before you update:** going back to 0.6.1 afterwards resets PullPing's settings to their defaults and makes it sync your pull requests again from scratch (silently, without notifications). Accounts, automations and the activity log are kept; an older version still opens every automation in the same app, but once it saves a change, the Open With list is rebuilt from the apps in use (names and order lost) and your own scenario prompts are gone.

### Changed
- **Lists sort by whose turn it is.** The sidebar (and the menu-bar panel's filter) now has **Needs Me**, **My Pull Requests**, **Reviews**, **Issues**, **Watching**, **Closed** and **Muted & Hidden**, plus Activity. My Pull Requests splits into **Your Turn** (changes requested, CI failed, conflicts, or approved and ready to merge), **Waiting on Others** (reviewers, CI, auto-merge) and **Drafts**; Reviews into **Needs Your Review**, **Team Requests** and **Reviewed**; Issues into **Assigned to Me**, **Opened by Me**, **In My Repositories** and **Mentioned**. Needs Me gathers everything waiting on you in one list, oldest first, and is what the menu-bar number counts. Search covers every row. The Done group is gone: merged and closed items are under Closed, open ones stay where they belong.
- **Notifications only when something needs you.** A panel now appears only for a review or re-review asked of you, changes requested, CI failed or conflicts on your pull request, a mention, an assignment, a new issue in your repositories, new comments on your pull requests and issues, or your pull request becoming ready to merge. Merges, CI passing (unless it makes your pull request ready to merge), new commits, labels and the rest go to **Activity** without a notification. The panel's title says what is asked of you ("Re-review needed", "Ready to merge").
- **Settings → Notifications** has one row per reason (Off, Banner or Alert) instead of two 19-row tables. Your earlier choices carry over: each reason takes the stronger of the old styles behind it, and anything you had turned off stays off. Phone pushes are unchanged and still chosen per event.
- **Activity** is a read-only log: a filter button in the toolbar (All, Needs Me, My PRs, Reviews, Runs; filled while filtering), a **New** section for entries since your last visit (and a dot on the sidebar row), chips for Notified, Phone and runs, and Copy Link in the row menu.
- Rows show one status chip that says whose turn it is: "Review requested by @carol", "Re-review · 2 pushes since your review", "Changes requested by @carol", "Approved · Ready to merge", "Waiting on @alice, @bob", "You approved · updated since"…
- Review reminders also cover re-reviews, and team requests while their notification is on.
- **What the agent is asked depends on what the pull request needs from you.** The default Handle with Agent prompt (and a new rule's) ends with the task of its scenario: review requested, re-review, changes requested, new comments or a mention, CI failed, conflicts, ready to merge, assigned, or anything else. The built-in tasks ask the agent to explain and propose, then wait for your OK (for a review: draft it, don't post it), instead of "work out what it needs and do it". A prompt you edited is kept as it is; add `{task}` to it to use the scenario's task.
- The pull request's right-click menu has **Handle with Agent ▸** with all its choices; **Run Automation ▸** keeps rules and hooks. The handler editor no longer has Open in (it uses the default under Open With), and a rule's Open in picks one of the Open With entries.
- `--launcher` on `pullping rule|hook|handler` picks (or adds) the matching Open With entry; `pullping handler set --launcher` makes it the default.
- Ghostex: a session PullPing starts there comes to the front. Resuming a session that is already open in Ghostex focuses it instead of starting a second copy, and types one line into its input (without pressing Return) that points at the prompt; `pullping session resume` does the same instead of refusing. An automatic run never types into an open session: it asks with a **Go to Session** button instead.
- **Selecting a pull request in the window marks it read at once** (it was after 1 second). Settings → General → Inbox → **Mark as read when selected**: Immediately, after 1, 2 or 5 seconds, or Never. In Needs Me the selected row now stays in place until you move on, even when reading it ended its reason (a mention, new comments, a reminder).
- **Snooze** is **Snooze Notifications** in the menus (the panel button still says Snooze…), so it reads apart from Remind Me. Needs Me's third section **Mentions & Assigned** is now **Mentions, Assigned & Reminders**, and Needs Me gains **Issues in My Repositories**.
- **Interface polish.** A new **Settings → Menu Bar** tab holds the icon, its count and dot (General no longer scrolls); Settings → Automations lists Rules right after Handle with Agent and folds the scenario prompts into one row; removing a rule asks first; the panel header gives the breakdown its own full-width lines; the detail pane keeps Open in Browser and Mark as Read and puts Mute, Hide, Snooze and Stop Tracking under **⋯**; **Run Automation ▸** is also in the Pull Request menu; collapsed groups show a chevron in the panel too.
- New **Settings → Repositories** tab: Track Issues, Track Issues in My Repositories and Other Repositories moved there from General.

### Added
- **Select several pull requests at once** (⌘-click, ⇧-click, ⇧↑/⇧↓, ⌘A) in the window and the menu-bar panel; every row action and the **Pull Request** menu act on the whole selection. With two or more selected the detail pane shows "N Items Selected", what they need, and Mark as Read, Open in Browser and More. A multi-selection is never marked read by itself, and opening more than 10 in the browser asks first.
- **Mark as Unread.** Mark as Read turns into **Mark as Unread** (⇧⌘U, the same command) once an item is read: its dot comes back, and if a mention, a comment on your pull request or a reminder had put it in Needs Me, it is back there and in the count.
- **Remind Me ▸** (row menu, Pull Request menu, the detail's ⋯ menu): in 1 hour, in 3 hours, tomorrow at 9:00, next week at 9:00, or **Custom…** (⌃⌘R) for any date and time. A row shows "Remind Tomorrow, 9:00 AM" until then. When it is due the item becomes new and needs you again: a "PullPing reminded you" entry in its activity and in Activity, a **Reminder** chip, a place in Needs Me (and the count), an Alert panel titled **Reminder**, and the phone if you tick **Reminder** in Settings → Phone. Reading the item ends it. Unlike Snooze, which keeps an item quiet until a time and does nothing then, a reminder brings it back to you. Mute still silences the panel.
- **Settings → Shortcuts** lists every shortcut. New menu shortcuts **⌃⌘M** Mute, **⌃⌘H** Hide and **⌃⌘R** Remind Me ▸ Custom…, and **single keys** while a pull request list has focus (window and panel): **O** open, **U** read/unread, **M** mute, **H** hide, **R** Remind Me (one switch turns them off). They work on non-Latin keyboard layouts too. To change a menu shortcut, use System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts.
- **Numbers and dots.** Every account segment, filter (also inside the panel's filter menu) and sidebar row shows how many items need you (the number) and a dot when something there happened that you have not opened yet: a comment, a review, CI, a merge or a new request, by someone else. The menu-bar icon's dot shows while anything is new (Settings → Menu Bar → **Show a dot for new activity**, on by default); the panel header says how many ("2 new"); a collapsed account, Drafts, Waiting on Others or Reviewed shows a dot when it holds something new. A dot goes when you open the item, select it in the window or mark it read, not when you open the panel; muted, hidden and snoozed items light no group dot. Numbers inside the app now always count what needs you, also when the menu-bar count is All unread or Off.
- **Background runs and drafts** (off by default: Settings → Automations → Background Runs, `pullping background on`). **Review in Background** and **Summarize** in each pull request's Handle with Agent menu, and rules with `--background review|summarize`, start Claude Code without a terminal (Codex: not yet, a run is refused; it still opens in a terminal). It only reads: PullPing fetches the diff and discussion first, and the agent gets read-only file tools (`--restricted --safe-mode --tools Read,Grep,Glob`, no MCP, no CLAUDE.md; needs Claude Code 2.1.248 or later). The run ends in a draft: **Review draft ready** with Review Draft…, Open Session and Discard. In the draft window you edit the review and choose Comment, Request changes or Approve (Comment is preselected when the diff was too large to send whole, and the window says how much the agent saw); **Post** sends that one review with the account's token, pinned to the reviewed commit. This is the first time PullPing writes to GitHub, and only on that click: approvals and change requests are never automatic, no setting or command posts, and the first post per account asks once. 2 runs at once, 20 a day, 10 minutes each. `pullping background run|list|cancel|status`, `pullping drafts list|show|discard`.
- **New issues in your repositories.** PullPing now also tracks every open issue in the repositories your accounts own (Settings → Repositories → **Track Issues in My Repositories**, on by default; **Other Repositories** adds `owner/name` or `owner/*`). A new issue pops a **New issue** notification, counts in Needs Me (**to triage**) until you read it, and stays under **Issues ▸ In My Repositories** while it is open. Issues that were already open are listed without a notification. Replies on those issues notify like comments on your own.
- **Agents on issues.** New event **New issue** (`issueOpened`, `pullping kinds`) for rules, hooks and Handle with Agent; a **New issue** scenario prompt (`pullping prompts show issueTriage`); **Triage in Background** (and `--background triage`) drafts a reply you can edit and post as a comment from the draft window, below the kind of issue and the suggested labels. Labels and closing stay suggestions.
- **Mute a repository.** Right-click a pull request or issue ▸ **Mute owner/name** (also in the Pull Request menu): everything in that repository, new items too, stays listed but never notifies, never counts and never starts an automation on its own. Unmute it the same way or in Settings → Repositories; Edit ▸ Undo reverses it. One item can still be unmuted on its own.
- **Excluded Repositories** (Settings → Repositories): leave repositories out of Issues in My Repositories.
- **Repository filter.** The main window's toolbar (and View ▸ Repository) and the menu-bar panel's filter menu can show one repository only. Counts and notifications do not change.
- **Let your agent set it up.** Settings → Automations → **Copy Setup Prompt** (or `pullping setup prompt`): paste it into Claude Code or Codex and it walks you through every option, one question at a time, following the guide inside your copy of PullPing (`pullping setup guide`, also [docs/agent-setup.md](docs/agent-setup.md)). It never turns on automatic runs or the search through your agent history without your yes. `pullping setup status` shows what is set.
- **Open With.** Settings → Automations → Open With (`pullping targets`): up to 5 places where agent sessions open (Terminal, iTerm2, Ghostty, Ghostex or your own command line); the first is the default. Notification buttons use it; a new chevron next to them, the pull request's **Handle with Agent ▸** menu, the detail toolbar and the **Pull Request** menu offer every place. In Ghostex, focusing a session that already runs there is a setting of the entry. Rules can pick one (`--target`).
- **Resume Without Prompt** in those menus and `pullping session resume --no-prompt`: continue the linked session without sending it anything.
- **Prompts.** Settings → Automations → Prompts (`pullping prompts`) shows the task text of each scenario and lets you write your own, with a preview of the whole prompt. New placeholders `{task}`, `{scenario}`, `{scenario_label}`, `{resume_note}`, `{event_url}` and `{reviewed_sha}`.
- `pullping handler run --pr <ref> --dry-run` prints what a Handle with Agent click would start; `pullping run --scenario <id>`; `pullping --version`.
- **Re-reviews.** A pull request you reviewed is back in Needs Me when you are asked again, or when you requested changes (or your approval was dismissed) and the author pushed since, even without a new request.
- New reasons **to re-review** and **with conflicts** in Settings → Menu Bar → Count in the Menu Bar, and a **Conflicts** event (`pullping kinds`) when your pull request starts conflicting with its base branch.
- **Ready to merge** event (`pullping kinds`) when your pull request becomes mergeable after GitHub finishes checking it, so the notification no longer goes missing when CI passed before the merge check was done.
- A one-time note after the update explains the new lists and notifications.
- **Ko-fi support card.** Once in a while, after a pull request of yours is merged or approved, a small receipt card asks for a tip. It shows about 10 seconds after you close the menu-bar panel on a calm look: no account error, no review asked of you, nothing to fix on your pull requests, no reminder due, and in the last hour no failed CI or change request on yours and no failed run. It never shows before PullPing has pinged you more than 50 updates (counted from the version that added this card) and at least 7 days have passed, and at most 3 times a year. "Ask me in 2 weeks" snoozes it, "Nope, don't ask again" keeps it away until the next major version, and a tip keeps it quiet for 6 months. A new notification panel, a PullPing window, an update alert, sleep or a screen lock closes it as a snooze; so does leaving it unanswered for 5 minutes, or stepping away. It never takes keyboard focus: the same three answers are at the top of the right-click menu while it shows. Hold ⌥ in that menu for **Show Support Prompt Now**, a preview that changes nothing. The counts stay on your Mac.

### Fixed
- Opening Activity no longer crashes PullPing when it trims entries older than the keep period.
- The menu-bar panel closes when you click anywhere else (another app, the desktop, another menu-bar icon), press Escape, or switch apps.
- Menus in the menu-bar panel (the filter, ⋯) open on the first click instead of closing at once, and the filter menu shows each group's number and a dot for new activity.
- Settings, the main window and Check for Updates… open in front of the current app instead of behind it.
- Ghostex shows up under **Open in** again: Ghostex 11.5 changed its app id, so PullPing thought it was not installed and every Ghostex run failed.
- Runs in Ghostex start for real: since Ghostex 11.5 `ghostex terminal` only added a session that never started, so Resume Session and Handle with Agent looked successful and nothing ran. PullPing now uses `ghostex create-session --start` in the Ghostex project that holds the folder.
- A run that doesn't start (app not installed, folder missing, Handle with Agent off, no linked session, limits reached) now says why in a notification panel instead of only beeping; Recent Runs and Activity keep the detail.

## [0.6.1] - 2026-11-04

### Added
- **Check for Updates…** button in Settings → General → About, next to the About and Welcome Guide buttons.
- The menu-bar icon's right-click menu has **Check for Updates…**, which becomes **Install Update X.Y.Z…** once PullPing has found a newer version.

## [0.6.0] - 2026-11-04

### Added
- Updates from inside the app. PullPing checks for a new version once a day and asks before installing it; tick "Automatically download and install updates" in that prompt to skip the question next time. The check downloads the release feed from GitHub and sends nothing about you. Check by hand with **Check for Updates…** in the About window. Updates are signed, and installing one this way needs no `xattr` step.

## [0.5.0] - 2026-11-02

### Added
- **Agent automations.** PullPing can start Claude Code or Codex in a terminal (Terminal, iTerm2, Ghostty or Ghostex, whichever are installed, or your own command line; `pullping launchers`) when a pull request event arrives. Write rules in the new **Settings → Automations** tab: the kinds of event, Any / Mine / Others, optional repositories and logins, a prompt with placeholders, a working directory, the agent (with an optional wrapper command) and where it opens. **Try with Latest Pull Request** checks a rule right away; **Recent Runs** shows what started and what failed.
- **Agent hooks and the `pullping` command.** `pullping hook add --pr … --on … --session …` lets an agent ask to be resumed on one pull request or issue, for example when it is approved or commented on. Agents get everything the Automations tab does: `pullping rule` and `pullping hook` `add`, `edit`, `show`, `list`, `enable`, `disable` and `rm`, `pullping run` (Run Automation, with `--dry-run`), `pullping runs` (Recent Runs), `pullping automations on|off|status` and `pullping kinds`; every reader and writer takes `--json` in the shape `automations.json` stores. The app picks changes up within 30 seconds, also when it was closed. Automations written from the command line are marked **CLI** in Settings, and the first time one is set to run automatically a notification says so. The command is the app binary itself, so the Homebrew cask links it as `pullping`; any other word after it is a command, never a second copy of the app. A Claude Code skill with the recipes is in `docs/claude-skill/pullping`.
- **Handle with Agent.** Turn it on in Settings → Automations (or `pullping handler on`) and the notifications you pick (Edit…, or `pullping handler set --on <kind,…|all>`; by default the ones an agent can act on, not CI passed, new commits, merges, closes, drafts, title or label changes), and the pull request's menu, get a **Handle with Agent** button: one click starts your agent on that pull request or issue with a prompt you can edit, in the agent, terminal and folder you pick. When the pull request has a linked session the button becomes **Resume Session** and **New Session**. It never runs on its own.
- **Linked sessions.** An agent links its session to a pull request with `pullping session set --pr <url> --session "$CLAUDE_CODE_SESSION_ID" --quiet` (also `hook add --session`), and every new Claude Code session PullPing starts on a pull request links itself. The link keeps the folder the session was started in, read from its transcript, so Resume Session finds it. A rule can resume the linked session (**The pull request's linked session**, `--session linked`). Links show in Settings → Automations → Linked Sessions and the main window's detail (`pullping session list|show|rm`) and expire after the pull request is merged or closed, or after 30 days.
- **Repository folders.** The working directory defaults to `{repo_dir}`: the repository's folder under Settings → Automations → Repository Folders (default `~/Code`; add as many as you keep repositories in), else a fallback folder (default `~`), so a run never fails only because a repository isn't cloned. `pullping automations folders list|add|rm` and `pullping automations fallback`. A failed Try shows its whole message, with the folder it tried.
- **Repository locator.** `{repo_dir}` is now the clone whose git remote is the repository (`owner/repo`, any host or SSH alias), found up to 3 levels below the repository folders whatever the clone is called (`~/Code/<org>/<repo>`, `~/src/github.com/<owner>/<repo>`, a renamed clone), then a folder named like the repository, then the fallback. A pull request's linked or earlier session's folder wins when it is inside a clone of the repository, and **Repository Overrides** (`pullping automations repos list|set|rm`) win over everything. `pullping automations folders list` shows how many clones PullPing finds. PullPing reads git's own files and never creates worktrees.
- **Worktree-aware folders.** New placeholders `{branch}` (the pull request's head branch, GitHub text: prompts only), `{worktree_dir}` (the worktree with that branch checked out, else the main worktree), `{main_dir}` and `{repo_root}` (the repository folder that holds the clone). Handle with Agent's default prompt names the worktree. Resume Session whose folder is gone starts in `{worktree_dir}` (Claude Code 2.1.223 and Codex resume by id from anywhere) and says so in Recent Runs; one whose transcript was deleted fails with "The session's transcript is gone".
- **Earlier sessions.** With no linked session, PullPing can find the local Claude Code or Codex session that worked on a pull request (the record Claude writes when a session creates it, its URL, or its branch), within the last 60 days, 1.5 GB or 10 seconds of reading; nothing leaves your Mac. **Look for earlier sessions** under Handle with Agent (off by default) turns Handle with Agent into **Resume Earlier** and **New Session** when one is found; **Find Earlier Session…** in the pull request's menu searches now. Agents use `pullping session find --pr <url> --link` and hand off with `pullping session resume --pr <url>`, which refuses a session that looks open in another terminal, the calling session itself and a second hand-off within a minute, and records who handed off; the default prompts suggest it.
- **Activity.** **Activity** in the main window's sidebar (for All Accounts and each account; also in the menu-bar icon's menu) lists everything PullPing saw and did: every event, whether it showed a banner or an alert, went to your phone, or was not shown and why (your own, notifications off, paused, muted, snoozed, off in Settings), review reminders, and every automation run and Handle with Agent launch. Newest first by day, with search; a row shows its pull request, and opens it in the browser even once it is no longer tracked. Kept 30 days (Settings → General → **Keep activity for**: 7, 30 or 90 days), at most 5000 entries, in `activity.jsonl`; `pullping activity [--since <time>] [--pr <ref>] [--json]` reads it while the app is closed.
- **Run buttons.** An automation asks first by default: its notification gets a **Run …** button and stays until you act, and the pull request's right-click menu and the main window's toolbar get **Run Automation** (`pullping run` from the command line). **Run automatically** is a per-automation choice. The main window's detail lists a pull request's agent hooks.
- Safety limits: no comment bodies or other GitHub text in any shell command or working directory, a prompt the agent never reads as an option, never a permission-bypass flag (the only argument PullPing adds is `--session-id` with a UUID it generated), your own comments and reviews (and pushes GitHub links to your account) never trigger anything, new commits after an automation ran on a pull request only offer it again, and each automation is capped per event, per pull request, per failed start and per check. A Run button left on a notification does nothing once its automation is turned off, removed or expired.

### Changed
- Nothing in the state file or the existing settings changes format (a new pull request's first events gain one optional field): a 0.4.0 build still opens everything this version writes and ignores the new `automations.json` and `activity.jsonl`.
- An open rule or Handle with Agent editor no longer overwrites a change made from the command line meanwhile: Save says "Changed elsewhere" and offers **Reload** or **Save Anyway**, and the Enabled switches and Repository Folders rows change only their own value.

### Fixed
- Accounts added with **Sign in with GitHub** no longer show "Token rejected" every day. GitHub sign-in tokens expire after 8 hours; PullPing now keeps the refresh token GitHub sends with them (in your login keychain) and renews the token by itself; a network drop during the renewal shows Offline (not "Token rejected") and it renews on the next poll, and a renewed token that cannot be saved to the keychain is reported on the account. Accounts signed in with an earlier version have no refresh token yet: sign in with GitHub once more (Add Account…, then remove the old entry). Personal access tokens are not affected.
- Agents PullPing starts are fresh sessions even when PullPing itself was opened from a terminal agent: the launch no longer passes on that agent's session variables (`CLAUDE*`, `CODEX_*` and those of a few session-switching tools); your shell profile still sets anything you export on purpose.

## [0.4.0] - 2026-10-30

### Added
- **Issues.** Open issues you opened, are assigned to, are mentioned in or commented on are tracked next to your pull requests, with an **Issue** chip on their rows. Comments, mentions, assignments, renames, reopening and closing notify like pull request events; a closed issue shows **Completed** or **Not planned**. Settings → General → Track Issues turns them off and removes them from the lists. Issues you were already involved in arrive quietly, marked read.
- **Label changes** on pull requests and issues: a new **Labels changed** kind in Settings → Notifications and Phone (banner on yours, off for others by default).
- **Assigned to me** in Settings → General → Count in the Menu Bar: an unread assignment, on a pull request or an issue, counts toward the menu-bar number. New comments on an issue assigned to you count as new comments.

### Changed
- The Notifications and Phone tables call their first column **Mine**: pull requests and issues you opened.
- Upgrade only: a 0.3.0 build cannot read state or settings written by this version (state moves to state.broken.json, settings reset).

## [0.3.0] - 2026-10-30

### Changed
- Lists are sorted by what needs you: pull requests waiting on you first, then ones with unread activity, then the most recently active. The panel, the main window and every filter use the same order.
- Pull requests with nothing left for you move to a **Done** group at the bottom: merged or closed ones, and others' pull requests you're only involved in once everything is read and no review is asked of you or your team. In the panel Done is collapsed, like Hidden; in the main window it's a section you can collapse, and PullPing remembers your choice.

## [0.2.0] - 2026-10-30

### Added
- The welcome window now says why PullPing exists and shows the app icon, a Ko-fi support box and a wider layout.
- **Welcome Guide…** in Settings → General → About reopens the welcome window.

## [0.1.2] - 2026-10-30

### Added
- Settings → General → Count in the Menu Bar: choose which reasons count toward the menu-bar number. Review requests from your team now have their own switch and their own line in the panel header.

### Changed
- Account names you set in Settings now show everywhere: the panel's account switch, row chips, notification panels, the main window sidebar, error lines and phone notifications ("Account: …").
- The panel's menu button is now ⋯ (More) instead of a gear, with the same items as the right-click menu, including Pause Notifications.

### Fixed
- An empty "PullPing Settings" window could appear after closing Settings or reopening PullPing.
- The panel header no longer overflows and clips with long account names; the account switch becomes a menu when it doesn't fit.

## [0.1.1] - 2026-10-30

### Added
- Sign in with GitHub: add an account by approving a short code on github.com (OAuth device flow), no personal access token needed. Organizations that restrict OAuth apps may need an owner to approve PullPing first.

## [0.1.0] - 2026-10-29

First release.

### Added
- Tracks every open pull request you are involved in, across any number of GitHub accounts: ones you opened, ones assigned to you, ones where your review is requested (directly or through a team), and ones where you commented, reviewed or were mentioned. Merged and closed pull requests stay listed for a few days (1, 3, 7 or 14, your choice).
- Menu-bar panel with your pull requests in three groups (Mine, To Review, Involved), each row showing CI status, review state, draft, merged or closed, and an unread dot. With several accounts, switch between All and each account; a filter menu picks Inbox, All, Mine, To Review, Involved, Recently Closed, Muted or Hidden. Both are remembered.
- Menu-bar count of the pull requests that need you (review requests, unread mentions, and your own pull requests with changes requested, failed CI, new comments, or ready to merge), spelled out in the panel header and the icon's VoiceOver label. Settings → General can count everything unread instead, or show no number.
- Right-click (or Control-click) the menu-bar icon: Open PullPing, Refresh Now, Mark All as Read, Dismiss All Notifications, Pause Notifications (1 hour, 3 hours, until tomorrow 9:00), Settings, About, Ko-fi and Quit.
- Main window with a Mail-style sidebar: the same filters for All Accounts and for each account (collapsible), with counts, plus search and a detail view with reviewers, checks and the recent activity of each pull request. Settings → General → Inbox switches to one inbox per account.
- Phone notifications through ntfy (Settings → Phone): server, topic, optional access token and fallback topic URL (both in the keychain), a test button, and a choice per kind of event for your own pull requests and for others, independent of the desktop style.
- Notifications for comments, mentions, reviews (approved, changes requested, commented), review requests, assignments, new commits, CI passed or failed, ready for review, converted to draft, merged, closed, reopened, dismissed reviews and title changes. Your own actions never notify you.
- Notification panels that appear at the top right without taking keyboard focus, one per pull request, with a choice of Off, Banner (hides itself) or Alert (stays) for each kind of event, separately for your own pull requests and the ones you review or follow. Open, Snooze (15 minutes, 1 hour, 3 hours, tomorrow 9:00), Mute and Dismiss are one click away; an optional sound plays when a panel appears.
- Review reminders: while your review is requested on an open, non-draft pull request, PullPing reminds you again every 15 to 240 minutes (every 60 by default) until you review it, the request is removed, or it is merged or closed.
- Mark as read, mute (keeps the row, silences panels and reminders), hide (leaves every list and count, still notifies), snooze, and Hide and Stop Tracking with Undo.
- Accounts with personal access tokens (classic or fine-grained), checked when you add them, with a clear status when a token is rejected, lacks a scope, needs SSO approval or hits the rate limit. "Sign in with GitHub" (device flow) appears once an OAuth client id is configured. Tokens live in your login keychain.
- Settings for how often to check GitHub (1 to 15 minutes, 3 by default), how long to keep merged and closed pull requests, launch at login, and showing the menu-bar icon.
- `pullping://` links: `open`, `open?pr=<id>`, `refresh` and `settings`, for Shortcuts and Raycast.
- Welcome and About windows, with a link to support the project on Ko-fi.
- Universal app (Apple Silicon and Intel) for macOS 14 or later.
