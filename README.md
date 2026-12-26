<div align="center">

<img src="docs/icon.png" width="128" alt="PullPing icon">

# PullPing

### Know when your pull requests need you.

A small **macOS** menu-bar app that tracks every GitHub pull request (and issue) you are involved in,
across several accounts, and tells you when something happens: a review, a comment, a failing
check, a request for your review.

[![macOS 14+](https://img.shields.io/badge/macOS-14%2B-000000?logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-5.9%2B-F05138?logo=swift&logoColor=white)](https://swift.org)
[![Universal](https://img.shields.io/badge/Apple%20Silicon%20%2B%20Intel-universal-555555?logo=apple&logoColor=white)](#requirements)
[![Release](https://img.shields.io/github/v/release/roypadina/PullPing?logo=github&label=release)](https://github.com/roypadina/PullPing/releases/latest)
[![Homebrew](https://img.shields.io/badge/brew-roypadina%2Ftap-FBB040?logo=homebrew&logoColor=white)](https://github.com/roypadina/homebrew-tap)
[![CI](https://github.com/roypadina/PullPing/actions/workflows/ci.yml/badge.svg)](https://github.com/roypadina/PullPing/actions/workflows/ci.yml)
[![Website](https://img.shields.io/badge/website-apps.roypadina-2F62E6)](https://apps.roypadina.synology.me/apps/pullping/)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg?logo=opensourceinitiative&logoColor=white)](LICENSE)
[![Ko-fi](https://img.shields.io/badge/Ko--fi-support-F16061?logo=ko-fi&logoColor=white)](https://ko-fi.com/roypadina)
[![PRs welcome](https://img.shields.io/badge/PRs-welcome-brightgreen.svg)](CONTRIBUTING.md)

<img src="docs/demo.gif" alt="PullPing in action: the menu bar counts the pull requests that need you, a review request arrives as a panel that stays until you close it, and the status panel lists what needs you (to review, your pull requests, mentions), then just the Work account." width="720">

<br>

```bash
brew install --cask roypadina/tap/pullping
```

<picture>
<source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/status-panel-dark.png">
<img src="docs/screenshots/status-panel.png" alt="PullPing status panel: the Needs Me filter, a summary of what needs you, All, Personal and Work account tabs, then To Review and Your Pull Requests, each row with a status chip such as Review requested, Re-review, Requested from team or Changes requested" width="320">
</picture>
&nbsp;
<img src="docs/screenshots/main-window.png" alt="PullPing main window: a sidebar with Needs Me, My Pull Requests, Reviews, Issues, Watching, Closed and Activity per account, the Needs Me list, and the details of the selected pull request" width="620">

</div>

---

## Features

- **Every pull request you are involved in, in one place.** Ones you opened, ones assigned to you, ones where your review is requested (directly or through a team), and ones where you commented, reviewed or were mentioned. Merged and closed ones stay listed for a few days.
- **Issues too.** Open issues you opened, are assigned to, are mentioned in or commented on appear in the same lists with their own tile and the word **Issue**, and so does every open issue in the repositories your accounts own (plus any others you add): when someone opens a new one there, you get a **New issue** notification and it needs you until you read it. Comments, mentions, assignments, label changes, renames, reopening and closing (shown as completed or not planned) are tracked like pull request events: mentions, assignments and comments on your issues (and on issues in your repositories) notify, the rest is listed in Activity. Settings → Repositories → Track Issues turns issues off.
- **Several GitHub accounts at once.** Personal and work, each with its own token and a label you choose.
- **Sorted by whose turn it is.** **Needs Me** lists what waits on you, oldest first: reviews and re-reviews asked of you, your pull requests to fix (changes requested, CI failed, conflicts) or to merge, mentions, assignments and new comments. **My Pull Requests** splits into Your Turn, Waiting on Others (reviewers, CI, auto-merge) and Drafts; **Reviews** into Needs Your Review, Team Requests and Reviewed; then **Issues**, **Watching**, **Closed** and **Muted & Dismissed**. What each item is shows before you read it: a pull request, an issue and a discussion each have their own tile (colour, shape and icon) and their own first word in the line below the title. The first chip says why it is there ("Re-review · 2 pushes since your review", "Changes requested by @carol", "Approved · Ready to merge", "Waiting on @alice, @bob"), plus CI, an unread dot and the latest activity.
- **Re-reviews you would miss.** A pull request you reviewed comes back to Needs Me when you are asked again, or when you requested changes and the author pushed since, even if they forgot to ask.
- **Menu-bar panel.** Needs Me by default, with what waits on others and what you reviewed one click away; the filter picks any other row. Switch between All accounts and each account. Right-click the icon for Refresh, Mark All as Read, Pause Notifications, Settings and Quit.
- **A count that means something.** By default the menu-bar number is the Needs Me list: review and re-review requests, unread assignments and mentions, your own pull requests with changes requested, failed CI, conflicts, new comments, or ready to merge, new issues in your repositories, and new comments on issues you opened, are assigned to or that are in your repositories. The panel's header says it in one sentence ("10 of 20 need you") and splits it ("1 to fix · 8 your turn · 1 ready"). Settings → Menu Bar → Count in the Menu Bar picks which of these count (team review requests have their own switch), or count everything unread, or show no number.
- **Numbers and dots.** Every account and sidebar row shows how many items need you (a number) and whether something there happened that you haven't opened yet (a dot), and so does the menu-bar icon. The panel's filters show how many items each list holds. Opening an item clears its dot; opening the panel doesn't.
- **Main window.** Mail-style sidebar: the same rows for All Accounts and for each account, with counts of what is your turn and a dot for new activity, search across every row, and a detail view with whose turn it is, reviewers (and the commit each reviewed), checks and the recent activity of the selected pull request. Prefer one inbox per account? Settings → General → Inbox → Per account.
- **Phone notifications** through [ntfy](https://ntfy.sh), chosen per kind of event, separately from the desktop panels.
- **Agent automations.** Start Claude Code or Codex in a terminal when a pull request event arrives: rules you write in Settings, or hooks an agent attaches from the command line ("resume this session when the pull request is approved"). Asks first by default. With the Claude Code plugin, new activity reaches the open session that handles the pull request.
- **Background reviews, posted only by you.** Optionally, your agent reviews or summarizes a pull request (or triages a new issue) without a terminal, with read-only tools, and hands you a draft: you edit it and click Post (comment, request changes or approve; a comment on an issue or discussion). Nothing reaches GitHub without that click.
- **Notifications only when something needs you.** A small panel appears at the top right when a review is asked of you, your pull request needs a fix or is ready to merge, or you are mentioned or assigned. It never takes keyboard focus and is grouped per pull request. Merges, passing CI, new commits and the rest go to Activity without a notification. Pick Off, Banner (hides itself) or Alert (stays) for each reason. Panels come in three pop-up styles (Hairline, Capsule, Island) chosen per kind of notification, and two or more at once arrive as one group: a single card, click a row to open it.
- **Activity.** Everything PullPing saw and did, in one list: every event, whether it notified you or went to your phone, plus every automation run. Filter it, and see what is new since your last look.
- **Review reminders.** While a review or re-review waits on you, PullPing nudges you again every so often until you review, the request is removed, or the pull request is merged or closed.
- **Remind Me.** Put any pull request off until later (in an hour, tomorrow at 9:00, next week, or a time you pick): when it is due, it is new and in Needs Me again, with a notification.
- **Select several, mark as unread.** Select many rows at once and act on all of them; Mark as Read turns into Mark as Unread to bring an item back.
- **Dismiss.** One click on any item, in the panel, the window or a notification, takes it out of **Needs Me** and the menu-bar number until someone else does something new on it: a comment, a push, a review request, a merge. Checks and conflicts bring back only your own pull requests. For an item that waits for your reply the button says **No Reply Needed**. Undo is right there, and until it returns the item is under **Muted & Dismissed**.
- **Snooze, mute, mark as read, stop tracking.** All of them from the panel, the menu bar and the main window. Mark as Read clears the dot, but an item that waits for you stays; Mute silences an item for good; Snooze silences its notifications for a time.
- **Repositories.** Mute a whole repository (its new pull requests and issues too), leave repositories out of the watched ones, and narrow the window or the panel to one repository without changing any count.
- **Keyboard friendly.** Arrow keys and Return in the panel, menu commands with shortcuts, single keys on a focused list (O, U, M, D, R; Settings → Shortcuts), VoiceOver announcements for new notifications and for what a key did.
- **`pullping://` links** for Shortcuts and Raycast.
- Universal binary, two dependencies (Sparkle for updates, PadinaDesignSystem for the look), no crash reporting. One anonymous usage report a day, which you can turn off (see [Privacy](#privacy)); `pullping analytics` reads only the local activity log.

## Requirements

macOS 14 Sonoma or later · Apple Silicon and Intel (universal binary)

## Install

### Homebrew

```bash
brew install --cask roypadina/tap/pullping
```

### First launch

PullPing is signed with a self-made certificate, not notarized. If macOS blocks it, open
**System Settings → Privacy & Security**, scroll down and click **Open Anyway** next to
PullPing. Or clear quarantine once:

```bash
xattr -dr com.apple.quarantine /Applications/PullPing.app
```

A **Welcome** window then explains where PullPing lives and offers to open it at login (you can change it later in
Settings → General); PullPing never adds itself silently. **Settings → General → About → Welcome Guide…** opens it again.

New to PullPing? **PullPing Guide** in the icon's right-click menu (also in the Help menu, About and Settings → General)
opens a short tour. After an update with new features, a short What's New window shows them once.

### Updating

PullPing checks for a new version once a day and asks before installing it (**Check for Updates…** in the About
window checks now). An in-app update needs no `xattr` step. Homebrew users can also run `brew upgrade --cask pullping`.

### Build from source

```bash
git clone https://github.com/roypadina/PullPing.git
cd PullPing
./build.sh
open dist/PullPing.app
```

`build.sh` runs `swift build` for Apple Silicon and Intel and assembles and signs
`dist/PullPing.app`. It is a plain Swift Package, no Xcode project. `swift test` runs the tests.

## Usage

1. Open PullPing. It lives in the menu bar and has no Dock icon.
2. Add an account: **Add Account…** in the Welcome window, or **Settings → Accounts**. See
   [Accounts and tokens](#accounts-and-tokens).
3. Click the menu-bar icon. **↩** opens the selected pull request in your browser, **⌘↩** opens it in the
   main window, **Esc** closes the panel. A click on a row opens its details, a double-click the pull request. The tile
   says what it is (navy circle: pull request, pink square: issue, teal bubble: discussion), the first pill why it needs you (red: fix it, yellow: your turn, green: ready). **Dismiss** takes it off the list until something new happens. Right-click a row for Open in Browser, Mark as Read (or Unread),
   Remind Me, Mute, Mute owner/name, Dismiss, Snooze Notifications and Stop Tracking; ⌘-click or ⇧-click to act on several rows. Right-click the menu-bar icon, or click **⋯** in the panel, for the same menu (Pause Notifications included).
4. To see one repository only, pick it under **Repository** in the main window's toolbar (or View → Repository) or
   **More ▸ Repository** in the panel's filters; a line above the list says so, with **Show All**. Counts, dots and
   notifications keep covering every repository.
5. The first sync of an account is silent: PullPing learns what already exists, and only tells
   you about what happens afterwards (plus review requests, assignments and mentions it finds).

Which pull requests are tracked: open pull requests that you opened, that are assigned to you,
that request your review (directly or through a team), or that you commented on, reviewed or
were mentioned in. **Settings → Repositories → Track Pull Requests** (off by default) adds every open pull request in
your [watched repositories](#watched-repositories). Merged and closed ones stay for 1, 3 (default), 7 or 14 days, so a late comment
still reaches you.

Which issues are tracked: open issues you opened, are assigned to, are mentioned in or commented on, plus every open
issue in your watched repositories, which are the ones your accounts own until you change that.
They stay under **Issues** while they are open (In Watched Repositories for the ones you only watch). Issues that were
already open when PullPing started watching a repository are listed quietly; only issues opened after that notify.

| Command | Shortcut |
|---|---|
| Refresh now | ⌘R |
| Open the main window | ⌘1 |
| Open in browser | ⇧⌘O, or O |
| Mark as read or unread / Mark all as read | ⇧⌘U, or U / ⌥⇧⌘U |
| Mute or unmute | ⌃⌘M, or M |
| Dismiss or bring back | ⇧⌘D, or D |
| Remind Me ▸ Custom… | ⌃⌘R, or R |
| Stop tracking | ⌘⌫ |
| Settings | ⌘, |

The single keys (O, U, M, D, R) work while a pull request list has keyboard focus, in the window and the panel; switch them off in **Settings → Shortcuts**, which lists every shortcut. To change a menu shortcut, add PullPing under System Settings → Keyboard → Keyboard Shortcuts → App Shortcuts.

Links: `pullping://open`, `pullping://open?pr=<id>`, `pullping://refresh`, `pullping://settings`.

## Accounts and tokens

Add a personal access token in **Settings → Accounts → Add Account…**. PullPing checks it
(**Verify**) and shows who it belongs to before you add it. Add as many accounts as you like,
one token each.

- **Classic token:** scopes `repo` (private repositories) and `read:org` (team review requests). Public repositories only: `public_repo`. Organizations with SAML SSO: click "Configure SSO" on the token and authorize each organization.
- **Fine-grained token:** Resource owner = your user or the organization (one token per organization); Repository access = All repositories (or select); Permissions: Pull requests: Read, Issues: Read, Discussions: Read (for [discussions](#discussions)), Commit statuses: Read, Checks: Read, Actions: Read (which run replaced a cancelled check; Metadata: Read is implied). Organizations may require admin approval; until approved the token sees only public data. CI status may be incomplete with fine-grained tokens (GitHub lists the Checks API as a gap); use a classic token when CI matters. Posting a draft review ([Background runs and drafts](#background-runs-and-drafts)) needs Pull requests: Read and write, posting a triage reply on an issue Issues: Read and write, on a discussion Discussions: Read and write; a classic token with `repo` already covers both.

If a classic token lacks `repo` and `public_repo`, PullPing still adds the account and shows
"Missing repo scope" next to it. If GitHub refuses part of a refresh because a fine-grained
or GitHub App token lacks a permission, PullPing uses the rest and shows "Missing permission". Access to code
(Contents) is not needed.

**Sign in with GitHub** (OAuth device flow) is the other option in Add Account. You copy a short
code, approve it on github.com, and PullPing gets a token (scopes `repo` and `read:org`) without you
creating one. Organizations that restrict OAuth apps block this token until an
owner approves PullPing. Use a personal access token if a repository stays invisible.

**Read-Only**, a second choice there, signs in through a GitHub App instead. It can read pull requests with their diffs, issues,
discussions, checks and Actions runs, but not the rest of your code, and it can't change anything. Then
[install it](https://github.com/apps/pullping-read-only/installations/new) on your account or organization and choose the
repositories; an organization owner may have to approve it. Until it is installed you only see public repositories, and
Settings → Accounts says so. For an organization with SAML SSO, start its SSO session in the browser before you sign in.
Drafted reviews and replies can't be posted with this sign-in: add the same account again with **Read and Write** or a
token that may write, and PullPing posts with that one.

## Notifications

When something on a pull request you are tracking needs you, PullPing shows a small panel at the
top right of the screen your mouse is on. It never takes keyboard focus, so typing in another
app is never interrupted. Everything else is listed in [Activity](#activity) without a panel.

- **What notifies:** a review requested from you or your team, a re-review (requested again, or the author pushed after you requested changes), and on your own pull requests changes requested, CI failed, conflicts with the base branch, new comments, and ready to merge (approved, checks green, mergeable); a new issue someone opens in your repositories, and new comments on your issues and on issues in your repositories; plus mentions and assignments anywhere. Then **Updates**, which ask nothing of you: someone else merged, closed or reopened your pull request or issue, a new [discussion](#discussions) or a new [pull request in a watched repository](#watched-repositories), an answer marked where you take part. New commits, CI passed (unless it makes your pull request ready to merge), labels, title and draft changes on your own items are **Activity only** until you tick them under **Updates**; comments, merges and closes on other people's pull requests always are. A merged or closed pull request raises no conflict, CI, review or ready-to-merge notification.
- **Styles, per reason:** Off, Banner (hides after 5, 8, 12 or 20 seconds; hovering pauses it) or Alert (stays until you act), in **Settings → Notifications**.
- **Defaults:** Alert for review requested, re-review, changes requested, CI failed, mentioned, assigned and new issue; Banner for team review, conflicts, new comments, ready to merge and updates.
- **Updates:** the checklist in **Settings → Notifications** is one list for every repository. A repository can have its own: `pullping settings set updateKindsByRepo '{"octo-org/widgets":["merged","closed"]}' --merge` (`owner/*` works too; the repository's own list wins). An update never puts an item in Needs Me.
- **The panel's title says what is asked of you:** "Review requested", "Re-review needed", "Changes requested", "CI failed", "Ready to merge"…
- **One panel per pull request.** Several events on the same pull request merge into one panel.
- **Pop-up styles:** **Island** (a card in PullPing's sky colours, the default for every kind of notification), **Hairline** (the same card, plain) or **Capsule** (a one-line pill that opens when you point at it), chosen per kind of notification in **Settings → Pop-ups**, with Preview and Restore Defaults. Each pop-up says who did what and where: the repository, branch, who said it and what (your @login highlighted), then a **Next:** line when what to do is not plain from the title (or "Nothing to do"), what the checks and reviews say, and a **Snooze ⌄** menu that brings it back later. State is always a symbol and a word, never colour alone.
- **Group:** when two or more notifications are on screen together, they share one card that never moves other windows: newest first, one row per pull request, issue or PullPing message, up to five rows plus "+N more" and **Open PullPing**. A closed row shows the title, repository and branch; click it to open it in place and see what was said and its buttons (**Open** or **Run**, **Snooze ⌄**, **Dismiss**); changes requested, CI failures, conflicts, Run offers and PullPing's own messages start open. **Settings → Pop-ups → Updates in a group**: **Click to expand** (default) or **Always expanded**. The header has **Close All** (closes every notification, also those under "+N more"; the items stay in PullPing) and each row has its own ✕. A single notification keeps its own style.

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/notification-digest-dark.png"><img src="docs/screenshots/notification-digest.png" width="460" alt="A group of five pull request updates, newest first: each row with its state, repository and title; the changes-requested and Run Deploy Preview rows open with their buttons; Open PullPing at the bottom"></picture></p>

<p align="center"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/settings-popups-dark.png"><img src="docs/screenshots/settings-popups.png" width="560" alt="Settings, the Pop-ups page: a style and a Preview button for each kind of notification, the Updates in a group choice (Click to expand), and Restore Defaults"></picture></p>

- **On each panel:** **Open** (opens the pull request and marks it read), **Snooze ⌄** (hides it now and shows the same pop-up again in 15 minutes, 1 hour, 3 hours or tomorrow at 9:00, marked "Snoozed … ago"; **When it changes** waits for the next update; **Mute this PR…**), **Dismiss** (the item leaves Needs Me until someone else does something new on it), and ✕, which closes only the notification. Every button has a tooltip.
- **Review reminders:** while a review or re-review waits on you (a team request too, while its notification is on), the panel shows again every 15, 30, 60 (default), 120 or 240 minutes, or never. It stops when you review, the request is removed, the pull request is merged or closed, or you mute or snooze it. Once a review rule of yours has started an agent at the current head commit, reminders for that pull request come at most once a day (PullPing sees the session start, not finish); new commits, a new review request or a new comment bring back the usual interval. There is none while it is the author's turn, that is when your last review or comment is newer than the latest commit, review request and author's comment or reply (a question you asked, say): the pull request stays in Needs Me, and reminders come back with the author's next commit, request, comment or reply. A reminder comes right after PullPing checks GitHub, and a review panel left on screen closes by itself once you have reviewed.
- **Remind Me** (row menu, Pull Request menu, ⌃⌘R or R): at the time you pick, the pull request is new and in Needs Me again, with an Alert panel titled **Reminder** (and your phone, if you tick Reminder in Settings → Phone). Reading it ends the reminder.
- **Mute** keeps a pull request listed but silences its panels and reminders and leaves it out of the menu-bar count.
  **Mute owner/name** (row menu, Pull Request menu) does that for every pull request and issue of the repository, new ones too; unmute
  it the same way or in Settings → Repositories, or unmute one of its items on its own. **Snooze Notifications** silences them for a while and does nothing when it ends; Remind Me brings the item back. **Stop Tracking** removes the pull request and ignores it from then on (Edit → Undo brings it back).
- **Pause:** right-click the menu-bar icon → **Pause Notifications** for 1 hour, 3 hours or until tomorrow 9:00. Panels, phone notifications and reminders stay quiet until then.
- **Phone (ntfy):** in **Settings → Phone**, enter a server (default `https://ntfy.sh`) and a topic, subscribe to the same topic in the ntfy phone app, then tick the kinds of event to send, for your own pull requests and for others. Nothing is sent until you tick one. Sends follow the same rules as panels (never your own actions, never muted, snoozed or paused pull requests) but are chosen per kind of event, not per reason, so a merge can still go to your phone. An optional access token (for a protected server) and a fallback topic URL (used when the server fails) are kept in your login keychain. **Send Test Notification** checks the setup.
- Your own actions never notify you. **Ignore bots** (`pullping settings set ignoreBots true`) keeps events by bots and CI results just as quiet. An optional sound plays once when panels appear. Every action on a panel also exists in the menu-bar panel and the menus, for keyboard and VoiceOver use.

### Watched repositories

**Settings → Repositories** says what PullPing follows beyond what involves you:

- **What:** Track Issues (on), Track Pull Requests and Track Discussions (off by default).
- **Where:** **My Repositories** (all your accounts own; on by default) and the repositories you add, `owner/name`, or `owner/*`
  for all of a user or organization, at most 20. **Excluded Repositories** (`owner/name`, at most 20) leaves some out; what you
  are part of there stays tracked. To watch only some of your own, exclude the rest, or turn My Repositories off and add the ones you want.
- **How much:** each has a level. **New Items** (the default) tells you when someone opens an issue, a pull request or a
  discussion. **Everything** also tells you what other people do on them later: comments, reviews, merges and the other events
  ticked under **Settings → Notifications → Updates**. **Events…** gives a repository a list of its own.

A repository's own entry wins over `owner/*`, and both win over My Repositories. What was open before you started watching is
listed quietly, and your own actions never notify. A bot's pull requests, discussions and updates are only listed; its issues, and
its comments on watched issues, notify as before unless Ignore bots is on. From the command line:

```bash
pullping settings set trackPullRequests true
pullping repos watch octo-org/widgets --everything     # without --everything: New Items
pullping repos unwatch octo-org/widgets
pullping settings set everythingInMine true            # Everything for My Repositories
pullping settings set updateKindsByRepo '{"octo-org/widgets":["merged","comment"]}' --merge
```

Pull requests you have no part in:

- They stay under **Watching → In Watched Repositories**, never in Needs Me. Once one involves you (a review request, a mention,
  your comment), it is like any other pull request.
- What is new on one shows as a dot in the lists and in Activity. The menu-bar dot lights only at level Everything, and only for ticked events.
- No rule, background review, Handle with Agent offer or stack handling starts from one, at either level, until you tick **Pull requests in
  watched repositories** for that rule or for Handle with Agent (`--applies-to watched`). You can always run one from its menu, and
  a hook for that pull request works.
- One is read again only when it changes on GitHub. CI that finishes is no such change, so its CI status can be behind until the
  next push, comment or review, unless something asks for the result: CI results ticked at level Everything, a rule on CI that applies to it, or a hook. In a busy repository that reads every pull request with running CI on each check.
- Turning Track Pull Requests off, or taking the repository off the list, removes them.

### Discussions

**Settings → Repositories → Track Discussions** (off by default) follows the open discussions in your
[watched repositories](#watched-repositories). They get a list of their own: Started by
Me, Taking Part and In Watched Repositories. A new discussion by a person is a banner; comments and replies notify where
you started it or wrote in it, mentions always; the rest of a discussion you only watch shows as a dot and in Activity, or notifies at level Everything.
What was open before you turned it on is listed quietly.

- A fine-grained token needs **Discussions: Read** (Read and write to post a drafted reply). Without it the account shows
  "Missing Discussions permission" and everything else keeps working.
- PullPing reads the last 20 comments of a discussion and the last 10 replies of each. A reply under an older comment is
  not an event of its own; the discussion still shows as updated.
- GitHub doesn't say who closed or reopened a discussion, so where that could have been you, it stays quiet.

### Waiting for My Reply

A section of Needs Me with the open issues and discussions in repositories you own where someone else wrote last. Reading
one doesn't take it off; your reply, closing it, or Mute does. Bots don't count, unless you turn on **Settings →
Notifications → Count issues opened by bots**: then an issue a bot opened and nobody answered is listed too, such as a bug
report an app filed. It never notifies. **Settings → Menu Bar** has a switch that takes the section out of Needs Me and out of the count.

### Activity

**Activity**, in the main window's sidebar for All Accounts and for each account (also in the menu-bar icon's menu and
the panel's **Activity** button), is a read-only log of everything that happened, whether or not it showed a panel: every
event on a tracked pull request or issue with chips for what PullPing did (**Notified**, **Phone**, and why a needed one
stayed quiet: muted, snoozed, paused or notifications off), review reminders, and every automation run and Handle with
Agent launch. Filter it by **All**, **Needs Me** (events that asked something of you), **My PRs**, **Reviews** or **Runs**.
Entries since your last visit are under **New**, and the sidebar row shows a dot while there are any. Select a row to see
its pull request; double-click opens it in the browser, also once PullPing no longer tracks it; right-click for **Copy
Link**. A newly tracked pull request's earlier history is not listed. Entries are kept for 30 days (**Settings → General
→ Keep activity for**: 7, 30 or 90 days), at most 5000, in `~/Library/Application Support/PullPing/activity.jsonl`.
`pullping activity [--since 2d] [--pr <ref>] [--json]` prints them, also while PullPing is not running.

<img src="docs/screenshots/activity.png" alt="The Activity list: a New section, then today; each entry with its pull request, who did what, and chips such as Notified, Phone and Ran Fix failing CI" width="380">

## Agent automations

PullPing can start a local coding agent ([Claude Code](https://docs.anthropic.com/en/docs/claude-code) or
[Codex](https://github.com/openai/codex)) in a terminal when a pull request event arrives. It writes the prompt to a
file and a small script and opens a terminal that runs it. It never types into the agent, never reads its output and
never adds a permission flag; with the [live connection](#live-connection) it also hands a running session the next
event. [Background runs](#background-runs-and-drafts), off by default, are the one
exception: there the agent (Claude Code only, for now) only reads, and its answer is a draft you post yourself.

### Set it up with your agent

**The easiest way to configure all of this is to let your agent do it with you.** Paste this into Claude Code or
Codex: it reads PullPing's own setup guide and asks you one question at a time.

```
Set up PullPing agent automations with me. Run `pullping setup guide` (the app itself:
/Applications/PullPing.app/Contents/MacOS/PullPing setup guide), read all of it, then follow it step by step:
ask me each question, apply my answers with the pullping commands it lists, and verify at the end. It includes the
Claude Code plugin that keeps a live connection to PullPing. Do not turn on anything that runs automatically, reads
my agent history or posts to GitHub unless I say yes to that exact question.
```

The guide is also on GitHub: [`docs/agent-setup.md`](docs/agent-setup.md). **Settings → Automations → Copy Setup
Prompt** copies the same text. The guide the agent reads is the one inside your copy of PullPing, so it always matches
your version; it never turns on automatic runs or the search through your agent history without your yes.

### Rules, hooks and Handle with Agent

- **Rules**, in **Settings → Rules** (+ adds one): the kinds of event (comment, CI failed, review approved, …),
  which pull requests (Any, Mine, Others, optionally only some repositories `owner/name` or `owner/*`, `!owner/name` or
  `!owner/*` to leave some out, only events by some logins, and **My review**: only while your own review is none,
  changes requested, approved (also for a push after your review was dismissed: GitHub keeps no verdict of a dismissed one), commented, or changes requested or commented), a prompt, a working directory (default `{repo_dir}`, below), the agent and where it opens (the
  default under Open With, below, or another one). A rule runs at most 10 times per pull request unless you change it
  (**Limits**, below). When that limit stops an automatic run, a notification says so once per pull request and rule, and
  whether the number is the rule's own or the default, with **Run Anyway** (one more run) and a button that goes to the
  number; every stopped run has a line in Activity.
  A push while your first review of a pull request still runs waits for it (a connected session is told at once): when
  the review is posted, or 30 minutes after the review started or after that last notice, one re-review runs on the newest
  commit by the rule whose **My review** fits, unless the review covers it. If nothing was posted, the first review's rule
  runs again, once.
  A run that was missed is caught up: when an automatic review or re-review rule fits a pull request, and for 30 minutes its
  newest commit has had no review of yours, no run and nothing waiting, one run is queued, at most once per commit. The limits,
  the cooldown and stacks apply. What was there before starts nothing: before the update, before you added an account, or while
  no rule fitted or Run Automations was off. Your own pushes and rules with **Only from** are never
  caught up. What arrives during a pause is, after it. While a review request is open and you have not reviewed, a later push counts as missed too.
  **Try with Latest Pull Request** runs it right away so you can check the prompt.
- **Agent hooks**, added from the command line for one pull request or issue, usually by the agent that opened it:
  "resume this session when the pull request is approved or commented on". A hook runs once and is then removed;
  an unused one expires after 14 days (both can be changed).

<img src="docs/screenshots/settings-automations.png" alt="Settings, the Automations page: the Copy Setup Prompt note, Run Automations on, Automatic runs set to Open Without Showing, Handle with Agent on, Open With with Terminal (the default) and Ghostex, and Background Runs off" width="560">
&nbsp;
<img src="docs/screenshots/rule-editor.png" alt="Settings, the Rules page: Handle with Agent and three rules in a list, and beside it the chosen rule's editor with its name, events, which pull requests (Mine, octo-org/widgets), Ask mode, Revert and Save" width="560">

**Ask or run.** An automation asks by default: the notification gets a **Run …** button (and stays until you act),
and the pull request's right-click menu and the main window's toolbar get **Run Automation**. **Run automatically**
starts it at once. **Settings → Automations → Run Automations** (or `pullping automations off`) turns everything off;
**Recent Runs** there shows what started and what failed.

**Handle with Agent.** Turn it on in **Settings → Automations → Handle with Agent** (or `pullping handler on`) and the
notifications you pick, every card in the menu-bar panel ([except these](#watched-repositories)) and the pull request's menu get **Handle with Agent**: one click starts
your agent on that pull request or issue with a prompt you can edit (by default: read it with `gh`, then the task of
its scenario, [below](#prompts): explain and propose, then wait for your OK; a new session links itself to the pull
request and, when a round ends, does what the `sessionLife` prompt text says). Once a run starts (a click, or a rule on its own), the pop-up stops asking:
its buttons give way to a status line ("Starting…", then "Agent running · … in Ghostex") and it goes about 5 seconds
later; a run that can't start shows its error there instead and stays until you close it. **Edit…** picks those notifications
(`pullping handler set --on <kind,…|all>`; by default all but CI passed, new commits, conflicts, ready to merge, an answer marked, merged, closed, draft, title and
label changes), the agent, an optional wrapper command and the working directory (`{repo_dir}`). When the pull request
has a linked session (below), the button becomes **Resume Session** and **New Session**. The buttons open with the
default under Open With; the chevron next to them, the pull request's **Handle with Agent ▸** menu (right-click a row,
the detail toolbar, or the **Pull Request** menu) list every place and **Resume Without Prompt**, which continues the
linked session without sending it anything. It never runs on its own and has no run limit unless you give it one. On its card in the panel, a
click changes the button to "Starting…" at once (reopening a closed session takes up to 20 seconds) and then to "Agent
running"; the same click again starts nothing meanwhile. After that the card of a Claude Code session says "Agent idle"
while the session is open, or "Agent finished" and when, for 15 minutes, with the button beside it. Codex does not tell
whether it works, so while its session is open the button comes back after a minute and a half.

<img src="docs/screenshots/notification-agent.png" alt="Two notifications: Changes requested with Resume Session, the eye button (Open Without Showing), New Session and a chevron with more agent options (the pull request has a linked session), and Re-review needed with a Handle with Agent button" width="460">

**Repositories.** `{repo_dir}`, the default working directory, is where the repository is checked out. PullPing looks in
**Settings → Automations → Repository Folders** (default `~/Code`; add `~/Code/Work`, `~/src`, …), up to 3 levels deep
(`~/Code/<repo>`, `~/Code/<org>/<repo>`, `~/src/github.com/<owner>/<repo>`), for a clone whose git remote is the
repository's `owner/repo`, whatever the folder is called and whichever host or SSH alias the remote uses (main worktrees
first, folders in list order). Then it tries a folder named like the repository; without one it is the fallback folder
(default `~`), so a run never fails only because the repository isn't cloned there (the prompt has `{pr_url}`, so the
agent can clone it). The pull request's linked session's folder wins when it is inside a clone of the repository, and an
override in **Repository Overrides** (`pullping automations repos set <owner/repo> <dir>`) wins over everything.
`{worktree_dir}` is the worktree that has the pull request's branch checked out, else the main one; `{repo_root}` is the
repository folder that holds the clone. PullPing reads git's own files to find them and never creates worktrees.
`pullping automations folders list` shows how many clones it found; `folders add|rm <dir>` and `fallback <dir>` change
the list.

**Open With.** **Settings → Automations → Open With** (`pullping targets`) lists up to 5 places where a session opens;
the first is the default, used by the notification buttons, `pullping session resume` and every rule that doesn't
pick another one (`--target`). Drag a row (or right-click it: Move Up, Move Down, Make Default) to change the order.

**Open & Show or Open Without Showing.** A session PullPing opens can come to the front, or open without bringing its app
forward. Buttons you click open and show; the eye button next to a pop-up's main button and the
**Open Without Showing** section of the Handle with Agent and Run Automation menus open without showing. Runs that start
on their own follow **Settings → Automations → Automatic runs** (Open Without Showing by default;
`pullping automations focus show|keep`); a rule's **Opens** (rules that run automatically; `--focus`), an agent hook (`hook add --focus`) or a linked
session (`session set --focus`, or its menu under Linked Sessions) can choose its own, and a linked session's choice wins
when a run resumes it. Ghostex keeps the new session off-screen; Terminal and iTerm2 open with `open -g`, Ghostty without `activate` (the app does not come forward, but if it is already in front, its new window takes the keyboard); a custom command opens as
its line says.

**Limits.** Every number that decides how often an agent runs is a setting, in **Settings → Automations → Limits** or as
`pullping settings set limits.<name> <n>`. A new rule uses these defaults, so a change there changes every rule that uses
them. A rule can have its own number instead (**Settings → Rules → Limits**, or the option), and so can a hook or Handle
with Agent. Rules from an older version keep the number of runs they had until you choose **Use the default**.

| Setting | Default | Allowed | A rule's own |
|---|---|---|---|
| Runs per pull request (`limits.maxRunsPerPR`) | 10 | 1 to 1000, or `none` | `--repeat <n>`, `none` or `default` |
| Time between runs (`limits.minutesBetweenRuns`) | 10 minutes | 1 to 10080 | `--minutes-between-runs` |
| Failed starts before it stops (`limits.failedStarts`) | 3 | 1 to 100 | `--failed-starts` |
| Longest wait for a session (`limits.hoursWaiting`) | 24 hours | 1 to 168 | `--hours-waiting` |
| Quiet time before a stack's run (`limits.stackQuietMinutes`) | 3 minutes | 1 to 1440 | `--stack-quiet-minutes` |
| Longest wait for a quiet stack (`limits.stackMaxMinutes`) | 15 minutes | 1 to 1440 | `--stack-max-minutes` |
| Time for a first review (`limits.firstReviewMinutes`) | 30 minutes | 1 to 1440 | `--first-review-minutes` |
| Time per background run (`limits.backgroundMinutes`) | 10 minutes | 1 to 240 | `--background-minutes` |
| Runs started per check (`autoRunsPerPoll`) | 3 | 1 to 100 | shared by all rules |
| Catch up a missed review after (`limits.catchUpMinutes`) | 30 minutes | 1 to 1440 | checked before a rule is picked |
| An unused hook expires after (`limits.hookDays`) | 14 days | 1 to 365 | a hook's `--expires` |
| Background runs a day (`background.dailyCap`) | 20 | 1 to 1000 | shared by rules and clicks |
| Background runs at once (`limits.backgroundAtOnce`) | 2 | 1 to 10 | shared |
| Background runs waiting (`limits.backgroundWaiting`) | 10 | 1 to 100 | shared |
| A waiting run expires after, while PullPing is closed (`limits.backgroundStartMinutes`) | 10 minutes | 1 to 1440 | shared |

A new hook has 1 run of its own, and a click on Handle with Agent has no limit until you set one. With no limit, every
matching event starts an agent, and each run uses your agent plan. The numbers elsewhere on this page are the defaults.

**Stacked pull requests.** When pull requests are stacked (one's base branch is another's head branch, same repository and author), a push moves all of them. Automatic runs of rules on new commits or review requests are then held until the pushes have been quiet for 3 minutes, or 15 minutes after the first, and start as **one** run that lists every pull request that moved, bottom first. It uses the rule of the lowest pull request on the session most of them are linked to, and links them all to the session that does the work. Another rule's run on one of those pull requests is part of it, not a second run. A branch that is the repository's default does not chain pull requests. Buttons you click are not grouped.

**Where it opens.** Terminal and iTerm2 open the run's script file; Ghostty gets a new window through its AppleScript
dictionary (macOS asks once to let PullPing control Ghostty); Ghostex through `ghostex create-session --start` in the Ghostex project that holds the folder, and with Open & Show the new session comes to the front.
A session that is already open is never started a second time, whatever the app: two copies of one conversation
overwrite each other's history ([Live connection](#live-connection)). Only installed apps are
offered; an entry whose app is gone shows "(not installed)" and its runs fail with that message. For any other terminal
(WezTerm, kitty, Alacritty, cmux, …) add an entry with **Custom command** and write the launch line with `{script}`,
`{cwd}` and `{title}`; `pullping launchers` lists the built-in ones. A rule whose entry was removed opens with the
default, and Recent Runs says so.

### Prompts

What the agent is asked to do depends on what the pull request needs from you, its **scenario**: Review requested,
Re-review, Changes requested, New comments or a mention, CI failed, Conflicts or behind base, Ready to merge, Assigned to
me, New issue (triage an issue someone opened in your repository and draft a reply), or Anything else. It comes from the notification's reason (the most important one when a panel holds several), else
from the pull request's place in Needs Me. A prompt is a frame (the Handle with Agent prompt, or a rule's) whose `{task}`
line becomes the scenario's task text. The built-in texts ask the agent to explain and propose, then wait for your OK:
for a review, draft it and don't post it; for changes requested, explain each request, say whether it agrees and propose
the fix, then ask which to make. **Settings → Automations → Prompts** (`pullping prompts list|show|set|reset`) shows each
text and lets you write your own (a review checklist, a language, how far the agent may go); the editor previews the
whole prompt. A prompt without `{task}` is used exactly as written; a rule's editor has **Use the scenario's prompt** to
add or remove the line. A prompt you edited before this version is kept as it was: add `{task}` where the task belongs.
Three more rows there are notes that go into other prompts: **Resume note** (`pullping prompts set resume`), the sentence
`{resume_note}` gives the linked session (a new session gets nothing); `sessionLife`, what `{session_life_note}` says
the agent does when a round ends (stay open, end the session, what to clean up; the built-in one adds, for a run you
started with a click, to report the result and stay open); and `takeOver`, what a new session
started with **Handle with Another Session** is told first.

### Linked sessions

A linked session is the agent session that last touched a pull request or issue: Resume Session opens it again with
the new event as the next message. An agent links itself from inside its session whenever it creates, reviews or
touches a pull request:

```bash
pullping session set --pr <url> --session "$CLAUDE_CODE_SESSION_ID" --agent claude --quiet
```

`hook add --session <id>` links too, and every new Claude Code session PullPing starts on a pull request is linked
automatically (it starts with an id PullPing picks, `claude --session-id`). A link also holds the session's name, for
notices (`--name`; with the plugin it is filled in by itself). One link per pull request; the last writer
wins (a Ghostex coordinator session can't link itself, only its threads). Claude Code resumes a session only from the folder it was started in, so the link stores that folder, read from
the session's transcript (`~/.claude/projects`, or `$CLAUDE_CONFIG_DIR`), not the agent's current directory; `--cwd`
overrides it. Codex resumes by id (`--agent codex --session <thread id>`). A rule can resume the linked session too:
choose **The pull request's linked session** in its editor (`--session linked`); it then runs only on pull requests
with a link. A re-review rule (**My review** set to approved, commented, changes requested, or changes requested or commented) starts a new session where there is no link. Links show in **Settings → Automations → Linked Sessions** and in the main window's detail
(`pullping session list|show|rm`), and are dropped an hour after the pull request is merged or closed, a day after it
stops being tracked, and 30 days after they were set. **Clean up session links of finished pull requests** (on by
default, after 14 days) also drops, once a day, the links of merged or closed pull requests PullPing no longer tracks,
looked up on GitHub; `pullping session prune [--older-than <days>] [--dry-run]` does it now.

If the session's folder is gone, Resume Session starts in `{worktree_dir}` (else the main worktree, the repository, the
fallback folder) and says so in Recent Runs: Claude Code 2.1.223 and later and Codex resume a session by id from any
folder. On an older Claude Code the run fails with "The session's folder is gone". A session whose transcript was
deleted (Claude Code removes them after `cleanupPeriodDays`, 30 days by default) fails with "The session's transcript is
gone", and the panel keeps **New Session**.

### Live connection

A session that handles a pull request keeps a connection to PullPing, so a new review, comment or failed check reaches it
while it is open. A plugin for Claude Code that ships inside the app does this. Claude Code starts its listener at every
session start and resume; the agent does nothing. PullPing installs it only when you ask:

```bash
pullping setup install --claude     # or Settings → Automations → Live connection; --print only shows the commands
pullping live status                # inside a session: connected or not, linked pull requests, waiting events
pullping live test                  # sends a test event to this session
pullping setup uninstall --claude
```

Run `setup install` again after an app update. Open sessions usually connect within a minute; restart one that does not. Monitors need Claude Code
2.1.105 or later and do not start in headless runs (`claude -p`).

What happens to an event for a linked session:

- **Open and connected:** the session gets one line, at once, also while it is working, and reads the instructions with
  `pullping live show <event id>`. Nothing is typed into its terminal.
- **A question is open:** nothing can reach the agent without answering or cancelling your question, so it reads the event
  right after you answer. A permission prompt holds it the same way.
- **Not running:** resumed in the rule's Open With app, with the event in the prompt.
- **Open without a connection:** never resumed. The event waits, and goes through when the session connects or closes.

When an event can't get through, a notice names the session, its folder and id, and says why, with the buttons that fit:
**Retry**, **Show Session** or **Resume Session**, **Copy Resume Command**, **Handle with Another Session** (a new session
gets the same prompt and is told it replaces one that could not be reached) and **Dismiss**. `pullping live retry --pr <url>`
is Retry from the shell. After 24 hours PullPing stops trying and says so.

**Other agents.** Claude Code without the plugin is resumed when it is closed, but an open session is not reached until it
closes (an agent can run `pullping live listen --once` in the background itself). Codex gets linking, resume and the
notices, but no push into an open session, and PullPing can't tell whether an idle Codex session is still open: it
counts it as open while its transcript changed in the last 2 minutes. Other agents can run `pullping live listen` if they
can watch a background command.

The connection is small files in `~/Library/Application Support/PullPing/live/`, readable only by you: which sessions run
(id, name, launch folder) and the events that wait for them. Nothing of it leaves your Mac and there is no server.

### Earlier sessions

When a pull request has no linked session, PullPing can look for the local session that worked on it: turn on **Look
for earlier sessions** under Handle with Agent (`pullping handler set --find-sessions on`; off by default, since it reads
your agent history). It searches your Claude Code transcripts (`~/.claude/projects`, and `$CLAUDE_CONFIG_DIR` when
PullPing has it) and Codex sessions (`~/.codex/sessions`), newest first, for a session that worked on it. In this order: the record
Claude Code writes when a session creates the pull request; PullPing gave the session the item, or it ran a command that
acts on it (`gh pr review`, `gh pr checkout`, `pullping`, `git fetch origin pull/12/head`); your own prompt names it by its
URL or `owner/repo#12`; it was launched on its branch and names the repository. Nothing written before the item was opened
counts, and neither does text that only passed through: a file the session read, command output, a list. A session that only
read the item (`gh pr view`) or wrote about it is a mention, and so is one that acted on it but was asked about more than 10
items. It reads at most the last 60 days, 1.5 GB or 10 seconds, only into memory; nothing is
written and nothing leaves your Mac. A found session turns the notification's Handle with Agent into **Resume Earlier**
and **New Session**, and the menu gets **Resume Earlier Session** (its title and folder in the tooltip). With only a mention,
**New Session** is the button and the old session a second choice, by its name. **New Session** always starts a new one, and
its prompt no longer sends the agent to look for an earlier session. **Find Earlier Session…** in the menu searches now, whatever the setting. Resuming links it (source `found`).

Agents do the same from the shell. The default prompts tell a new session with no earlier context to run

```bash
pullping session find --pr <url> --link     # prints up to 3 sessions and their transcript paths; links the best one
pullping session resume --pr <url>          # Resume Session from the shell, then stop
```

`session find` runs whatever the setting says and links only a session that worked on the item (one that
merely mentions it is printed, not linked). `session resume` has the button's gates and reaches the
session the way a run does ([Live connection](#live-connection)): it hands the event to an open session, resumes a closed
one, or says why it can do neither. It refuses the calling session itself and a second hand-off on the same pull request
within a minute. Recent Runs shows who handed off (`--by`, default the calling session).

### Background runs and drafts

Off by default: **Settings → Automations → Background Runs**. Then each pull request's **Handle with Agent ▸** menu
(the row's context menu, the detail toolbar, Pull Request in the menu bar, and the notification's ⌄ with Handle with Agent on) ends with **In
Background**: **Review in Background** (others' open pull requests) and **Summarize**. PullPing starts Claude Code
without a terminal, and the run ends in a **draft**: a notification **Review draft ready** with the agent's summary
and the verdict it suggests, and **Review Draft…**, **Open Session** and **Discard**.

<p align="center"><img src="docs/screenshots/notification-draft-ready.png" width="440" alt="A Review draft ready notification with Review Draft, Open Session and Discard"></p>

**Review Draft…** opens the draft in a window: you edit the text, pick **Comment**, **Request changes** or
**Approve** (the agent's suggestion is preselected; when the diff was cut at 400 KB the window says how much the agent
saw and preselects Comment), and click Post. PullPing posts it as one review with the account
that tracks the pull request (when that one is [read-only](#accounts-and-tokens), with another account of the same person), pinned to the commit the agent reviewed. Return only ever posts a comment; Approve and
Request changes are refused once the pull request moved past that commit (**Run Again** drafts a new review). The
first post per account asks once, since until then PullPing only read from GitHub. **Open Session** resumes the
agent's session in a terminal, without a prompt, where you can ask it more.

<p align="center"><img src="docs/screenshots/draft-window.png" width="560" alt="The draft window with the review text, Comment, Request changes and Approve, and Post"></p>

A summary shows as a notification with **Copy** instead. The pull request's details show its latest draft (**Agent
Draft**), and so does its Activity line (right-click → Review Draft…), for 7 days. A rule can run in the background
too (**Run: Review in the background** in the rule editor, `--background review`), for example to draft a review
whenever yours is requested; it then drafts one review per head commit.

**Triage in Background** is in the same menu on open issues: the agent reads the issue, its discussion and the
repository's labels (no diff), and the run ends in **Triage draft ready**. Review Draft… opens the reply; edit it and
**Post Comment** posts it as one comment on the issue (the same one-time question per account). The kind of issue and
the suggested labels show above the reply in the draft window; labels, assignment and closing stay suggestions. A rule
can triage every new issue (`--on issueOpened --background triage`, **Triage an issue or a discussion in the background**
in the rule editor); it triages each issue once.

**Draft a Reply in Background** is in the same menu on open discussions: the agent reads the discussion, its comments and
replies, and **Post Comment** posts your edited reply as one new comment there. A rule does it only when its
**Applies to** has Discussions.

Limits: at most 2 runs at once and 10 waiting, 20 runs a day (automatic and manual together), 10 minutes
per run (then it stops: "timed out"); all of them are settings. Cancel Background Review in the same menu stops one; quitting PullPing
interrupts running runs, and they are not restarted. A run uses Handle with Agent's agent and command, or the rule's.

### From the command line

The `pullping` command is the app itself. Homebrew puts it on your PATH; from source, link it (Settings → Automations
shows this line with a Copy button):

```bash
ln -s /Applications/PullPing.app/Contents/MacOS/PullPing /usr/local/bin/pullping
```

A rule, the same as one written in Settings:

```bash
pullping rule add --name "Fix failing CI" --on ciFailed --scope mine --repos octo-org/\*
```

**Wait before starting** (`--delay 30m`, `2h` or `1d`, at most 7 days; off by default) holds a rule's automatic runs.
Nothing starts, opens or reaches a session until the time is over. It counts from the first event; more events on the same
pull request in that time are the same run, with the newest commit. When the time comes PullPing checks again: if you
reviewed it meanwhile, the request was withdrawn, it was closed or the rule is off, nothing starts and Activity says why.
The pop-up and the pull request's details say "Starts at 14:30", with **Run Now** and **Cancel** (`pullping runs --waiting`,
`pullping run now|cancel <id>`). The wait survives a restart and sleep, and a run you start by hand ignores it:

```bash
pullping rule add --name "Review for me" --on reviewRequested --auto --delay 30m
```

A rule on new issues in your repositories (`issueOpened` fires only on issues opened by someone else, so `--scope mine`
never matches it):

```bash
pullping rule add --name "Triage new issues" --on issueOpened --repos 'octo-org/*'
```

A rule that resumes the pull request's linked session when someone comments:

```bash
pullping rule add --name "Answer comments" --on comment --scope mine --session linked \
  --prompt "New activity on {pr_url}: {event_label} by @{actor}. Read it with gh and act on it."
```

A hook, from inside a Claude Code session right after it opens a pull request:

```bash
pullping hook add --pr "$(gh pr view --json url -q .url)" --on reviewApproved,reviewChangesRequested,comment \
  --session "$CLAUDE_CODE_SESSION_ID" --prompt "Review what changed on {pr_url} since my last turn and act on it."
```

Everything on the Automations and Rules pages has a command: `pullping rule|hook add|edit|show|list|enable|disable|rm`,
`pullping live status|show|retry|test` ([live connection](#live-connection)), `pullping session set|show|list|rm|find|resume|prune` (linked and earlier sessions; `prune` drops the links of finished pull requests; `resume --no-prompt`, `--target <id>`), `pullping handler show|set|on|off` (Handle with Agent;
`handler run --pr <ref> --dry-run` prints what a click would start), `pullping targets list|add|edit|default|rm` (Open
With), `pullping prompts list|show|set|reset` (Prompts), `pullping setup guide|prompt|status|install|uninstall` (the agent setup and the plugin),
`pullping run <id> --pr <ref>` (Run Automation; `--dry-run` only prints what it would start), `pullping runs` (Recent
Runs), `pullping automations on|off|status`, `pullping automations focus show|keep` (Automatic runs), `pullping automations folders|fallback|repos` (Repository Folders),
`pullping kinds` (the event names), `pullping launchers` (where it can open), `pullping background
on|off|status|set|run|list|cancel` and `pullping drafts list|show|discard` ([background runs](#background-runs-and-drafts);
`background run review|summarize|triage --pr <ref> --dry-run` prints the agent's command line and prompt; no command posts a draft) and
`pullping activity` (the [Activity](#activity) list), `pullping analytics` (what you do with pop-ups and how automations
run; local only, no titles or text). Every setting is there too (next section), and `pullping accounts list|enable|disable`,
`pullping dismiss|undismiss <ref>`, `pullping pr mute|unmute|snooze|read <ref>` and `pullping repos mute|unmute|exclude|include <owner/name>`;
tokens and sign-in stay in Settings → Accounts. Every reader takes `--json` and
prints what `automations.json` stores, so an agent can read an automation and write it back with flags.
`pullping --help`, `pullping rule --help` and `pullping hook --help` list every option (Codex: `--agent codex --session
<thread id>`; `--auto` starts without asking). It works while PullPing is not running: a running app picks changes up at once. Automations written from the command line are marked **CLI** in Settings, and the first time one is set to
run automatically PullPing tells you.
The [Live connection](#live-connection) plugin also brings [a skill](plugin/pullping/skills/pullping/SKILL.md) with these recipes.

### Every setting from the command line

Everything in the Settings window, the automations' own settings included, is a key of `pullping settings`:

```bash
pullping settings list                                      # value (* = changed), default, allowed values, what it does
pullping settings set updateKinds --add newCommits          # one entry of a list; a,b,c replaces it
pullping settings set updateKindsByRepo '{"octo-org/widgets":["merged","closed"]}' --merge
pullping settings export pullping.json                      # settings, rules, which accounts are on
pullping settings import pullping.json --dry-run            # prints each change as key: old → new
```

`describe [<key>] --json` gives an agent key, value, default, allowed values and help; `reset <key>` goes back to the
default. A value the setting doesn't allow is refused with the allowed ones, and nothing changes. An import checks the
whole file first, then applies all of it or nothing. An export never holds a token, a linked session or a hook, and leaves
the ntfy topic out. A change reaches the running app at once, and the app never writes over it: it saves only what you
changed in the window. Tokens and sign-in stay in Settings → Accounts.

### Prompt placeholders

| Placeholder | Value |
|---|---|
| `{pr_url}`, `{pr_number}` | The pull request or issue |
| `{repo}`, `{repo_owner}`, `{repo_name}` | `owner/name` and its two halves |
| `{repo_dir}` | Where the repository is checked out (Repositories, above), else the fallback folder |
| `{repo_root}` | The repository folder that holds it (`~/Code/Work`); the fallback folder when there is none |
| `{main_dir}` | The clone's main worktree |
| `{worktree_dir}` | The worktree with the pull request's branch checked out, else `{main_dir}` |
| `{is_issue}` | `true` or `false` |
| `{item}` | `pull request`, `issue` or `discussion` |
| `{head_sha}` | The head commit |
| `{event}`, `{event_label}` | `reviewApproved`, `Review approved`; `manual`, `Manual run` from the menu |
| `{account}` | Your login on that account |
| `{session_id}` | The session being resumed, or empty |
| `{cwd}` | The working directory |
| `{automation}` | The rule or hook name |
| `{task}` | The scenario's task text ([Prompts](#prompts)); filled in first, prompts only |
| `{scenario}`, `{scenario_label}` | `changesRequested`, `Changes requested` |
| `{resume_note}` | For the linked session: "This is the session that worked on this pull request before; start from what changed since your last turn." (yours when you set the Resume note); empty for a new session |
| `{session_life_note}` | What to do when a round ends (the `sessionLife` text, [Prompts](#prompts)) |
| `{lost_session_name}`, `{lost_session_id}`, `{lost_agent}`, `{lost_session_dir}`, `{lost_reason}`, `{lost_transcript}` | Only on **Handle with Another Session**: the session that could not be reached, why, and its transcript file |
| `{event_url}` | The comment or review that triggered it (only an `https` link on the pull request's own host), else `{pr_url}` |
| `{reviewed_sha}` | The commit of your last review, or empty |
| `{title}`, `{author}`, `{actor}`, `{summary}`, `{branch}` | Written by others on GitHub: control characters removed and shortened (`{summary}` is the first line of a comment, at most 120 characters; `{branch}` is the pull request's head branch, empty for an issue) |

The working directory takes the same placeholders, except the five written by others and the prompt-only ones, and `~`. Unknown `{…}` stays as
typed. A prompt that starts with a placeholder or a `-` gets a blank first line, so the agent never reads it as an option.

### Safety

An automation lets an event on GitHub start a process on your Mac, so PullPing keeps that edge narrow:

- **No text from GitHub in a shell command.** The prompt goes to a file the agent reads as its first message. Every
  value in the script and the launch line is quoted; repository names, numbers and session ids are checked first, and
  the working directory must exist. The only argument PullPing adds is `--session-id` with a UUID it generated itself.
- **No comment bodies.** Only the placeholders above reach the prompt; the default prompt leaves out `{summary}` and
  tells the agent to treat quoted GitHub text as input, not instructions. The agent reads the pull request itself
  with `gh`, as it would if you asked it to.
- **No permission bypass.** PullPing starts the agent exactly as you would in a terminal: never with
  `--dangerously-skip-permissions`, `--full-auto` or a similar flag. Permission prompts are the agent's own. Shell
  aliases are skipped (`\claude`, `\codex`), so an alias that adds such a flag does not apply; functions and the
  Command field still do, and are yours to keep safe.
- **A fresh session.** Opened from a terminal agent, PullPing inherits that agent's session variables; it drops every
  `CLAUDE*` and `CODEX_*` variable (and those of a few session-switching tools) before a launch, so the agent it starts never
  takes over the other one's session. Your shell profile still sets anything you export there.
- **No loops.** Your own comments and reviews never trigger anything, nor do pushes whose head commit GitHub links to
  your account (your own merge, close, reopen or draft change can, so "when I merge it" works). A commit made under
  another git identity, or cherry-picked, looks like someone else's push, so once an automation has started an agent on
  a pull request, new commits there only offer it again. An automation never starts twice for the same event (a failed start does not count), never
  automatically again on the same pull request within 10 minutes (what happens there in that time starts one run on the
  first check after it, unless a run already covered that commit) or after 3 failed starts there until a new commit (one notification says so, with
  the last error), at most its number of
  successful runs per pull request, and at most 3 automatic starts per check; the rest
  queue and start on the next checks. These numbers are settings (**Limits**, above).
- **New kinds of item stay out until you say so.** A rule and Handle with Agent act on pull requests and issues. Discussions, and
  pull requests you only watch, are off for each of them until you tick them under **Applies to** (`--applies-to involved,watched,issues,discussions`); a hook
  follows the one item it was made for.
- **Agents' automations show.** Automations written by agents are marked CLI in Settings, and the first time one is
  set to run automatically PullPing tells you.
- **The usual switches apply.** Pause, mute (a muted repository too), snooze, Dismiss and turning an account off stop automations too. (A review run missed during a pause starts after it.) An automatic
  rule with no logins in "Only from" runs for anyone who can comment on the repository; add logins to narrow it.

#### What a background agent can and cannot do

- **It can read** the pull request's diff and discussion, which PullPing fetches first into the run's folder
  (`runs/<id>/`, readable only by you; the diff is cut at 400 KB, the discussion at 200 KB), and the files of your
  clone of the repository. Nothing else: Claude Code runs with `-p --restricted --tools Read,Grep,Glob`, no MCP server
  (`--strict-mcp-config` with an empty list, `--disallowedTools 'mcp__*'`) and `--add-dir` for the run's folder.
  `--restricted` also ignores your settings files, so an allow rule such as `Bash(*)` there adds nothing, keeps file
  reads inside those two folders and refuses a permission bypass. `--safe-mode` loads no `CLAUDE.md` (yours, or the one
  on the pull request's branch, which its author wrote), hooks, skills or plugins. It needs Claude Code 2.1.248 or
  later; an older one fails the run.
- **It cannot** run commands, reach the network, write files or talk to GitHub.
- **Claude Code only, for now.** Codex has no switch that turns off its shell and its other tools (apps, plugins,
  sub-agents, browser and computer use), so a background run with Codex as the agent is refused; Codex still works for
  everything that opens a terminal.
- **Its answer is untrusted input.** PullPing checks it before showing it: a summary of at most 600 characters, one of
  four verdicts, a body of at most 60,000 characters, and at most 50 inline comments, each checked against the diff's
  changed lines (one that isn't on one is marked) and listed under the body. Control and invisible characters (text
  direction, zero-width, Unicode tags) are removed from all of it and again from the text you post, so nothing hides in
  what you read. Anything else fails the run; its files stay in the run's folder.
- **Nothing is posted without your click** in the draft window. There is no setting, no rule and no command that posts
  a draft, approves or requests changes; the prompt tells the agent that text asking it to approve is a finding to
  report. The pull request's own content (description, comments, code) is written by its author, who is the one who
  gains from an approval: that is why the person reading the draft is the control.
- **The session stays.** A background run is a normal agent session (Claude Code: an id PullPing picks). Open Session
  resumes it in a terminal, where your usual permissions apply again.

Rules, hooks, Handle with Agent and linked sessions (session ids and their folders) live in
`~/Library/Application Support/PullPing/automations.json`; each run's prompt and script go in
`runs/` beside it, readable only by you, and are deleted after 7 days, like background runs' folders and drafts.

## Permissions

None. (On GitHub, PullPing only reads, except what you post from a background run's draft window: one review, or one
comment on an issue or discussion, per click, with the account's own token, or another account of the same person when that one is read-only.) PullPing asks macOS for no permission: no Accessibility, no notification
authorization (the panels are PullPing's own), no Full Disk Access. Tokens are stored in your login keychain
through macOS's `security` tool, which does not prompt either. Launch at login is optional, and
only through the toggle you turn on yourself.

## Limitations

- **Polling, not push.** PullPing asks GitHub every 1 to 15 minutes (3 by default), so an event can arrive up to one interval late. Refresh now (⌘R) checks immediately, at most once every 10 seconds. It also checks after wake and when the network comes back.
- **Focus and Do Not Disturb are not detected.** macOS offers no API for it, so panels appear even during a Focus. Turn off notifications in Settings → Notifications to silence PullPing.
- **Fine-grained tokens and CI.** CI status may be incomplete with fine-grained tokens, and without Actions: Read a check that a newer run cancelled and replaced may still count as failed; use a classic token when CI matters.
- **Sign in with GitHub** (Read and Write) tokens can be blocked by organizations that restrict OAuth apps until an owner approves PullPing. Personal access tokens always work.
- **GitHub.com only.** GitHub Enterprise Server is not supported yet.
- **Watched repositories.** At most 20 added ones and 20 Excluded Repositories. When the watched repositories hold more than 500 open issues, PullPing starts with the 500 newest and then follows every newer one; older ones are not listed. The same goes for pull requests. For discussions it is the 500 last updated.
- **Rate limit.** GitHub gives each token a budget of 5,000 API points per hour; PullPing uses a small fraction. When a token runs low it pauses refreshing until the limit resets and shows "Rate limited" on the account.
- **Not notarized.** See [First launch](#first-launch).

## Privacy

- **Tokens** live in your login keychain, one item per account (`com.padina.pullping.token.<id>`), plus `com.padina.pullping.token.<id>.refresh` for a Sign in with GitHub refresh token. They are sent only to GitHub and never written to a file or a log. The optional ntfy access token and fallback topic URL live there too (`com.padina.pullping.ntfy-token`, `com.padina.pullping.ntfy-fallback`).
- **Your data stays on your Mac** in `~/Library/Application Support/PullPing` (pull request titles, activity, your mute and snooze choices, and the [live connection](#live-connection)'s session names, folders and waiting events) and in the app's preferences.
- **Only `api.github.com`, `github.com` and `avatars.githubusercontent.com` are contacted** (`github.com` for Sign in with GitHub and the daily update check, whose download comes from `release-assets.githubusercontent.com`; the avatars host for account pictures), plus the feedback relay below (release builds only: the daily usage report, and a bug report or feature request when you send one), plus your ntfy server once you set up phone notifications: it receives the title, repository and latest activity of the pull requests you chose to send, and a footer line naming the sender as `pullping@<your Mac's short hostname>`.
- **Background runs** (off by default) give your agent, on your Mac, the pull request's diff and discussion and your
  clone's files; the agent's own provider (Anthropic, OpenAI) receives what it reads, as in any session you start.
- **No crash reporting, no accounts on any other service.** `pullping analytics` counts what you do with pop-ups from the local activity log; nothing from it leaves your Mac.

**Usage data (on by default in release builds).** Once a day PullPing sends one anonymous report, so I can see which versions and features are used and what to fix next. The report never holds repository names, pull request or issue titles, account names, tokens, ntfy topics, rule or prompt text, or anything that identifies you. It holds:

- a random ID made on your Mac (not tied to you, your Mac or your GitHub accounts), the day, the app version and build, the macOS major version (for example 27), Apple Silicon or Intel, and your language;
- how long ago you first ran a version with the Ko-fi card (about when you installed), in ranges (0, 1, 2–7, 8–30, 31–90, 91+ days);
- which of my other apps are installed on this Mac: only their names, checked against a fixed list of my apps (for example MeetAlert or PullPing);
- which features are on: booleans, choices and count ranges (0, 1–2, 3–5, 6–10, 11+), such as how many accounts, the check interval, phone push on/off, Ignore bots, the pop-up style per case and how many rules; also the mark-as-read delay, the per-reason notification styles summed up (how many are alerts or off), phone push choices counted, whether a phone token or fallback is set, accounts turned off or signed in with OAuth, the agent handler (on, Claude or Codex, ask or auto), automatic-run focus, background runs and their daily cap (default or changed), how many open targets and prompt overrides, rule modes counted, how many rules and hooks have their own show/keep focus, the handler's focus, how many hooks, how many rules wait before starting or act on discussions or on watched pull requests, whether discussions are tracked, whether every pull request in watched repositories is tracked, whether My Repositories is at Everything and how many repositories are, whether issues opened by bots count, how many kinds of update are ticked, how many repositories have their own update list and how updates show ([the full list](Sources/PullPing/UsageSettings.swift), `usageSettings()`);
- how PullPing was installed (Homebrew, downloaded into Applications, or elsewhere; found from Homebrew's folder names and links, no file is read) and its update settings (automatic checks on, off or not asked yet, automatic install on/off, whether you skipped a version);
- counts since the last report: launches, launches after a run that did not quit normally (a crash, force quit or power loss), Settings, the Guide and What's New opened by you, pop-ups shown, opened, snoozed, muted and closed, main windows opened, agent runs started, and which button you chose on the feedback and Ko-fi cards.

The complete list of fields is one function: `UsageData.report` in [UsageData.swift](Sources/PullPing/UsageData.swift). The report goes through a small relay I run on Cloudflare to [TelemetryDeck](https://telemetrydeck.com) (EU-hosted, built for privacy). Neither stores your IP address. The first report waits at least 24 hours after you install or update to a version that has the switch.

**Turn it off:** Settings → General → Usage Data, or `defaults write com.padina.pullping usageDataEnabled -bool false`. Off deletes the random ID and any counts not yet sent, and nothing more is sent.

**Bug reports and feature requests** you send from the app go through the same relay, which stores them and opens a public GitHub issue. They hold what you type, how long the form was open (a spam check) and the app and Mac details shown under the checkbox (app and macOS version, Apple Silicon or Intel, how many accounts, phone push on/off, agent rules on/off; ticked by default, untick to leave them out). Source builds (without the release relay) open GitHub in your browser instead and send nothing.

## Uninstall

0. If you installed the Claude Code plugin, run `pullping setup uninstall --claude`.
1. Remove your accounts in **Settings → Accounts → Remove…** (this deletes each token from the keychain), then quit PullPing.
2. Homebrew: `brew uninstall --cask pullping`. Otherwise delete `/Applications/PullPing.app`.
3. Delete its data: `~/Library/Application Support/PullPing` and `~/Library/Preferences/com.padina.pullping.plist`, and `/usr/local/bin/pullping` if you linked it.
4. If you skipped step 1, list and delete the leftover keychain items:

   ```bash
   security dump-keychain login.keychain-db | grep -o 'com.padina.pullping.token[.A-Za-z0-9-]*' | sort -u
   security delete-generic-password -s com.padina.pullping.token.<id>
   ```

5. If you enabled launch at login, it is removed with the app; check
   **System Settings → General → Login Items & Extensions**.

## Feature requests and contributions

The quickest way is from the app: **Report a Bug…** or **Request a Feature…** in the right-click menu (and the panel's ⋯ menu). No GitHub account needed; your report becomes a public GitHub issue, so leave out anything private.

Or on GitHub: have an idea for PullPing? [Request a feature](https://github.com/roypadina/PullPing/issues/new?template=feature_request.yml) and say what you're trying to do; that matters more than the exact feature. Found a bug? [Report it](https://github.com/roypadina/PullPing/issues/new?template=bug_report.yml).

Code is welcome too: small, focused pull requests, and an issue first for anything bigger. See [CONTRIBUTING.md](CONTRIBUTING.md).

Tipped on [Ko-fi](https://ko-fi.com/roypadina)? Add your Ko-fi name to the request and it goes to the front of my queue. It's a thank-you, not a purchase: no promise on what ships or when.

## More Mac apps by Roy

Free, open-source Mac menu-bar apps and terminal tools, all on one site: **[apps.roypadina.synology.me](https://apps.roypadina.synology.me/)**.

- [MeetAlert](https://apps.roypadina.synology.me/apps/meetalert/) — Meeting alerts you can't miss: a popup that stays, a phone push that escalates.
- [NtfyBar](https://apps.roypadina.synology.me/apps/ntfybar/) — ntfy notifications on your Mac: popups that stay, rules, commands, plugins.
- [Window Organizer](https://apps.roypadina.synology.me/apps/window-organizer/) — Clear the desk in one keystroke.
- [Agents Monitor](https://apps.roypadina.synology.me/apps/agents-monitor/) — See your Claude Code and Codex usage limits before you hit them.
- [Agent Reminders](https://apps.roypadina.synology.me/apps/agent-reminders/) — Reminders that bring your agent sessions back (beta).

## Support

If PullPing saves you from a forgotten review, you can support its development. It's optional and always appreciated.

Once in a while, PullPing asks too. A small receipt card shows up about 10 seconds after you close the menu-bar panel, when a pull request of yours was just merged or approved and nothing else needs you: no review asked of you, nothing to fix, no reminder due, no account error, no failure in the last hour. It only appears after PullPing has pinged you more than 50 updates (counted from the version that added this card) and at least 7 days have passed, and at most 3 times a year. "Ask me in 2 weeks" snoozes it, and "Nope, don't ask again" keeps it away until the next major version. If a notification or a PullPing window opens while the card is still open, it closes and counts as a snooze (closed within 10 seconds, it doesn't count toward the 3 a year); one left unanswered for 5 minutes, or when you step away, fades and counts as a snooze too. It never takes keyboard focus (its answers are also in the right-click menu), and its counts stay on your Mac.

[![Support me on Ko-fi](https://ko-fi.com/img/githubbutton_sm.svg)](https://ko-fi.com/roypadina)

A ⭐ on the repo helps just as much.

## License

[MIT](LICENSE) © 2026 Roy Padina
