> Runner: Scripts/qa.sh fast|full. Plan IDs ↔ tests are checked strictly (a test ID not in the plan, or a
> plan ID with no test and not DEFERRED, fails the run).
> Release gate: qa.sh full green, every P0 GUARD passes, every open P0 XFAIL named in the release notes.

# PullPing: app QA test plan
- Covers the whole app. Two rounds so far: the focus choice (0.14; areas R, L, G, S, U, C, N; batches B1–B3) and the 0.15.0 release (everything since 0.14.1; areas V, A, K and new N scenarios; batches B4–B7).
- 0.15.0 round. Baseline: unreleased main on top of 0.14.1. Evidence: classes C1, C2, S1, S2 of this round's field data, written "0.15 C1" here so they do not collide with the first round's C1–C3, and code read of `Sources/PullPingCore/{CatchUp,FirstReview,AutomationMatcher,Settings,Prefs,SettingsFile,ClaudeSessions,Delivery,DeliveryDesk}.swift`, `Sources/PullPing/{Store,Deliveries,Delayed}.swift`, `Scripts/package_app.sh`.
- 0.15.0 upgrade promise under test: no rule starts by surprise, no burst of alerts on the first check, Waiting for My Reply may raise the menu-bar count once, only commits that arrive after the update are caught up.
- First round (Open & Show / Open Without Showing). Baseline: branch `open-without-showing` (0.13.3 + Open & Show / Open Without Showing, unreleased). Evidence: forensics classes C1, C2, C3, S1–S5 of this QA run (run dir not committed), code read of `Sources/PullPingCore/{Automation,LaunchPlanner,AutomationCLI,HandlerMenu,AgentSetup}.swift`, `Sources/PullPing/{AgentLauncher,Store,NotificationPanel,MainView,SettingsViews,RunCLI,GuideContent}.swift`, `Tests/PullPingCoreTests/{OpenFocus,LaunchPlanner,AutomationCLI,Scenario,AgentSetup}Tests.swift`.
- Scope: the change (behaviour lines 1–17 and the Intent's Must/Decision lines). Pre-existing classes only where they touch the change's code path.
- No P0 XFAIL-C: the one confirmed class on the change's path (C1, automatic runs bring their new Ghostex session to the front) is fixed on this branch, so its scenarios are P0 GUARDs with a `Was:` line. C3 (pre-existing, same launcher code) is a P2 XFAIL-C; C2 (pre-existing, cause suspected) is not covered this round (see Not covered).

## 0. How to read
| Label | Meaning |
|---|---|
| `GUARD` | Correct today, must stay. |
| `XFAIL-C` | Fails today; bug confirmed by forensics (asserts inside `knownBug`). |
| `XFAIL-S` | Expected to fail; suspected from code (file:line in Evidence); the first run confirms. |
| `DECISION` | Asserts the recommended default of an open product decision (PD-n, section 4). |
| `CONTRACT` | A fact about Ghostex that the fake runner imitates. |
| `DEFERRED` | Planned, its batch is not built yet (real status in the body: "Status when built"). |

Layers: `unit` = a pure in-process call (PullPingCore, or a pure function or view model of the PullPing module), no process, no fakes; `it` = the app's Store or launcher driven against fakes (the fake runner, the captured launcher); `agent` = a test renders evidence off-screen, an agent judges it; `manual` = steps for a person on a real Mac.

Words used below:
- **Show** = Open & Show (`OpenFocus.show`); **Keep** = Open Without Showing (`OpenFocus.keep`).
- **Automatic run** = a rule or hook in auto mode, started by a poll (also queued and waiting runs). **Click** = a pop-up button, the eye button, a menu item.
- **Fake runner** = the injected process runner of `AgentLauncher` (harness H1): it records every argv and answers canned JSON; no real `ghostex`, shell or terminal runs.
- **Captured plan** = the `LaunchPlan` the Store hands to its injected launcher (harness H2), instead of launching.
- Timing: a launcher or `ghostex` call times out after 10 s; `session resume` checks Ghostex only when the transcript changed within 2 min (`SessionFinder.openWithin`); a second hand-off within 60 s is refused.

## 1. Model
**Actors**
- Poller → Store: automatic runs (`Store.handle` → `run(…, auto: true)`), queued runs and waiting runs (`Store.swift:465,537`).
- User clicks: pop-up run buttons and the eye button (`NotificationPanel.swift:703-721`), the chevron/row/toolbar Handle with Agent menus (`HandlerMenu`, `MainView.swift:658-697`), the Run Automation menu (`MainView.swift:628-654`), Settings pickers.
- Agents and coordinators via the CLI: `pullping run`, `session resume`, `handler run --dry-run`, `session set`, `rule/hook add|edit`, `automations focus` (`AutomationCLI`, `RunCLI`).
- Ghostex (outside dependency, launcher only): `projects --json`, `create-session` (prints `{session:{globalRef}}`), `focus <ref>`, `focus --agent-session-id … --if-running` (show the window).

**State**
| State | Written by | Read by | Cleared by | Redirectable in tests |
|---|---|---|---|---|
| `automations.json` → `AutomationFile.autoFocus` (default keep, lenient decode) | Settings picker, `automations focus` | `AutomationFile.focus(for:)`, `session resume` default | — | yes: `AutomationStore(url: nil)` (memory) or a sandbox file; app path via `PULLPING_AUTOMATIONS` |
| `automations[].focus` (rule/hook, nil = default) | rule editor "Opens", hook row picker, `rule/hook add|edit --focus` | `focus(for:)` | `--focus default` | same |
| `sessions[].focus` (link, nil = rule's) | linked-session row picker, `session set --focus` | `focus(for:)` (only when `link.sessionID == a.sessionID`), `session resume` | `--focus default`; `setLink` with another session id | same |
| `runs[].detail` (= launcher title + note: `" (not shown)"`, `" (sent to running session, not shown)"`, `" (focused running session)"`, `" (not focused)"`) | `Store.launch` record, `AutomationCLI.finishRun` | Recent Runs, forensics | prune | same |
| `runs/` prompt + script files | `AgentLauncher.run/draft` | the launched agent | `removeOldRuns()` (> 7 days) | NOT today: `AgentLauncher.runsDir` derives from `AutomationStore.defaultURL` (real Application Support unless `PULLPING_AUTOMATIONS` is set), and `removeOldRuns()` deletes there → H1 |
| Ghostex sessions / windows | Ghostex | `AgentLauncher` via `/bin/zsh -lc ghostex …` | — | NOT today: a login shell can resolve the real `ghostex`; a launch line spawns Terminal/iTerm2/Ghostty → H1 |
| Installed apps | system | `Launcher.isInstalled` (NSWorkspace) in `Store.launch` | — | NOT today → H2 |
| Failure notes | `Store.runFailed` | screen | — | NOT today: `NotificationPanels.shared.show(note:)` opens a panel and beeps (`Store.swift:1239-1244`) → H3 |
| Repo index | `Store.index` | `Store.launch` | — | yes: `file.repoFolders.roots = []` (default `~/Code` scans the real home) |
| Claude transcripts | Claude | `file.resolved` (`ClaudeSessions`, env `HOME`) | — | partly: use `agent: .codex` sessions in Store/CLI tests, or an env whose `HOME` is the sandbox |

**Focus resolution (who decides Show vs Keep)**
- Automatic run: `link.focus` (same session id as the resolved run) → rule/hook `focus` → `autoFocus` (`Automation.swift:602-605`, called with the resolved automation at `Store.swift:1320`).
- Click: the button's choice; plain buttons and menu items Show, the eye button and "Open Without Showing" items Keep (`Store.swift:1249,1274`).
- `pullping run`: `--focus` → as an automatic run would (`AutomationCLI.swift:992`).
- `session resume`: `--focus` → `link.focus` → `autoFocus` (`AutomationCLI.swift:1045`).
- `handler run --dry-run`: `--focus` → Show (`AutomationCLI.swift:1093`).
- Custom command target: plan focus forced to Show (`LaunchPlanner.swift:254`); no quiet button or menu section.

**Ghostex launch outcomes** (`AgentLauncher.swift:41-95`)
- New session: `projects --json` → `create-session`; Show → `focus <globalRef>` (miss: note `" (not focused)"`); Keep → no focus, note `" (not shown)"`.
- Resume: PullPing no longer sends a line to a session open in Ghostex; an open session gets events over the live connection (section N).

**Invariants**
- I1: an automatic run whose resolved focus is Keep issues no `ghostex focus`.
- I2: a plain click Shows whatever the file says; only the eye button and the Open Without Showing items Keep.
- I3: a custom command target always plans Show and never offers a Keep surface.
- I4: a missing or unknown `focus` / `autoFocus` value never makes the file, its rules or its links unreadable.

**0.15.0 additions** (only what the V, A, N and K scenarios need)

| State | Written by | Read by | Cleared by | Redirectable in tests |
|---|---|---|---|---|
| Settings and accounts blobs (preferences) | app (`Prefs.save`, merge by entry), `pullping settings|accounts` | app, CLI | — | yes: `Prefs.memory`, or a throwaway domain |
| `state.json` (`TrackedState`) | poller | app, CLI | retention | yes: `StateStore(url:)` |
| `automations.json` → `heads` (newest commit per open pull request: `oid`, `since`, `done`) | catch-up (`Store.catchUp`) | `CatchUp.missed` | a pull request that leaves tracking | yes (memory or sandbox file) |
| `automations.json` → `queuedRuns`, `waitingRuns`, `stackRuns`, `deliveries`, `runs`, `sessions` | matcher, delivery, CLI | app, CLI | each when done | yes |
| Live folder (registrations, inboxes) | plugin hooks and listener, app | app, CLI | process gone, sweep | yes: `PULLPING_LIVE_DIR` (H5) |
| Claude session registry `<config>/sessions/<pid>.json` in `$CLAUDE_CONFIG_DIR`, `~/.claude`, `~/.claude-*` | Claude Code | `ClaudeSessions.running` | process gone | yes: `env["HOME"]` = sandbox |

- Catch-up: a commit becomes `done` (reviewed, run, or caught up once) or waits 30 minutes and is queued when an automatic review rule fits. The first check of all marks everything `done`.
- Invariants: I5 an open conversation is never resumed; one event is delivered once. I6 a commit is caught up at most once, and only one that arrived after the update while a rule could take it. I7 nothing is posted to GitHub without a click; an export holds no token.

## 2. Scenario catalogue
### 2.0 Already covered (do not duplicate)
| Existing test | Guards |
|---|---|
| `OpenFocusTests.testResolutionSessionThenRuleThenSetting` | `focus(for:)` order link > rule > `autoFocus` with a hand-set session id; another session's link ignored; relink keeps (line 6) |
| `OpenFocusTests.testSetLinkKeepsTheChoiceOnlyForTheSameSession` | `setLink` same id keeps, new choice wins, other id → nil, file level (line 5) |
| `OpenFocusTests.testFileRoundTripAndOlderFiles` | minimal old file → keep; unknown `autoFocus` → keep; round trip of all three fields (lines 2–4) |
| `OpenFocusTests.testSupportedLaunchers` | `OpenFocus.supported` false only for custom (line 1) |
| `OpenFocusTests.testGhostexReuseAndCreatedSessionFollowTheChoice` | `found` reads `focused` on Show and the list on Keep; `focusCreated` nil on Keep (line 8) |
| `LaunchPlannerTests.testOpenWithoutShowingLaunchLines` | `open -g` Terminal/iTerm2, Ghostty without `activate`, same Ghostex line, custom forced Show (line 7) |
| `AutomationCLITests.testFocusFlags` | `--focus show|keep|default` on rule add/edit, `rule show`, `automations focus [show]`, status suffix when show, `focus default` refused for the setting, `session set` keep/relink/default, `session show` (line 16) |
| `AutomationCLITests.testRunAndResumeFocusDefaults` | `run` follows rule focus and `--focus`; `session resume` link nil → keep (setting at its default), link show, `--focus keep`; the focus reaches the Ghostex check; dry run default Show with a Show link; dry-run text line (lines 10, 16) |
| `ScenarioTests.testMenuWithALinkedSession` / `testMenuWithoutASession` | `HandlerMenuModel` Open Without Showing section for linked / none / earlier, default target only, none for a custom default (line 13) |
| `AutomationCLITests` dry-run JSON keys (`:667-670`), `session show` focus default (`:829`), Show resume wording (`:1046-1048`, `:1374`) | output shapes (line 16) |
| `LaunchPlannerTests.testGhostexFocusAndReuse` (`:195-222`) | `globalRef` shapes, `focus <ref>`, `focus --if-running` answers incl. the 12.14 switch toast, argv-only shell |
| `AgentSetupTests` (`:9-10`) | `docs/agent-setup.md` equals `AgentSetup.guide` (line 17) |
| `ScreenshotRenderTests.test_renderOpenFocusReview` | renders Settings/rule editor/panels/menus to PNG only when `RENDER_REVIEW` is set; asserts nothing (used by U-04) |

Not covered by any test today: everything in `AgentLauncher` (line 9), `Store.run/launch` focus (line 10), the pop-up quiet twins (line 11), the eye button rule (line 12), the menus' dispatch (lines 13–14), Settings (line 15), the keep-reuse CLI wording (line 16).
**0.15.0: existing tests that cover the release's other behaviour lines and earlier escapes** (no new scenario; a fix must keep them green)

| Existing test | Guards |
|---|---|
| `LimitNoticeTests.testARunHeldByTheCooldownSaysSoAndStartsOnce`, `S-10` | an event within 10 minutes of the last run waits and starts once |
| `FirstReviewTests` (all), `LimitNoticeTests.testAPushDuringTheFirstReviewWaitsThirtyMinutes` | a push during a first review; re-run when no review was posted; 3 failed starts, their notice and new tries on a new commit |
| `LimitNoticeTests.testTwoStoppedRunsGiveOneNoticeAndRunAnywayStartsOne`, `AutomationStoreTests.testPruneKeepsWhatTheRunLimitCounts` | run limit notice; runs per pull request survive the 500-run history cap |
| `S-11`, `StoreDeliveryTests` | a re-review rule with no link starts and links a session; an open session gets the event, nothing starts |
| `S-12`, `S-13`, `StacksTests` | one run per stack, resumed once, survives a restart |
| `CatchUpTests`, `LimitNoticeTests.testAMissedRunIsCaughtUpOnce` | first check is a baseline; once per commit; limits apply to a caught-up run |
| `RuleDelayTests`, `RuleDelayStoreTests` | rule delay: clock, newest commit, re-check, Run Now, Cancel |
| `RemindersTests.testNoReminderWhileTheAuthorOwesAnAnswer`, `testAReviewOfTheHeadSlowsRemindersToOneADay` | no reminders on the author's turn; one a day after an automatic review |
| `GitHubClientTests.testPermissionWarningAcrossRequests`, `testScopes`, `PollerTests.testMissingPermissionKeepsPartialData`; `GraphQLDecodingTests` | "Missing permission" for app and fine-grained tokens; CI status from the pull request |
| `DiscussionTests`, `AppliesToTests`, `StoreAppliesToTests` | first discussion sync is silent; discussion 43 and issue 43 apart; rules and Handle with Agent stay off discussions until ticked; missing permission loses nothing |
| `PullWatchTests`, `AgentStepTests.test_aListOnlyPullRequestOffersNothing` | Track Pull Requests: silent first sync, one alert per new one by a person, no automation or offer on one that is only on the list, clean-up, two accounts |
| `AppliesToTests.testNothingFromBeforeStartsOnAPullRequestIOnlyWatch`, `testTheWatchedTarget`, `WatchEverythingTests.test_theAgentButtonNeedsTheTarget` | nothing starts or is offered on a pull request I only watch, at either level, from a 0.14.1 file or by any other target; only `watched` lets it |
| `WatchLevelTests`, `PullWatchTests.testAPollSetsTheLevel`, `testMyOwnRepositoriesAreWatchedToo`, `ReposWatchTests`, `WatchEverythingTests` | level per repository: the most specific entry decides; every kind by level and actor, bots quiet; the menu-bar dot; `pullping repos watch`; Settings never overwrites the command line |
| `DiscussionDraftTests.testOnlyTheDraftWindowPosts`, `StoreDiscussionDraftTests` | a background draft posts nothing without a click |
| `NotifyTests.testOnlyOutcomesOnMineAreNew`, `testUpdateRules`, `SettingsTests`, `LastWordTests` | Updates defaults and per-repository lists; Waiting for My Reply never alerts, bots do not count, a reply takes it off |
| `StoreConfigTests`, `SettingsCatalogTests`, `SettingsImportTests` | app and command line both keep their change; every setting round-trips; all-or-nothing import; no secret in any output |
| `AgentSetupTests` | source plugin version = app version; install, update, uninstall only on request; bundled plugin found |
| `PromptDefaultsTests` | built-in prompts carry `{session_life_note}`, edited prompts stay, only the launcher knows Ghostex |
| `LookTests`, `PopupStyleTests` | wording and layout rules of the new look |

### R — Focus resolution
Which choice (Show or Keep) a run gets from the file, its links, its rule and the CLI defaults.

#### R-01 | P0 | unit | DECISION | An upgraded file with no focus anywhere opens automatic runs without showing
- Given: an `automations.json` shaped like a pre-change install: 5 rules `mode=auto`, `launcher=ghostex`, `target=ghostex`, no `focus` (2 with a `sessionID`), handler `mode=ask`, one target `ghostex` with `reuseRunning`, 3 links without `focus`, no `autoFocus` key.
- When: it is decoded and `focus(for:)` is asked for each rule as resolved on its pull request.
- Then: `autoFocus == .keep`, every rule and link `focus == nil`, every rule resolves to `.keep`; encode → decode keeps all of it.
- And: the same file plus `"autoFocus":"show"` resolves every rule to `.show`.
- Discriminates: the `autoFocus` key absent vs `"show"`: a default that stayed Show fails the first fixture, a hard-coded Keep fails the second.
- Evidence: forensics §1 installed config (5/5 rules auto + Ghostex, focus absent); `Automation.swift:470,490`; behaviour lines 2–4.
- PD: PD-1. Status when built: DECISION (default equals the branch: plain asserts).

#### R-02 | P0 | unit | GUARD | A rule that resumes the linked session runs with the link's choice
- Given: a rule with `sessionID = Automation.linkedSession` and `focus = .keep`; `autoFocus = .keep`; the pull request's link (agent codex, so no transcript lookup) has `focus = .show`.
- When: `AutomationCLI.prepareRun([id, "--pr", …])`.
- Then: `request.focus == .show` (the link, looked up with the resolved session id).
- And: link `focus = nil` → `.keep` (the rule); rule `focus = nil` and `autoFocus = .show` → `.show` (the setting).
- Discriminates: three fixtures, one level set each: a lookup with the unresolved automation (sentinel id) skips the link and returns `.keep` in the first.
- Evidence: `Automation.swift:602-605` matches only `link.sessionID == a.sessionID`; callers pass the resolved automation (`AutomationCLI.swift:992`, `Store.swift:1320`); line 6.
- Status when built: GUARD.

#### R-03 | P0 | unit | GUARD | Relinking keeps the session's choice only for the same session, whatever the repository's case
- Given: `session set --pr octo-org/widgets#12 --session <A> --focus keep`.
- When: `session set --pr Octo-Org/Widgets#12 --session <A>` (no `--focus`), then `session set --pr octo-org/widgets#12 --session <B>` (no `--focus`).
- Then: after the first relink the link's `focus == .keep`; after the second the link is `<B>` with `focus == nil`; one link remains.
- Discriminates: same id with another repository case vs another id: a `setLink` that matched case-sensitively drops the choice in step 1; one that always carried it keeps `.keep` in step 2.
- Evidence: `Automation.swift:593-597`; `AutomationCLI.swift:1360-1365`; line 5 (CLI path for another session has no test).
- Status when built: GUARD.

#### R-04 | P0 | unit | DECISION | An agent's session resume without a choice opens as PD-3 says
- Given: handler on, a link without `focus` (transcript older than 2 min), `autoFocus = .keep`.
- When: `prepareHandlerRun(["--pr", …])` with no `--focus`.
- Then: `request.focus == .keep` (PD-3 default B, the branch: `link.focus ?? autoFocus`).
- And: outside `knownBug` (true under both options): link `focus = .keep` → `.keep`; `--focus show` with that link → `.show`.
- Discriminates: `autoFocus = .keep` with no link choice: option A gives Show, option B (the branch: `link.focus ?? autoFocus`) gives Keep.
- Evidence: `AutomationCLI.swift:1045`; forensics C2: zero field records of a successful agent-started resume (no ` · by <session>` detail), so no data that Keep cures a resume problem; S5.
- PD: PD-3. Status when built: DECISION (asserts the branch's default B; no knownBug).

#### R-05 | P1 | unit | GUARD | A link with an unknown focus value keeps every link readable
- Given: a file with 3 links, one of them `"focus":"sideways"` (a value from a newer build), plus 2 rules.
- When: it is decoded.
- Then: 3 links, the odd one with `focus == nil`; the rules intact.
- And: the same file with `"keep"` in place of `"sideways"` decodes 3 links (setup check, outside `knownBug`).
- Evidence: `SessionLink` has a synthesized decoder (`Automation.swift:205-221`), so one bad value fails the array and `value(.sessions, sessions)` (`Automation.swift:482`) falls back to `[]`; the next app save writes it back empty. Rules and `autoFocus` are lenient (`:330`, `:490`).
- Was: `sessions == []` (all links lost); F-3 gave `SessionLink` a decoder that reads an unknown `focus` as nil.
- Status when built: GUARD.



#### R-06 | P1 | unit | GUARD | A link file with an unknown focus value on one link decodes every link (fix guard)
- Given: an automations.json whose sessions list has four links: `"show"`, `"sideways"`, `"keep"` and no focus.
- When: `AutomationFile` decodes it.
- Then: all four decode; foci are show, nil, keep, nil (a valid or absent value is not softened to nil).
- Evidence: fix-plan F-3 (proposed R-NEW1); check A F-3 REAL.
- Status when built: GUARD (lands with the F-3 fix).
### L — Launch plans and the Ghostex contract
What a Keep plan asks for, and the Ghostex facts the fake runner imitates.

#### L-02 | P1 | manual | CONTRACT | Ghostex create-session leaves the front app alone; ghostex focus brings the session forward
- Given: Ghostex 13.6 or later running behind another app (e.g. TextEdit frontmost); a scratch project.
- When: in Terminal: `ghostex create-session qa-probe --start --project-id <scratch id> --cwd /tmp --input 'echo hi'`; wait 3 s; then `ghostex focus <globalRef it printed>`.
- Then: after create-session the front app is unchanged and the new session is not on screen; after `focus` Ghostex shows that session.
- And: close the scratch session afterwards.
- Evidence: the change's premise (Ghostex starts sessions off-screen, never activates for CLI calls); forensics §2b: 0 activation events across ~131 launches, but the log records only "held" activations.
- Why manual: needs the real Ghostex and the real screen; run only with the owner's OK.

#### L-04 | P1 | manual | CONTRACT | Open Without Showing in Terminal, iTerm2 or Ghostty does not take the keyboard from another app; when that app is in front, the claim says so
- Given: owner's OK; Terminal (then iTerm2, then Ghostty) frontmost with the owner typing in window 1; a script that runs `sleep 30`.
- When: run the Keep launch line (`open -g -a Terminal <script>`, `open -g -b com.googlecode.iterm2 <script>`, Ghostty AppleScript without `activate`); then repeat with another app (Edge) in front.
- Then: record which window is key and where the next typed characters land. Expected: with another app in front, it stays in front; with the launcher app in front, its new window may become key — the Settings footer, README, CHANGELOG and guide must not promise "behind the app you are in" for that case.
- Evidence: check A M-1 (P1, code read `LaunchPlanner.swift:222-235`); no field data.
- Status: CONTRACT, manual, not run without the owner's OK.
### G — Ghostex launcher
What PullPing sends to Ghostex for Show and Keep (`AgentLauncher`, through the fake runner).

#### G-01 | P0 | it | GUARD | A new Keep session stays off-screen; a new Show session is brought forward by its ref
- Given: fake runner answers `projects --json` → `[{"projectId":"P1","path":"/w"}]`, the launch line → stdout `{"ok":true,"session":{"globalRef":"S1:P1:G7"}}`, exit 0; runs dir in the sandbox.
- When: `AgentLauncher` runs a Ghostex new-session plan with `focus = .keep`, then the same plan with `focus = .show`.
- Then: Keep → calls are `ghostex projects --json` and the `create-session` line, no `focus`; result `(nil, " (not shown)")`. Show → the same plus `ghostex focus S1:P1:G7` last; result `(nil, "")`.
- And: Show with create-session stdout without `globalRef`, or `focus` exiting 1 → result `(nil, " (not focused)")`, no further call.
- And: the prompt (0600) and script (0700) files exist only under the sandbox runs dir.
- Discriminates: `plan.focus` Keep vs Show with identical fake answers.
- Evidence: forensics C1 (~127 auto/handler Ghostex launches since 0.7.0, 34 on the busiest day); `AgentLauncher.swift:91-95`.
- Was: the base ran `ghostex focus <globalRef>` after every create-session, Keep or not.

#### G-05 | P2 | it | GUARD | A Ghostex that does not answer is reported as not answering, not as having no project
- Given: fake `projects --json` exits 1 (or times out).
- When: `AgentLauncher` runs a Ghostex new-session plan.
- Then: the error does not contain "open a folder in Ghostex" and says Ghostex did not answer.
- And: fake `projects --json` → `{"projects":[]}` → the error is "Ghostex listed no project; open a folder in Ghostex once, then try again" (outside the wrapper).
- Discriminates: exit 1 vs an empty list.
- Evidence: forensics C3: 3 run records 2026-12-14 in one poll, while the owner had projects; `AgentLauncher.swift:63-68` returns one text for both.
- Was: both gave "Ghostex listed no project; …"; the guard in `AgentLauncher.run` is now split (F-2), so only an empty list gives that text.
- Status when built: GUARD.


#### G-06 | P2 | it | GUARD | A Ghostex projects call that times out is reported as not answering
- Given: FakeRunner answers `ghostex projects --json` with a timeout (nil status).
- When: AgentLauncher runs a Ghostex plan.
- Then: the error says Ghostex did not answer, not "listed no project".
- Evidence: fix-plan F-2 (proposed G-NEW1).
- Status when built: GUARD (landed with F-2).

### S — App runs
Automatic vs clicked runs in the app, and the Keep twins of the pop-up's buttons (`Store`, captured plans).

#### S-01 | P0 | it | GUARD | An automatic run opens as its rule and the setting say, not as a click would
- Given: memory Store (H2–H3, fixtures of section 3: Run Automations on, a fresh store per case); an auto rule on a Ghostex target, `workingDirectory` = a sandbox folder, no `focus`; a tracked pull request.
- When: `store.run(rule, prID:, event: nil, auto: true)` with `autoFocus = .keep`; again with `autoFocus = .show`; again with `autoFocus = .show` and rule `focus = .keep`.
- Then: captured plan `focus` = `.keep`, `.show`, `.keep`; the run record detail = launcher title + the note the fake launcher returned.
- Discriminates: `autoFocus` inverted to Show: a run that took the click default (Show) fails the first and third fixture, a hard-coded Keep fails the second.
- Evidence: forensics C1; `Store.swift:1249,1274,1320`; line 10.
- Was: every automatic Ghostex run focused its new session (base `AgentLauncher.swift:90`).
- Status when built: GUARD.

#### S-02 | P0 | it | GUARD | A plain click opens and shows even when the file says Keep everywhere
- Given: `autoFocus = .keep`, rule `focus = .keep`, the pull request's link `focus = .keep` (rule resumes the linked session, agent codex).
- When: `store.run(rule, prID:, event: nil)` (a click, default focus), then `store.run(…, focus: .keep)` (the eye button).
- Then: captured plans: first `focus == .show`, second `focus == .keep`.
- Discriminates: every level of the file says Keep; only the click default can give Show.
- Evidence: `Store.swift:1249,1274` (`focus: auto ? nil : focus`); Intent "Clicks default to Show"; line 10.
- Status when built: GUARD.

#### S-04 | P0 | it | GUARD | A pop-up offer gets a Keep twin unless it is a background run or a custom command
- Given: one pull request with four ask-mode offers: a rule on a Ghostex target, on a Terminal target, a background rule and a rule on a custom-command target.
- When: the offer actions are built (H4 builder, no panel shown).
- Then: titles "Run Ghostex rule", "Run Terminal rule", "Review in Background", "Run Custom rule"; `quiet != nil` for the first two, `quiet == nil` for the last two.
- And: calling the Ghostex offer's `quiet` → captured plan `focus == .keep`; its `run` → `.show`.
- Discriminates: each offer differs from the Ghostex one in one property.
- Evidence: `Store.offerActions`; lines 1 and 11.
- Status when built: GUARD.

#### S-05 | P0 | it | GUARD | Handle with Agent buttons get Keep twins only when the default target can open without showing
- Given: handler on, a linked pull request (no earlier-session search runs), targets `[ghostex, custom]`.
- When: the handler actions are built (H4), then targets reordered to `[custom, ghostex]` and built again.
- Then: first build → Resume Session and New Session both `quiet != nil`; calling Resume Session's `quiet` → captured plan `focus == .keep`, `focusRunning == ["sessions","--json"]`. Second build → every `quiet == nil`.
- Discriminates: target order only: a rule keyed on any target (not the first) gives a twin in the second build.
- Evidence: `Store.swift:1168-1172`; lines 1 and 11.
- Status when built: GUARD.


#### S-07 | P1 | unit | GUARD | A failed run on an event never stops that event's waiting run from starting
- Given: a waiting run for event e whose session has closed, and a failed RunRecord (ok=false) for e (a click that failed).
- When: `AutomationMatcher.resume`, then `blocked` for e (manual).
- Then: the waiting run is in `start`; `blocked` returns nil; a failed `manual:<ts>` record still blocks the same id; an ok record for e still blocks.
- Discriminates: ok=false vs ok=true record for e — the wrong gate drops the waiting run on a failed record.
- Evidence: check B M-1 (P1), `AutomationMatcher.swift:61,135`.
- Status when built: GUARD (landed with F-6). Was: a failed record for the event blocked its waiting run forever; the gate now blocks only on an ok record or a `manual:` id.

#### S-10 | P1 | it | GUARD | A reminder offers the waiting run and says what it waits for
- Given: a linked rule with a run waiting for the cooldown.
- When: the buttons are built for a reminder, and for the event itself.
- Then: the reminder gets "Run Resume rule" and the line "Waiting to run Resume rule: it ran on this pull request a few minutes ago"; the event gets no button.
- Status when built: GUARD.

#### S-11 | P1 | it | GUARD | A re-review rule with no linked session starts a new one and links it
- Given: a rule for the linked session with My review "commented", no link.
- When: `startAutomatic` for a review request.
- Then: one captured plan; the pull request is linked with the plan's folder.
- Status when built: GUARD.

#### S-12 | P1 | it | GUARD | A push to a stack starts one run for all its pull requests
- Given: two stacked pull requests, both matched.
- When: the matches are held, then the stack is released.
- Then: one plan whose prompt starts "PullPing (stack):" and names both heads; both pull requests end up linked to the same session.
- Status when built: GUARD.

#### S-13 | P1 | it | GUARD | A linked stack resumes its session once
- Given: two stacked pull requests linked to one Claude session.
- When: the stack is released.
- Then: one plan, both links still on that session.
- Status when built: GUARD.

### U — Buttons, menus and Settings
The eye button, the menus' Open Without Showing items, and the Settings pickers.

#### U-01 | P0 | unit | GUARD | The eye button follows only the first run button and runs its Keep twin
- Given: `PanelModel`s with actions `[A(quiet), B(quiet), chevron]`, `[A(no quiet), B(quiet)]`, `[A(quiet)]`; each closure records which ran.
- When: `NotificationContent(model:…).content.actions` is read; the `eye.slash` action's `run` is called.
- Then: first model → exactly one `eye.slash` action, right after A, titled "A Without Showing"; second → none; third → one.
- And: calling it runs A's `quiet`, not A's `run` or B's anything.
- Discriminates: the second model (twin only on the second button): an eye per twin, or after any button, fails it.
- Evidence: `NotificationPanel.swift:703-721`; line 12. Calling `run` is safe: `Analytics.ran` records only for a panel on screen (`Analytics.swift:22-24`) and `showsRun` is false without one.
- Status when built: GUARD.

#### U-02 | P0 | it | GUARD | Every Open Without Showing menu item opens without showing; the same item above it shows
- Given: handler on, a linked pull request (codex link), targets `[ghostex, terminal]`.
- When: for each item of `store.handlerSections(pr)`, `store.perform(item.choice, prID:, event: nil, focus: item.focus)` (the menus' dispatch, `MainView.swift:669,692`), waiting for each run's record.
- Then: the items of the "Open Without Showing" section → captured plans `focus == .keep` on target ghostex; every other item → `.show`.
- Discriminates: "Resume Session" is in the first section and in the Open Without Showing section with the same choice; only `item.focus` differs.
- Evidence: `HandlerMenu.swift:29-55`; `Store.swift:1199-1207`; line 13 (the model is covered, its dispatch is not).
- Status when built: GUARD.

#### U-03 | P0 | unit | GUARD | Run Automation's Open Without Showing section lists only rules that open a session in a supported app
- Given: four rules applicable to one pull request: on a Ghostex target, on a Terminal target, a background rule, on a custom-command target.
- When: the menu's Keep list is read (H4: the filter moved out of the view, used by it).
- Then: exactly the Ghostex and Terminal rules, in that order.
- Discriminates: one property per excluded rule.
- Evidence: `MainView.swift:641-650`; lines 1 and 14.
- Status when built: GUARD.

#### U-04 | P0 | agent | GUARD | Settings offers the focus choice wherever an automatic run can open a session
- Given: memory Store: `autoFocus = .keep`; an auto rule, an ask rule and a background auto rule; a hook; a linked session with `focus = .keep`.
- When: the existing off-screen render (`RENDER_REVIEW=<sandbox dir>`, `test_renderOpenFocusReview`, extended with the ask-rule and background-rule editors) writes PNGs into the evidence folder.
- Then: (the agent judges the PNGs) Automations tab shows "Automatic runs" set to Open Without Showing; the auto rule's editor shows "Opens" with "Default (Open Without Showing)"; the ask and background editors show no "Opens"; the hook row and the linked-session row each show a focus menu (linked one on Open Without Showing).
- Evidence: `SettingsViews.swift:855,975-1011,1352`; line 15. `RENDER_REVIEW` is an env gate: scrubbed in `qa.sh`, set only for this render.
- Why agent: presence of a SwiftUI control cannot be read from a script without view introspection; no on-screen window is needed.
- Status when built: GUARD.

#### U-05 | P0 | manual | GUARD | The menu-bar panel and pop-up menus still close on an outside click, a window opening or an app switch
- Given: a dev build run by the owner, a pull request with a pop-up showing Run + eye buttons and the chevron menu.
- When: (1) open the menu-bar panel, click the desktop; (2) open it, open Settings from it; (3) open it, Cmd-Tab to another app; (4) open the chevron menu on the pop-up, click outside; (5) hover the eye button, then click outside.
- Then: the panel closes in 1–3, the menu closes in 4, no stuck tooltip or floating panel in 5; the eye button runs nothing unless clicked.
- Evidence: Intent "popovers still close on outside click/window open/app switch"; forensics G5 (0.7.0 rule, no headless test exists).
- Why manual: closing on outside clicks and app switches needs the real window server; no headless form decides it.

### C — CLI output and docs
What `pullping` prints for the new choice, and the docs that tell agents about it.

#### C-01 | P0 | unit | GUARD | A Keep resume says the session is open in Ghostex and not shown
- Given: a `session resume` request on Ghostex for session `1a2b3c4d-…` (handoff).
- When: `finishRun` with note `GhostexSessions.notShownNote`.
- Then: "Resumed claude 1a2b3c4d… on octo-org/widgets #12 in Ghostex (…)."; the one run record's detail ends with the note.
- Discriminates: a Keep note that never reaches the record fails the second assertion.
- Evidence: `AutomationCLI.finishRun`; line 16. PullPing no longer sends a line to a session open in Ghostex, so the two "is open in Ghostex" sentences are gone.
- Status when built: GUARD.

#### C-03 | P0 | unit | GUARD | --focus default is refused where nothing falls back, and a dry run stands for a click
- Given: a rule, the handler on, a link with `focus = .keep`, `autoFocus = .keep`.
- When: `run <id> --pr … --focus default`, `session resume --pr … --focus default`, `handler run --pr … --dry-run --focus default`, `automations focus sideways`; then `handler run --pr … --dry-run`; `automations status`, `automations status --json`; `session list`.
- Then: the four refusals exit 2 with "--focus must be show or keep" (without "(or default)"); the dry run prints `focus        show (Open & Show)`; status has no " · automatic runs" suffix; JSON `autoFocus == "keep"`; `session list` shows `focus keep` on that link and nothing on a link without a choice.
- Discriminates: everything in the file says Keep, so only the click default gives the dry run Show; `allowDefault` false vs true (`rule edit --focus default` is accepted, covered).
- Evidence: `AutomationCLI.swift:819-822,970,1045,1093,1216-1241,1383`; line 16.
- Status when built: GUARD.

#### C-04 | P0 | unit | GUARD | The agent guide's focus commands work as written and the guide and changelog announce the choice
- Given: `AgentSetup.guide`; a temp automation store.
- When: each `pullping automations focus …` line of the guide (`keep`, `show`, bare) runs through `AutomationCLI.run`.
- Then: each exits 0; bare prints "Automatic runs: <choice> (…)"; the guide also names `--focus`; `GuideContent` has the news page `open-without-showing` whose text names "Open Without Showing"; `CHANGELOG.md` names "Open Without Showing" (anywhere: the section moves at release).
- Evidence: `AgentSetup.swift:73-99`; `GuideContent.swift:96`; line 17. Lives in the PullPingScreenshotTests target (`GuideContent` is in the app module).
- Was: the guide named `pullping automations focus keep|show` but never `--focus`; F-1 added a paragraph naming `--focus show|keep` with real `rule edit`, `hook edit`, `session set` examples.
- Status when built: GUARD.


#### C-05 | P1 | unit | GUARD | The pullping skill doc names the focus choice and its commands
- Given: `plugin/pullping/skills/pullping/SKILL.md`.
- When: read.
- Then: it names `--focus show|keep` (rule/hook/session set) and `pullping automations focus`, says a resume opens without showing, and does not claim a link's choice wins over its rule's (only when a run resumes that session).
- Was: 0 focus hits in the file (F-1 added the "How it opens" bullet and the resume sentence).
- Evidence: check A F-1 TEST TOO NARROW (proposed C-NEW1).
- Status when built: GUARD (lands with F-1).
### N — Live connection
Pushing an event into an open session, resuming a closed one, and saying so when neither works. N-01 to N-04 and N-09 are scenario tests; N-10 waits for the lead's decision.

#### N-01 | P0 | unit | GUARD | Every row of the routing table and of the after-push table picks one action
- How: `DeliveryTests` fixtures: push, resume, wait, ring once more, take back, give up; the event id is stable and a second try differs.
- Status when built: GUARD.

#### N-02 | P0 | unit | GUARD | An open conversation is never resumed, and a closed one only after a second look
- How: a session open without a registration waits; a session that is gone is looked at twice, 10 s apart; two events never start two resumes.
- Status when built: GUARD.

#### N-03 | P0 | unit | GUARD | The live folder delivers an event once, into the conversation it was written for
- How: `LiveTests`: push, take, take back, a dead process's registry removed, one listener per agent, an id like `../x` refused.
- Status when built: GUARD.

#### N-04 | P0 | unit | GUARD | The five hooks register, hand over at a turn end and protect an open question
- How: `LiveHookTests`: hook JSON in, registry and output out; every hook exits 0.
- Status when built: GUARD.

#### N-05 | P0 | live | DEFERRED | A real session gets events idle, working, after an interrupt, with a question open and after a resume
- How: `Tests/e2e/run.sh`: a private pseudo-terminal session with the plugin and a scratch live folder.
- Status when built: GUARD.

#### N-06 | P1 | live | DEFERRED | With the listener stopped the turn end hands the event over; after /clear the old conversation's event stays out
- How: `Tests/e2e/run.sh`.
- Status when built: GUARD.

#### N-07 | P0 | manual | DEFERRED | Each notice shows the session's name, folder and id and its buttons do what they say
- How: steps on the owner's Mac: a session without the plugin, a resume that fails, Handle with Another Session.
- Status when built: GUARD.

#### N-08 | P1 | manual | DEFERRED | `setup install --claude` installs the plugin from the app bundle and `live test` prints delivered
- How: steps on the owner's Mac.
- Status when built: GUARD.

#### N-09 | P0 | it | GUARD | A restart with an event on its way delivers it once
- Given: a linked session that is closed; a delivery already `launched` (first fixture) and one already `pushed` into a connected session (second); `automations.json` saved.
- When: a second Store loads the saved file (as after a restart) and follows the deliveries, 8 looks.
- Then: first fixture: no new resume plan, the record ends when the session registers; second: the inbox holds the event once, no resume plan.
- And: a record still `waiting` for the closed session resumes exactly once after the restart (setup proof that the second Store delivers at all).
- Discriminates: `launched` / `pushed` against `waiting`: a Store that started over from the event would plan a second resume in the first two.
- Evidence: behaviour "an event is delivered once", "a closed session is resumed only after a second look"; `Store.swift:start` clears only the notices; `Delivery.swift` (`follow`, `launched`).
- Status when built: GUARD.

#### N-10 | P0 | it | GUARD | Handle with Another Session never lets the old session run a second event beside the new one
- Given: two events pending for one closed or unreachable session, its notice showing; a rule for the linked session.
- When: Handle with Another Session is pressed on one; then the old session opens with a listener; then the pull request's link moves to the new session.
- Then: one new-session plan with the take-over note; the old conversation's inbox receives nothing within the 15-minute take-over window; after the link moves the second event reaches the new conversation exactly once.
- And: the same setup without the press delivers both events to the old session (setup proof).
- Discriminates: two events, one pressed: an implementation that marks only the pressed record pushes the other to the old session.
- Evidence: `Deliveries.swift` (`handleWithAnotherSession`), `Delivery.swift` `waiting` (`tookOverAt` across the pull request); behaviour "Handle with Another Session".
- Status when built: GUARD.

#### N-11 | P1 | it | GUARD | The packaged plugin takes the app's version
- Given: a copy of `plugin/pullping/.claude-plugin/plugin.json` in the sandbox.
- When: the `sed` line of `Scripts/package_app.sh` (read from the script, not retyped) runs on the copy with `PLUGIN_VERSION=9.9.9`, then with `9.9.9-dev.42`; no packaging run.
- Then: the copy parses as JSON, `version` is the given one each time, every other key is unchanged.
- And: the script takes `PLUGIN_VERSION` from `CFBundleShortVersionString` and adds `-dev.<build>` when `RELEASE` is empty.
- Discriminates: `9.9.9` differs from the committed version, so a `sed` that matches nothing fails.
- Evidence: `Scripts/package_app.sh` (the plugin block); behaviour "the plugin's version equals the app version"; the source side is `AgentSetupTests.testPluginVersionIsTheAppVersion`.
- Status when built: GUARD.

#### N-12 | P0 | it | GUARD | Without Ghostex, a closed session resumes in Terminal and an open one waits
- Given: targets `[terminal]`, `installed` answers false for Ghostex, a linked session.
- When: an automatic run is delivered with the session (1) closed, (2) open without a live connection.
- Then: (1) one plan with launcher Terminal whose launch line holds no `ghostex`; (2) no plan, the event waits, the notice offers no Show Session and the window call is never made.
- And: no file under `plugin/` contains `ghostex`.
- Discriminates: closed against open; a Ghostex target in place of Terminal would show in the launch line.
- Evidence: behaviour "no dependency on Ghostex or any other tool outside the launcher the user picked"; `DeliveryDesk.resumePlan`, `Deliveries.swift` (`showSession`).
- Status when built: GUARD.

#### N-13 | P0 | unit | GUARD | A session open under any Claude profile folder counts as open
- Given: `env["HOME"]` = sandbox; a registry entry for session S in `.claude-work/sessions/<pid>.json` with this test's own pid; no `CLAUDE_CONFIG_DIR`, nothing in `.claude`.
- When: a delivery for S is looked at twice, 10 s apart.
- Then: no resume action.
- And: the same entry moved to `.claudex/sessions/` (not a profile folder) resumes on the second look (setup proof).
- Discriminates: the folder name: an implementation that looks only at `~/.claude` resumes a second copy in the first case.
- Evidence: `ClaudeSessions.swift` (`configDirectories`), `DeliveryDesk.swift` (`running`); behaviour "PullPing sees open sessions under every `~/.claude*` folder"; no test names a `.claude-*` folder.
- Status when built: GUARD.

#### N-14 | P1 | it | GUARD | A waiting event holds during a pause and goes when its pull request is muted
- Given: an event waits for a session that is open without a connection.
- When: the session closes while PullPing is paused; later the pull request is muted.
- Then: nothing opens while paused and the event stays; muted, it is dropped with a line in Activity.
- Discriminates: paused keeps, muted drops.
- Evidence: independent check.

### V — Upgrade from 0.14.1
Old settings, rules and state keep working: nothing lost, nothing starts, no alert storm. Fixtures are written in 0.14.1's shape with made-up values.

#### V-01 | P0 | unit | GUARD | Every 0.14.1 setting keeps its value, and the count gains only Waiting for My Reply
- Given: fixture `v0141-settings.json`: every stored key of 0.14.1's `AppSettings`, each with a value that is not the default (badge reasons a subset, `alertStyles`, `needStyles`, lists, `pausedUntil`).
- When: this build decodes it, encodes it and decodes again.
- Then: every old key has the fixture's value; `badgeReasons` = the fixture's plus `waitingReply`; `trackDiscussions`, `countBotIssues` off, `updateKinds` the default, `updateKindsByRepo` empty.
- And: with `waitingReply` then switched off, save and load keeps it off.
- Discriminates: every value differs from the default, so a fallback to default settings fails each assert.
- Evidence: `Settings.swift:158-205`; upgrade promise; no existing test feeds a whole 0.14.1 blob.
- Status when built: GUARD.

#### V-02 | P0 | it | GUARD | The first check after the update starts nothing and shows nothing from a 0.14.1 rules file
- Given: the Store with `v0141-automations.json` (working folders pointed into the sandbox), open pull requests that fit its automatic rules, no `heads`.
- When: the first check runs with no events, then a second one 31 minutes later (heads backdated).
- Then: no launch plan, no queued run, no failure or notice, every head `done`; the file keeps every rule.
- And: one head set not done and backdated gives exactly one plan (proves these rules can start).
- Discriminates: the backdated not-done head against the baseline heads.
- Evidence: `CatchUp.swift:31`, `Store.swift:catchUp`; `LimitNoticeTests.testAMissedRunIsCaughtUpOnce` uses the same backdating; upgrade promise.
- Status when built: GUARD.

#### V-03 | P0 | unit | GUARD | A 0.14.1 state file replays no event, and Waiting for My Reply raises the count once without alerting
- Given: fixture `v0141-state.json` (0.14.1 keys only: tracked items with read events, account baselined), one open issue in an own repository whose last comment is someone else's, one whose last comment is mine; a fake GitHub returning the same items.
- When: two polls run.
- Then: both report no events; after the first the count is the old count + 1 and that item's reason is `waitingReply` with a style that never alerts; after the second the count is unchanged; no `state.broken.json`.
- Discriminates: last word theirs against mine (count +1 against +0); first poll against second.
- Evidence: `Poller.swift` (first-sync gates), `LastWord.swift`, `Attention.swift:261`; upgrade promise "no alert storm".
- Status when built: GUARD.

#### V-04 | P0 | unit | GUARD | The first saves over a 0.14.1 blob keep what the app and the command line each changed
- Given: `Prefs.memory` holding `v0141-settings.json`; the app's loaded copy of it.
- When: `pullping settings set trackDiscussions true` runs, then the app changes `pollIntervalMinutes` and saves with its old copy as the base.
- Then: the stored blob has both changes and every other fixture value.
- Discriminates: the two changes are on different keys and both differ from the default.
- Evidence: `Prefs.swift` (`save(_:was:)`, `mergedJSON`); key-by-key merge is covered for current data by `SettingsCatalogTests.testAnAppSaveKeepsAnOutsideChangeOfEveryKey`, not from an old blob.
- Status when built: GUARD.

#### V-05 | P0 | unit | GUARD | An export holds no token, and two exports of the same settings are identical
- Given: a setup from the two 0.14.1 fixtures with rules on many event kinds and all three "applies to" values; a fake token put in the account's token service, the ntfy token and fallback-URL entries, the ntfy server's user info, a linked session and a hook.
- When: `pullping settings export` runs twice.
- Then: neither output nor the file contains the token or the ntfy topic.
- And: (bug assert) every rule's `kinds` is in the command line's kind order and `appliesTo` in the declared order, and the two outputs are byte-identical.
- Discriminates: more than 20 kinds in a rule: a set's own order cannot match the listed order by chance.
- Evidence: `SettingsFile.swift` (`rule` encodes `Set` fields; `.sortedKeys` does not sort arrays), `Automation.swift:324,328`; behaviour "export never contains a token".
- Today: the lists come out in set order, which changes between runs.
- Status when built: XFAIL-S.

#### V-06 | P0 | unit | GUARD | An export of an upgraded setup imported into a new one gives the same values
- Given: the setup of V-05 and an empty one (default settings, no rules).
- When: export from the first, import into the second, then `settings list --json` and the rules on both.
- Then: every key except `ntfyTopic` and Open at Login is equal; the rules are equal field by field (lists in any order), with the linked-session rules still linked.
- Discriminates: every setting differs from the default, so a key the import skipped shows.
- Evidence: `SettingsFile.swift` (`export`, `apply`); `SettingsCatalogTests.testEveryKeyRoundTripsThroughGetExportResetAndImport` covers one key at a time, not a whole upgraded setup into an empty one.
- Status when built: GUARD.

### A — Automations
When an automatic run starts, waits or is skipped: first reviews, missed commits, pause, and several holds at once.

#### A-01 | P0 | unit | GUARD | After my review is dismissed, a push goes to the re-review rule on the linked session at once
- Given: a first-review rule and re-review rules for the linked session; a link; my review posted after the first-review run (run less than a day old) and now `DISMISSED` by a push.
- When: the plan runs for that push and the dismissal, then again 31 minutes later with the queue it returned.
- Then: at once exactly one run, of a re-review rule, for the linked session; no first-review wait in the queue and no "waits for the first review" line; the first-review rule starts nothing, now or later.
- And: (outside the wrapper) a run that started after the dismissed review still holds the push as a running first review.
- Discriminates: review submitted after the run against before it: "dismissed always means a new first review" and "a finished run is still running" each fail one.
- Evidence: field class 0.15 C1 (1 case: the push was held for 30 minutes, then a second new session started); `FirstReview.swift:20-30` (`isMissing` includes DISMISSED, any run younger than a day counts), `Automation.swift:180-183` (no re-review condition holds DISMISSED), `AutomationMatcher.swift:263-281`.
- Today: the push waits "for the first review", then the first-review rule starts a new session beside the linked one.
- PD: PD-4.

#### A-02 | P0 | unit | GUARD | After my review is dismissed with no linked session, a push starts one re-review run at once
- Given: A-01's rules and runs, no link.
- When: the same two checks.
- Then: at once exactly one run, of a re-review rule (it starts a new session and links it); no wait; no first-review run later; no second session.
- Discriminates: no link against A-01's link; the 31-minute check catches the late duplicate.
- Evidence: 0.15 C1; same code; `S-11` (a re-review rule with no link starts a session).
- Today: held, then the first-review rule runs again.
- PD: PD-4.

#### A-03 | P0 | unit | GUARD | A pull request seen for the first time without an event of its own is a baseline, not a missed commit
- Given: `heads` from an earlier check with pull request P1.
- When: P2 and P3 appear with no event (an added or re-enabled account: its first sync is silent), P4 appears with a review request and no run for it, P1 gets a new commit; checks at once and 31 minutes later.
- Then: (bug assert) P2 and P3 are never caught up.
- And: (outside the wrapper) P4 and P1 are each caught up once.
- Discriminates: with and without its own event; new pull request against a known one with a new commit: "every new one is a baseline" loses P4.
- Evidence: `CatchUp.swift:31` (`done: known == nil` is true only on the very first check of all).
- Today: P2 and P3 are queued 30 minutes after they appear.

#### A-04 | P0 | unit | GUARD | A commit no rule could take when its 30 minutes were over starts nothing later
- Given: `heads` from an earlier check; a new commit; and, one case each, the rule off, the repository outside the rule's list, the pull request muted, hidden, snoozed, its account disabled, a draft.
- When: a check 31 minutes later, then the obstacle is removed, then checks at once and an hour later.
- Then: (bug assert) no run in any case, and still none after a save and load of the file.
- And: (outside the wrapper) a rule turned on 20 minutes after the commit, before the 30 are over, gives exactly one run at 31 and none after.
- Discriminates: removed before or after the 30 minutes: "done on first sight" fails the late enable, "never done" fails the cases.
- Evidence: 0.15 S1 (22 open pull requests kept a not-done head for hours, all excluded from every rule); `CatchUp.swift:36-48` (`done` only on a review, a run or a match).
- Today: all of them are queued as "missed earlier" on the next check after the change.

#### A-05 | P0 | it | GUARD | Turning Run Automations back on starts no backlog
- Given: the Store with one automatic rule and a baseline check done; Run Automations off.
- When: the pull request gets a new commit, a check runs, 31 minutes pass (heads backdated), a check runs; then Run Automations on, a check, 31 more minutes, a check.
- Then: (bug assert) no launch plan.
- And: (outside the wrapper) a commit that arrives after it is on again, unhandled for 31 minutes, gives one plan.
- Discriminates: a commit from the off time against one from after it.
- Evidence: `Store.swift:catchUp` returns before `CatchUp.missed` when automations are off, so `heads` keeps the old commit and the new one counts as new at re-enable.
- Today: every commit that arrived while off is queued 30 minutes after turning on.

#### A-06 | P1 | it | DECISION | What arrives while PullPing is paused is caught up after the pause
- Given: as A-05, but Pause instead of Run Automations off.
- When: the same steps.
- Then: no plan while paused; after the pause, exactly one plan for the commit, and no second one.
- Discriminates: Pause against Run Automations off (A-05 expects none).
- Evidence: `Store.swift:catchUp` (`!isPaused`), `AutomationMatcher.plan` drops events while paused; CHANGELOG "Missed runs are caught up".
- PD: PD-5.

#### A-07 | P1 | unit | GUARD | A delayed stack, a cooldown wait and a first-review wait survive a restart and each starts once
- Given: one rules file with a 30-minute delayed rule on a stack of two, a re-review held by the 10-minute cooldown on a third pull request, and a push waiting for a first review on a fourth.
- When: simulated checks every few minutes for 90 minutes, with the file encoded and decoded between checks and the first review posted at minute 20.
- Then: exactly one run for the stack covering both, one for the third after its cooldown, one re-review for the fourth after minute 20; queue and held lists end empty.
- Discriminates: three different holds in one file: a key that mixes them drops or doubles one.
- Evidence: `AutomationMatcher.plan`, `Stacks.release`, `RuleDelay`; each hold has its own test, none has all three across a restart.

#### A-08 | P0 | unit | GUARD | A push that dismissed my approval starts one run when a first-review rule listens to pushes too
- Given: a rule for pull requests without my review that listens to new commits, the rule for approved ones, an approval dismissed by a push.
- When: the plan runs for that push.
- Then: only the first-review rule runs, as in 0.14.1; with the approved rule alone, that one runs.
- Discriminates: the two rules together against the approved one alone, in both orders.
- Evidence: fix review of F-1.

#### A-09 | P0 | unit | GUARD | A request that arrives during a pause on a new pull request is caught up once
- Given: PullPing paused; a pull request it has not seen arrives with a review request.
- When: checks while paused, then after the pause.
- Then: nothing while paused, one run after it, never a second.
- Discriminates: first seen during the pause against first seen after it without an event (A-03).
- Evidence: fix review of F-2.

#### A-10 | P0 | unit | GUARD | A rule for some people's events is never caught up
- Given: an automatic review rule with Only from; a new commit nobody handled.
- When: checks 30 and 90 minutes later.
- Then: no run; the same rule without Only from gets one.
- Discriminates: with and without Only from.
- Evidence: independent check: the catch-up event named the author as the actor.

#### A-11 | P0 | unit | GUARD | My own push is no missed run
- Given: a review rule; the new commit is mine or my agent's.
- When: checks 30 and 90 minutes later.
- Then: no run; a push without an event of mine gets one.
- Discriminates: own push against an unknown one.
- Evidence: independent check.

#### A-12 | P0 | unit | GUARD | A push right after a first review started waits for that review
- Given: only a review-request rule; its run started, no review posted; the author pushes.
- When: checks up to two hours later.
- Then: nothing in the review's first 30 minutes nor in the 30 after them, then one run.
- Discriminates: with the running review and without a run.
- Evidence: independent check.

### K — New look
The redrawn panel and notifications, judged from off-screen pictures.

#### K-01 | P1 | agent | DEFERRED | The panel and notifications read correctly in light and dark in every state
- Given: the existing `LookRenderTests` (sample data, off-screen window that is never ordered front).
- When: `RENDER_LOOK=<evidence folder>` `swift test --filter ScreenshotRenderTests/test_renderLook`, started from a clean environment as for the baseline.
- Then: (the agent judges the PNGs) no clipped or overlapping text in full, long, scrolled, empty, first-load and error panels and each notification style; the headline count and the ring agree with the rows; both appearances are readable.
- Evidence: behaviour "A new look"; `LookRenderTests.swift`.
- Why agent: clipping and legibility are judgements; no on-screen window is needed and no test file changes.
- Status when built: GUARD.

## 3. Harness
Smallest first. Every seam keeps production behaviour unchanged: the production call sites pass today's values.

- **H0 qa.sh environment.** `run_tests` exports `PULLPING_AUTOMATIONS=$QA_SANDBOX/automations.json` and `PULLPING_STATE=$QA_SANDBOX/state.json`, so anything that still derives a path from them lands in the sandbox. `SCRUB_RE` adds `PULLPING_DEMO`, `RENDER_REVIEW`, `CLAUDE_CODE_SESSION_ID`, `GHOSTEX_*`, `ZMX_*` (plus the gates `grep -rhoE 'environment\["[A-Z_]+"\]' Sources Tests` finds).
- **H1 AgentLauncher runner seam (B1).** Split `AgentLauncher.run(_:)`, `draft(_:environment:)`, `focusRunning(sessionID:agent:focus:)` and the private `ghostex(_:environment:)` so each has an internal form that takes `runsDir: URL` and `runner:` as required parameters (no defaults); the existing static entry points call them with `AgentLauncher.runsDir` and the real Process runner. The runner gets (arguments after `/bin/zsh`, cwd, environment, capture stdout?) and returns (exit status or nil for timeout/not started, stdout data, stderr text).
  - Fake runner (test helper): records each call's arguments; answers by the `ghostex` subcommand in the argv (`projects`, `sessions`, `focus`, `send-message`) or, for the launch line (`-lc <line>`), by whether the line starts with `ghostex create-session`; canned stdout + exit status per command; never spawns anything, so no real `ghostex`, login shell, Terminal, iTerm2 or Ghostty can run.
  - Its `sessions --json` rows carry the nine keys Ghostex prints: `title, globalRef, zmxName, projectName, projectPath, projectId, status, agentName, agentSessionId`, fake values only.
  - Each test passes `sandbox/runs` as `runsDir` and asserts nothing was written outside it.
  - Why not a fake `ghostex` on PATH: `zsh -lc` reads the login profile and can resolve the real `ghostex`; a launch line spawns a terminal; `removeOldRuns()` deletes in the real runs dir when `PULLPING_AUTOMATIONS` is unset.
- **H2 Store launcher + installed seam (B2).** Two internal `@ObservationIgnored` Store properties: `launcher: (LaunchPlan) async -> (error: String?, note: String)` (default `AgentLauncher.launch`) and `installed: (Launcher) -> Bool` (default `{ $0.isInstalled }`); `Store.launch` uses them (`Store.swift:1316,1329`). Tests capture the `LaunchPlan`, return a canned success, and wait (≤ 5 s) for the run record in the memory `AutomationStore`. The success path's `NotificationPanels.shared.setRun(.starting/.running)` and its later `dismissRun` open nothing without a panel on screen (`model(showing:)` is nil, `NotificationPanel.swift:162-165,329-351`).
- **H3 Store failure sink (B2).** `runFailed` (`Store.swift:1239-1244`) beeps and opens a note panel. Add an internal optional `failureSink: ((String, String) -> Void)?`; when set, `runFailed` calls it and returns. Every S/U test sets it and fails with `HARNESS:` if it fires unexpectedly.
- **H4 Quiet-twin builders (B2).** Move the offer button builder (`Store.swift:641-648`) into an internal `offerActions(pr:offers:live:) -> [PanelAction]` that `show` calls; make `handlerActions` internal; move the Run Automation menu's Keep filter (`MainView.swift:642`) into an internal Store method the view calls. None of them shows a panel.
- **Fixtures.** `Fixtures.sampleStore()` (memory, `persist: false`) plus `mutateAutomationFile`; `repoFolders.roots = []` (the default `~/Code` makes `Store.index` scan the real home); the handler, the rules and every link use agent codex (a Claude "New Session" would set a new Claude link, and the next resume's `file.resolved` reads the real `~/.claude/projects`, `Store.swift:1296-1311`); Run Automations on (`file.enabled`, else `Store.run` returns silently) and the handler on where used; each case on a fresh store or its own tracked pull request (a manual event id has 1 s resolution and `AutomationMatcher.blocked` refuses a second run on the same event or past `maxRunsPerPR`, `AutomationMatcher.swift:61-62`); working directories are sandbox folders; no `{repo_dir}` placeholders.
- Never drive `Store.handle`, `Store.show`, `NotificationPanels.shared.show` or `Store.runFailed` without H3: they open panels and play sounds on the real screen.

**0.15.0 additions.** No production seam is needed; all use what the Store and core already take.

- **H5 qa.sh environment (B4).** `run_tests` also exports `PULLPING_LIVE_DIR=$QA_SANDBOX/live` and `PULLPING_REQUESTS=$QA_SANDBOX/requests` (the scrub removes them and nothing sets them again).
- **H6 Old-shape fixtures (B4).** `Tests/PullPingCoreTests/Fixtures/v0141-settings.json` and `v0141-state.json`, made from the 0.14.1 tag's types (`git show v0.14.1:Sources/PullPingCore/{Settings,Models}.swift`) with made-up values; `v0141-automations.json` exists. The settings fixture must list every key of 0.14.1's `AppSettings`.
- **H7 Preferences clean-up (B4).** `SettingsCatalogTests.testConcurrentWritersLoseNothing` leaves one empty `com.example.pullping-tests.<uuid>.plist` in the user's `~/Library/Preferences` per run. Use a domain that is a path inside the test's temp folder, or remove the file after the preferences daemon has written; check that the count of such files does not grow over one run. Delete only files of that name pattern made by the run.
- **H8 Store restart (B6).** A second `makeStore` that loads the first one's `automations.json` after an encode and decode, with the same live folder. A scenario test must be a `QACase` method: N-09 and N-10 go into `StoreDeliveryTests` (already one); the classes that take N-01 to N-04 (`DeliveryTests`, `LiveTests`, `LiveHookTests`) become `QACase` subclasses.
- **Backdating.** The catch-up clock is moved by rewriting `heads[…].since` (as `LimitNoticeTests` does); no clock seam.
- Scenarios that drive `store.handle` pass reports with no events, so no panel can open.

## 4. Product decisions
| PD | Question | Options | Recommended default (tests assert this) | Scenarios |
|----|----------|---------|------------------------------------------|-----------|
| PD-1 | How do automatic runs open when neither their session, rule nor hook chose? | A Open & Show (before this change) / B Open Without Showing (`autoFocus` default keep) | B: field data shows the change cures a real failure: 127 Ghostex launch records since 0.7.0 (131 in all), each a create-session that the code followed with `ghostex focus` (34 automatic runs on the busiest day, 12-16), 5 of 5 installed rules are auto + Ghostex (forensics C1). Caveat: no record measured the window coming forward; the evidence is the code plus the reported complaint. Common case: clicks still Show. | R-01 |
| PD-3 | How does `pullping session resume` open when neither `--focus` nor the link chose? | A Open & Show (before this change) / B `link.focus ?? autoFocus`, i.e. Keep by default (branch) | B (lead decision): agents call `session resume` mostly from runs nobody clicked (the handler prompt's hand-off), the same chain PD-1's data covers (forensics C1: 127 launches, 5 of 5 rules auto + Ghostex); a click never goes through this command. Open question to the owner: A if an agent's hand-off should come to the front. | R-04 |
| PD-4 | Which re-review rule takes a push when my review was dismissed after the first review? | A none: only the first-review wait, then the first-review rule again (today) / B the automatic re-review rule for approved pull requests takes it at once, on the linked session when there is one | B (lead decision): field class 0.15 C1, 1 case: a 30-minute hold and a second new session beside the linked one. No review condition holds a dismissed review today, so removing the hold alone would leave the push with no rule; the fix must say which conditions take it. Common case unchanged: a first review still running keeps the hold. A push dismisses approvals and nothing else, so the rule for approved pull requests takes it; other conditions stay as they are. | A-01, A-02 |
| PD-5 | Are commits that arrived while PullPing was paused caught up after the pause? | A yes (today) / B no, a baseline, as for Run Automations off | A: today; no field data (no "missed earlier" line yet), and a pause mutes, it does not turn rules off. | A-06 |

## 5. Batches
Each batch is one implementer run and one local commit; `qa.sh` is green after each (DEFERRED IDs flipped to their "Status when built" in that batch's commit).

| Batch | IDs | Files | Harness |
|---|---|---|---|
| B1 | G-01 | `Sources/PullPing/AgentLauncher.swift` (seam); `Tests/PullPingScreenshotTests/LauncherQATests.swift` (new, `@testable import PullPing`), fake runner helper; `QACase.swift` copied into `Tests/PullPingScreenshotTests/` and `Tests/PullPingCoreTests/` | H0, H1 |
| B2 | S-01, S-02, S-04, S-05, U-01, U-02, U-03, G-05, C-04 | `Sources/PullPing/Store.swift`, `Sources/PullPing/MainView.swift` (seams); `Tests/PullPingScreenshotTests/StoreFocusQATests.swift`, `ButtonsQATests.swift` (new); G-05 into `LauncherQATests.swift` | H2, H3, H4 |
| B3 | R-01, R-02, R-03, R-04, R-05, C-01, C-03, U-04 | `Tests/PullPingCoreTests/FocusQATests.swift` (new; reuses `AutomationCLITests`/`LaunchPlannerTests` helpers where they are reachable, else its own temp store); U-04: extend `test_renderOpenFocusReview` with the ask/background rule editors, render into the evidence folder | none new (U-04 uses `RENDER_REVIEW`) |
| Outside batches | L-02, L-04, U-05 (`manual`) | steps in the bodies | run by a person on the owner's Mac, with the owner's OK |
| Later | S-10, S-11, S-12, S-13 | `Tests/PullPingScreenshotTests/StoreFocusQATests.swift` | H2, H3 |
| Connection (not built) | N-01, N-02, N-03, N-04, N-05, N-06, N-07, N-08 | `Tests/PullPingCoreTests/{Delivery,Live,LiveHook}Tests.swift` (exist, without scenario IDs), `Tests/e2e/` | temporary live folder |

Counts: 62 scenarios; priority: P0 43, P1 17, P2 2. Labels: CONTRACT 2, DECISION 3, DEFERRED 5, GUARD 52. Layers: agent 2, it 20, live 2, manual 5, unit 33.

**0.15.0 round.** The first round's rows above are history: its S-10 to S-13 are built, N-01 to N-06 move into B6 and the run outside batches, and there is no S-09 (the number was never used, so no row is missing). Headers of the IDs below are `DEFERRED` until their batch is built.

| Batch | IDs | Files | Harness |
|---|---|---|---|
| B4 upgrade and settings | V-01, V-02, V-03, V-04, V-05, V-06 | `Scripts/qa.sh` (CONFIG), `Tests/PullPingCoreTests/UpgradeQATests.swift` (new), `Fixtures/v0141-{settings,state}.json`, `Tests/PullPingScreenshotTests/StoreUpgradeQATests.swift` (V-02, new), `SettingsCatalogTests.swift` (clean-up only); fix if V-05 confirms: sort the lists in `SettingsFile.swift` | H5, H6, H7 |
| B5 automations | A-01, A-02, A-03, A-04, A-05, A-06, A-07, A-08, A-09, A-10, A-11, A-12 (the P0s first) | `Tests/PullPingCoreTests/AutomationsQATests.swift` (new), `Tests/PullPingScreenshotTests/StoreUpgradeQATests.swift` or a new Store file (A-05, A-06); code under test: `FirstReview.swift`, `AutomationMatcher.swift`, `CatchUp.swift`, `Store.swift` | none new |
| B6 live connection | N-01, N-02, N-03, N-04, N-09, N-10 | `DeliveryTests.swift` (N-01 on `testStateTable`, N-02 on `testAnOpenConversationIsNeverResumed`), `LiveTests.swift` (N-03 on `testAnIdIsDeliveredOnceAlsoToAnotherAgent`, extended to the steps of its body), `LiveHookTests.swift` (N-04), `StoreDeliveryTests.swift` (N-09, N-10): rename the named test to the scenario's name, do not copy it | H8 |
| B7 seams and look | N-11, N-12, N-13, N-14, K-01 | `Tests/PullPingCoreTests/ConnectionQATests.swift` (N-11, N-13, new), `StoreDeliveryTests.swift` (N-12); K-01 runs `LookRenderTests` as it is, no file of the new look is edited | none new |
| Outside batches | N-05, N-06 (`live`, `Tests/e2e/run.sh`: starts real Claude sessions, the lead decides), N-07, N-08 (`manual`) | — | run by the lead or the owner |

0.15.0 counts: 25 scenarios (19 new, N-01 to N-06 adopted). New: P0 15, P1 4; expected labels: XFAIL-C 2, XFAIL-S 4, DECISION 1, GUARD 12. Whole plan: see the headers. Built in B6: N-09 (GUARD), and N-01 to N-04 of the adopted six. B7: N-11, N-12, N-13 (GUARD).

## Not covered
- **C2 (pre-existing): `create-session` refused when PullPing launches from inside an agent session** ("Only your own devices can supply a raw launch plan…"; 4 run records 12-12..12-15). Cause suspected only: `LaunchPlanner.launchEnvironment` (`LaunchPlanner.swift:150-153`) keeps `GHOSTEX_*` / `ZMX_*`; removing them is an open owner decision. It matters more now because `session resume` may default to Keep (PD-3), but it needs a real Ghostex to reproduce. Next round: a PD on the allowlist plus a `unit` check of `launchEnvironment`.
- **S4: Keep on a not-running Ghostty, Terminal, iTerm2 or Ghostex may still bring the app forward** (Ghostty keep only drops `activate`, `LaunchPlanner.swift:233-235`). Field: Ghostty 2 runs, Terminal/iTerm2 0. Launch strings are covered by `testOpenWithoutShowingLaunchLines`.
- **Queued and waiting runs start as automatic** (`Store.swift:465,537` → `run(…, auto: true)` → `launch(focus: nil)`). Checked by code reading; driving them needs `Store.handle`, which shows panels.

**0.15.0 round**
- **0.15 C2: an automatic new session closed, or dying, within seconds counts as a done run** (1 field case). The launch's exit file is read only for deliveries. Same as 0.14.1; a user who closes the window must not get it reopened.
- **0.15 S2: a window closed in the first 20 s of a resume gives the "agent ended at once" notice** and counts a failed start. Wording only.
- **Downgrade to 0.14.1** resets the settings (its decode is strict about the new badge reason) and drops "applies to"; rules, links and accounts stay. Accepted, a line in the release notes; checked by hand with the 0.14.1 binary on copies, no test.
- **PullPing never installs the plugin by itself:** read from the code (the install is called only by the Settings button and `setup install`); no test.
- **No text promises a per-repository "Everything" level or watching all pull requests:** checked when the release notes and pages are written.
- **Catch-up after an account was disabled and enabled again:** covered only as "first seen without an event" (A-03) and "account disabled at the 30 minutes" (A-04); the poll that re-reads it is not driven.

