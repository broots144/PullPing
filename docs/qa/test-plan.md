> Runner: Scripts/qa.sh fast|full. Plan IDs ↔ tests are checked strictly (a test ID not in the plan, or a
> plan ID with no test and not DEFERRED, fails the run).
> Release gate: qa.sh full green, every P0 GUARD passes, every open P0 XFAIL named in the release notes.

# PullPing: Open & Show / Open Without Showing QA test plan
- Baseline: branch `open-without-showing` (0.13.3 + Open & Show / Open Without Showing, unreleased). Evidence: forensics classes C1, C2, C3, S1–S5 of this QA run (run dir not committed), code read of `Sources/PullPingCore/{Automation,LaunchPlanner,AutomationCLI,HandlerMenu,AgentSetup}.swift`, `Sources/PullPing/{AgentLauncher,Store,NotificationPanel,MainView,SettingsViews,RunCLI,GuideContent}.swift`, `Tests/PullPingCoreTests/{OpenFocus,LaunchPlanner,AutomationCLI,Scenario,AgentSetup}Tests.swift`.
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
- Ghostex (outside dependency): `projects --json`, `create-session` (prints `{session:{globalRef}}`), `focus <ref>`, `focus --agent-session-id … --if-running --json`, `sessions --json` (rows: `agentSessionId`, `status` running|sleep|unknown, …), `send-message`.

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
- Resume with reuse on: Show asks `focus … --if-running --json`; Keep asks `sessions --json` (status-blind). Found → `send-message` only (note focused / running, a failed send is an error (F-4)). Not found → create-session.
- Automatic run: never reuses (`plan.focusRunning = nil`, `Store.swift:1321`).

**Invariants**
- I1: an automatic run whose resolved focus is Keep issues no `ghostex focus` and no reuse lookup.
- I2: a plain click Shows whatever the file says; only the eye button and the Open Without Showing items Keep.
- I3: a custom command target always plans Show and never offers a Keep surface.
- I4: a missing or unknown `focus` / `autoFocus` value never makes the file, its rules or its links unreadable.

## 2. Scenario catalogue
### 2.0 Already covered (do not duplicate)
| Existing test | Guards |
|---|---|
| `OpenFocusTests.testResolutionSessionThenRuleThenSetting` | `focus(for:)` order link > rule > `autoFocus` with a hand-set session id; another session's link ignored; relink keeps (line 6) |
| `OpenFocusTests.testSetLinkKeepsTheChoiceOnlyForTheSameSession` | `setLink` same id keeps, new choice wins, other id → nil, file level (line 5) |
| `OpenFocusTests.testFileRoundTripAndOlderFiles` | minimal old file → keep; unknown `autoFocus` → keep; round trip of all three fields (lines 2–4) |
| `OpenFocusTests.testSupportedLaunchers` | `OpenFocus.supported` false only for custom (line 1) |
| `OpenFocusTests.testGhostexReuseAndCreatedSessionFollowTheChoice` | `found` reads `focused` on Show and the list on Keep; `focusCreated` nil on Keep (line 8) |
| `LaunchPlannerTests.testOpenWithoutShowingLaunchLines` | `open -g` Terminal/iTerm2, Ghostty without `activate`, same Ghostex line, keep reuse = `sessions --json` + `send-message`, custom forced Show (line 7) |
| `AutomationCLITests.testFocusFlags` | `--focus show|keep|default` on rule add/edit, `rule show`, `automations focus [show]`, status suffix when show, `focus default` refused for the setting, `session set` keep/relink/default, `session show` (line 16) |
| `AutomationCLITests.testRunAndResumeFocusDefaults` | `run` follows rule focus and `--focus`; `session resume` link nil → keep (setting at its default), link show, `--focus keep`; the focus reaches the Ghostex check; dry run default Show with a Show link; dry-run text line (lines 10, 16) |
| `ScenarioTests.testMenuWithALinkedSession` / `testMenuWithoutASession` | `HandlerMenuModel` Open Without Showing section for linked / none / earlier, default target only, none for a custom default (line 13) |
| `AutomationCLITests` dry-run JSON keys (`:667-670`), `session show` focus default (`:829`), Show resume wording (`:1046-1048`, `:1374`) | output shapes (line 16) |
| `LaunchPlannerTests.testGhostexFocusAndReuse` (`:195-222`) | `globalRef` shapes, `focus <ref>`, `focus --if-running` answers incl. the 12.14 switch toast, argv-only shell |
| `AgentSetupTests` (`:9-10`) | `docs/agent-setup.md` equals `AgentSetup.guide` (line 17) |
| `ScreenshotRenderTests.test_renderOpenFocusReview` | renders Settings/rule editor/panels/menus to PNG only when `RENDER_REVIEW` is set; asserts nothing (used by U-04) |

Not covered by any test today: everything in `AgentLauncher` (line 9), `Store.run/launch` focus (line 10), the pop-up quiet twins (line 11), the eye button rule (line 12), the menus' dispatch (lines 13–14), Settings (line 15), the keep-reuse CLI wording (line 16).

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

#### L-01 | P0 | unit | GUARD | Open Without Showing looks for a running session only where reuse is on, and drafts only with a prompt
- Given: a Ghostex target with `reuseRunning = false`, and one with `reuseRunning = true`; a rule resuming session `sid-1`.
- When: `LaunchPlanner.plan(…, target:, prompt:, focus: .keep)` for (reuse off, prompt on), (reuse on, prompt off), (reuse on, prompt on, agent codex).
- Then: reuse off → `focusRunning == nil`, `reuseSessionID == nil`, `draftLine == nil`; reuse on, prompt off → `focusRunning == ["sessions","--json"]`, `draftLine == nil`; codex → `focusRunning == ["sessions","--json"]`, `reuseSessionID == "sid-1"`.
- Discriminates: `reuseRunning` on vs off and `prompt` on vs off: a plan that ignored either sets the wrong field.
- Evidence: `LaunchPlanner.swift:251-255`; line 7 (existing test covers only reuse on + prompt on).
- Status when built: GUARD.

#### L-02 | P1 | manual | CONTRACT | Ghostex create-session leaves the front app alone; ghostex focus brings the session forward
- Given: Ghostex 13.6 or later running behind another app (e.g. TextEdit frontmost); a scratch project.
- When: in Terminal: `ghostex create-session qa-probe --start --project-id <scratch id> --cwd /tmp --input 'echo hi'`; wait 3 s; then `ghostex focus <globalRef it printed>`.
- Then: after create-session the front app is unchanged and the new session is not on screen; after `focus` Ghostex shows that session.
- And: close the scratch session afterwards.
- Evidence: the change's premise (Ghostex starts sessions off-screen, never activates for CLI calls); forensics §2b: 0 activation events across ~131 launches, but the log records only "held" activations.
- Why manual: needs the real Ghostex and the real screen; run only with the owner's OK.

#### L-03 | P1 | manual | CONTRACT | Ghostex sessions --json reports agentSessionId and status for every session; send-message to a sleeping session is answered
- Given: Ghostex with at least one running and one sleeping agent session.
- When: `ghostex sessions --json | jq '.sessions[0] | keys, ([.sessions[].status] | unique)'` (read-only; print keys and status values, never titles); then, on a scratch sleeping session the owner picks, `ghostex send-message <agentSessionId> 'PullPing QA probe: reply ok'`.
- Then: rows carry `title, globalRef, zmxName, projectName, projectPath, projectId, status, agentName, agentSessionId`; `status` ∈ {running, sleep, unknown}; record whether the sleeping session wakes and answers the message (the fact PD-2 needs).
- Evidence: forensics live shape check (45 rows: running 22, sleep 21, unknown 2); the fake runner's `sessions --json` uses these keys (G-02, G-03).
- Why manual: real Ghostex state; the second step writes to a real session.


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

#### G-02 | P0 | it | GUARD | A Keep resume only looks and sends its line; a Show resume focuses then sends; no running session starts a new one
- Given: a resume plan for session `X` with reuse on and a prompt; fake `sessions --json` → one row (all 9 keys) with `agentSessionId = X`, `status = "running"`; fake `focus … --if-running --json` → `{"focused":true}`; `send-message` exit 0.
- When: `AgentLauncher` runs the plan with Keep, then with Show, then with Keep against `{"ok":true,"sessions":[]}`.
- Then: Keep → calls `ghostex sessions --json`, `ghostex send-message X "PullPing: … Read <prompt path> …"`, nothing else; note `" (sent to running session, not shown)"`.
- And: Show → `ghostex focus --agent-session-id X --agent claude --if-running --json`, then the same `send-message`; note `" (focused running session)"`.
- And: Keep with an empty list → `projects --json` and `create-session`, no `focus`, no `send-message`; note `" (not shown)"`.
- Discriminates: listed vs not listed, and Keep vs Show on the same Ghostex state.
- Evidence: `AgentLauncher.swift:41-45,98-110`; `GhostexSessions.found` (`LaunchPlanner.swift:84-87`); lines 8–9.

#### G-03 | P0 | unit | DECISION | A sleeping Ghostex session counts as PD-2 says for a Keep resume
- Given: `sessions --json` with one row for `X` (all 9 keys), `status = "sleep"`; a Keep plan with `reuseSessionID = X`.
- When: `GhostexSessions.found(json, plan:)` and `GhostexSessions.running(json, sessionID: X)`.
- Then: both true (PD-2 default A: listed = running, the session gets the `send-message`).
- And: the same row with `status = "running"` → true; no row for `X` → false (setup, outside any wrapper).
- Discriminates: the `status` value: option B (sleeping = not running) turns only the sleep fixture false.
- Evidence: forensics S1 (live: 21 of 45 sessions sleep; `running` ignores `status`, `LaunchPlanner.swift:78-81`); no field failure count (Keep did not exist in the field).
- PD: PD-2. Status when built: DECISION.

#### G-04 | P1 | it | GUARD | session resume's Ghostex check only looks on Keep and focuses only on Show
- Given: fake `sessions --json` lists `X`; fake `focus --agent-session-id X … --if-running --json` → `{"focused":false,"reason":"notRunning"}`.
- When: `AgentLauncher.focusRunning(sessionID: X, agent: .claude, focus:)` with Keep, then Show.
- Then: Keep → exactly one call `ghostex sessions --json`, returns true; Show → exactly one call `ghostex focus --agent-session-id X --agent claude --if-running --json`, returns false.
- Discriminates: the fake answers differ per command, so a Keep that asked `focus` (or a Show that read the list) returns the other value.
- Evidence: `AgentLauncher.swift:115-119`, called by `RunCLI.swift:12-13`; line 9.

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

#### G-07 | P1 | it | GUARD | A resume whose prompt line was not sent never claims it was sent
- Given: a Show resume (the fake's `focus --if-running` answers focused); `send-message` exits 1; `--json`.
- When: the `RunCLI` focused path composed through the real `AgentLauncher.draft` and `finishRun`.
- Then: exit 1; the JSON has `ok == false` and `detail` = the launcher's error; nothing says "sent it a line"; the run record is `ok == false`.
- Evidence: fix-plan F-4 (proposed G-NEW2); check A F-4 REAL.
- Status when built: GUARD (landed with F-4).

#### G-08 | P1 | it | GUARD | A failed send to a running Ghostex session is a failed run
- Given: FakeRunner lists the session in `sessions --json` (Keep) or answers `focus --if-running` focused (Show), and `send-message` exits non-zero.
- When: `AgentLauncher.run(_:runsDir:runner:)` (the launcher's body, fake runner) on a resume plan with a prompt; also a `send-message` that times out.
- Then: `error` is "Couldn't send the prompt to the running session in Ghostex (prompt not sent)", note empty; the last call is `send-message`; no `create-session`; only the prompt file is written.
- Discriminates: send-message exit 0 vs 1 — the old code returned `error == nil` with a "(prompt not sent)" note.
- Evidence: check A F-4 TEST TOO NARROW / M-2 (proposed G-NEW1); PD-2 UNSOUND unless a failed send counts as failure.
- Status when built: GUARD (landed with F-4).

#### G-09 | P1 | it | GUARD | A reuse check Ghostex does not answer starts no second session
- Given: FakeRunner answers the reuse check (`sessions --json` for Keep, `focus … --if-running` for Show) with a timeout, exit 1 and no output, or exit 1 and an error object; then `focus` with exit 3 and `"reason":"notRunning"`.
- When: `AgentLauncher.run(_:runsDir:runner:)` on a resume plan.
- Then: no answer → the check runs twice, no `create-session`, the error says Ghostex did not answer; exit 3 `notRunning` → `create-session` runs.
- Discriminates: exit 1 vs exit 3 — reading the status alone either starts a duplicate or blocks every resume of a closed session.
- Evidence: 0.14.0 QA round 1 follow-up; Ghostex `focus_smart_session_command` (exit 3 only for "no live owner").
- Status when built: GUARD (landed with the fix).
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

#### S-03 | P0 | it | GUARD | An automatic run never reuses a running session; a Keep click looks for it
- Given: a hook pinned to codex session `thread-1`, Ghostex target with `reuseRunning = true`, `autoFocus = .keep`.
- When: `store.run(hook, prID:, event: nil, auto: true)`, then `store.run(hook, prID:, event: nil, focus: .keep)`.
- Then: automatic → captured plan `focusRunning == nil`; Keep click → `focusRunning == ["sessions","--json"]`, `reuseSessionID == "thread-1"`.
- Discriminates: same hook and file, automatic vs clicked.
- Evidence: `Store.swift:1321`; Intent decision "auto runs never reuse a running Ghostex session"; line 10.
- Status when built: GUARD.

#### S-04 | P0 | it | GUARD | A pop-up offer gets a Keep twin unless it is Go to Session, a background run or a custom command
- Given: one pull request with five ask-mode offers: rule on a Ghostex target, rule on a Terminal target, a background rule, a rule on a custom-command target, and the Ghostex rule again as a live match (its session runs).
- When: the offer actions are built (H4 builder, no panel shown).
- Then: `quiet != nil` for the Ghostex and Terminal offers; `quiet == nil` for background, custom and live (title "Go to Session").
- And: calling the Ghostex offer's `quiet` → captured plan `focus == .keep`; its `run` → `.show`.
- Discriminates: each offer differs from the Ghostex one in one property.
- Evidence: `Store.swift:641-648`; lines 1 and 11.
- Status when built: GUARD.

#### S-05 | P0 | it | GUARD | Handle with Agent buttons get Keep twins only when the default target can open without showing
- Given: handler on, a linked pull request (no earlier-session search runs), targets `[ghostex, custom]`.
- When: the handler actions are built (H4), then targets reordered to `[custom, ghostex]` and built again.
- Then: first build → Resume Session and New Session both `quiet != nil`; calling Resume Session's `quiet` → captured plan `focus == .keep`, `focusRunning == ["sessions","--json"]`. Second build → every `quiet == nil`.
- Discriminates: target order only: a rule keyed on any target (not the first) gives a twin in the second build.
- Evidence: `Store.swift:1168-1172`; lines 1 and 11.
- Status when built: GUARD.


#### S-06 | P1 | it | GUARD | A run whose prompt could not reach its running session is recorded as failed and does not use up the run cap
- Given: Store whose launcher (H2 seam) is the real `AgentLauncher.run` on a fake runner that lists the linked session and fails `send-message`; a rule with maxRunsPerPR 1; a Keep click.
- When: the run starts, then a second Keep click more than 1 s later (a new event id).
- Then: both RunRecords have `ok == false`; the failure sink fired for each; the second run was not blocked by the cap (two `send-message` calls).
- Evidence: check A F-4 TEST TOO NARROW (proposed S-NEW1).
- Status when built: GUARD (landed with F-4; guards the Store side of G-08).

#### S-07 | P1 | unit | GUARD | A failed run on an event never stops that event's waiting run from starting
- Given: a waiting run for event e whose session has closed, and a failed RunRecord (ok=false) for e (a Go to Session click whose send failed).
- When: `AutomationMatcher.resume`, then `blocked` for e (manual).
- Then: the waiting run is in `start`; `blocked` returns nil; a failed `manual:<ts>` record still blocks the same id; an ok record for e still blocks.
- Discriminates: ok=false vs ok=true record for e — the wrong gate drops the waiting run on a failed record.
- Evidence: check B M-1 (P1), `AutomationMatcher.swift:61,135`.
- Status when built: GUARD (landed with F-6). Was: a failed record for the event blocked its waiting run forever; the gate now blocks only on an ok record or a `manual:` id.

#### S-08 | P1 | it | GUARD | An automatic run waits when Ghostex does not say whether its session runs
- Given: an auto rule on a Ghostex target that resumes the linked session; the Store's Ghostex check answers nil, true, then false.
- When: `Store.startAutomatic`.
- Then: nil and true → nothing starts, the run is in `waitingRuns` (nil is `unsure`, not `live`: no Go to Session); false → it starts, nothing waits.
- Discriminates: nil vs false — the old check read nil as "not running" and started a second copy.
- Evidence: 0.14.0 QA round 1 follow-up.
- Status when built: GUARD (landed with the fix).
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
- When: `finishRun` with note `+ GhostexSessions.runningNote` (prompt on), then prompt off, then with `+ GhostexSessions.notShownNote`.
- Then: "claude 1a2b3c4d… is open in Ghostex, not shown; sent it a line pointing at the prompt." / "… is open in Ghostex, not shown." / "Resumed claude 1a2b3c4d… on octo-org/widgets #12 in Ghostex (…)."; the run record detail ends with the note.
- Discriminates: `runningNote` vs `focusedNote` vs `notShownNote`: three different sentences (the Show one is already covered).
- Evidence: `AutomationCLI.swift:1112-1121`; forensics G3 (`is open in` has no test); line 16.
- Status when built: GUARD.

#### C-02 | P1 | it | GUARD | A resume whose line did not reach the session fails and does not claim it was sent
- Given: a Keep resume whose session the fake lists in `sessions --json`; `send-message` exits 1.
- When: the `RunCLI` focused path composed in `LauncherQATests`: `focusRunning`, `AgentLauncher.draft`, then `finishRun(error: launched.error)`.
- Then: status 1; neither stdout nor stderr says "sent it a line"; stderr says the prompt was not sent; the run record is `ok == false`.
- Discriminates: `send-message` exit 1 through the real `draft` (old code: exit 0 and "sent it a line"). The `Show` twin with `--json` is G-07; the success wording stays C-01.
- Evidence: `AgentLauncher.swift:109` appends `" (prompt not sent)"` with `error: nil`; `AutomationCLI.swift:1112-1117` picks the text by note and adds "sent it a line" whenever there is a prompt; forensics S2.
- Was: "… not shown; sent it a line pointing at the prompt." with exit 0; `draft` now returns an error for a failed send (F-4).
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
- Given: `docs/claude-skill/pullping/SKILL.md`.
- When: read.
- Then: it names `--focus show|keep` (rule/hook/session set) and `pullping automations focus`, says a resume opens without showing, and does not claim a link's choice wins over its rule's (only when a run resumes that session).
- Was: 0 focus hits in the file (F-1 added the "How it opens" bullet and the resume sentence).
- Evidence: check A F-1 TEST TOO NARROW (proposed C-NEW1).
- Status when built: GUARD (lands with F-1).
## 3. Harness
Smallest first. Every seam keeps production behaviour unchanged: the production call sites pass today's values.

- **H0 qa.sh environment.** `run_tests` exports `PULLPING_AUTOMATIONS=$QA_SANDBOX/automations.json` and `PULLPING_STATE=$QA_SANDBOX/state.json`, so anything that still derives a path from them lands in the sandbox. `SCRUB_RE` adds `PULLPING_DEMO`, `RENDER_REVIEW`, `CLAUDE_CODE_SESSION_ID`, `GHOSTEX_*`, `ZMX_*` (plus the gates `grep -rhoE 'environment\["[A-Z_]+"\]' Sources Tests` finds).
- **H1 AgentLauncher runner seam (B1).** Split `AgentLauncher.run(_:)`, `draft(_:environment:)`, `focusRunning(sessionID:agent:focus:)` and the private `ghostex(_:environment:)` so each has an internal form that takes `runsDir: URL` and `runner:` as required parameters (no defaults); the existing static entry points call them with `AgentLauncher.runsDir` and the real Process runner. The runner gets (arguments after `/bin/zsh`, cwd, environment, capture stdout?) and returns (exit status or nil for timeout/not started, stdout data, stderr text).
  - Fake runner (test helper): records each call's arguments; answers by the `ghostex` subcommand in the argv (`projects`, `sessions`, `focus`, `send-message`) or, for the launch line (`-lc <line>`), by whether the line starts with `ghostex create-session`; canned stdout + exit status per command; never spawns anything, so no real `ghostex`, login shell, Terminal, iTerm2 or Ghostty can run.
  - Its `sessions --json` rows carry the nine keys Ghostex prints (L-03): `title, globalRef, zmxName, projectName, projectPath, projectId, status, agentName, agentSessionId`, fake values only.
  - Each test passes `sandbox/runs` as `runsDir` and asserts nothing was written outside it.
  - Why not a fake `ghostex` on PATH: `zsh -lc` reads the login profile and can resolve the real `ghostex`; a launch line spawns a terminal; `removeOldRuns()` deletes in the real runs dir when `PULLPING_AUTOMATIONS` is unset.
- **H2 Store launcher + installed seam (B2).** Two internal `@ObservationIgnored` Store properties: `launcher: (LaunchPlan) async -> (error: String?, note: String)` (default `AgentLauncher.launch`) and `installed: (Launcher) -> Bool` (default `{ $0.isInstalled }`); `Store.launch` uses them (`Store.swift:1316,1329`). Tests capture the `LaunchPlan`, return a canned success, and wait (≤ 5 s) for the run record in the memory `AutomationStore`. The success path's `NotificationPanels.shared.setRun(.starting/.running)` and its later `dismissRun` open nothing without a panel on screen (`model(showing:)` is nil, `NotificationPanel.swift:162-165,329-351`).
- **H3 Store failure sink (B2).** `runFailed` (`Store.swift:1239-1244`) beeps and opens a note panel. Add an internal optional `failureSink: ((String, String) -> Void)?`; when set, `runFailed` calls it and returns. Every S/U test sets it and fails with `HARNESS:` if it fires unexpectedly.
- **H4 Quiet-twin builders (B2).** Move the offer button builder (`Store.swift:641-648`) into an internal `offerActions(pr:offers:live:) -> [PanelAction]` that `show` calls; make `handlerActions` internal; move the Run Automation menu's Keep filter (`MainView.swift:642`) into an internal Store method the view calls. None of them shows a panel.
- **Fixtures.** `Fixtures.sampleStore()` (memory, `persist: false`) plus `mutateAutomationFile`; `repoFolders.roots = []` (the default `~/Code` makes `Store.index` scan the real home); the handler, the rules and every link use agent codex (a Claude "New Session" would set a new Claude link, and the next resume's `file.resolved` reads the real `~/.claude/projects`, `Store.swift:1296-1311`); Run Automations on (`file.enabled`, else `Store.run` returns silently) and the handler on where used; each case on a fresh store or its own tracked pull request (a manual event id has 1 s resolution and `AutomationMatcher.blocked` refuses a second run on the same event or past `maxRunsPerPR`, `AutomationMatcher.swift:61-62`); working directories are sandbox folders; no `{repo_dir}` placeholders.
- Never drive `Store.handle`, `Store.show`, `NotificationPanels.shared.show` or `Store.runFailed` without H3: they open panels and play sounds on the real screen.

## 4. Product decisions
| PD | Question | Options | Recommended default (tests assert this) | Scenarios |
|----|----------|---------|------------------------------------------|-----------|
| PD-1 | How do automatic runs open when neither their session, rule nor hook chose? | A Open & Show (before this change) / B Open Without Showing (`autoFocus` default keep) | B: field data shows the change cures a real failure: 127 Ghostex launch records since 0.7.0 (131 in all), each a create-session that the code followed with `ghostex focus` (34 automatic runs on the busiest day, 12-16), 5 of 5 installed rules are auto + Ghostex (forensics C1). Caveat: no record measured the window coming forward; the evidence is the code plus the reported complaint. Common case: clicks still Show. | R-01 |
| PD-2 | A Keep resume finds its session listed but sleeping in Ghostex: what happens? | A send it the line only, as for a running one (branch) / B treat sleeping as not running: start it with create-session `--resume` / C wake it first, then send | A: no field data (Keep did not exist in the field; 21 of 45 live sessions sleep, failure count 0). Open question: does `send-message` wake a sleeping session (L-03)? If not, B or C. | G-03 |
| PD-3 | How does `pullping session resume` open when neither `--focus` nor the link chose? | A Open & Show (before this change) / B `link.focus ?? autoFocus`, i.e. Keep by default (branch) | B (lead decision): agents call `session resume` mostly from runs nobody clicked (the handler prompt's hand-off), the same chain PD-1's data covers (forensics C1: 127 launches, 5 of 5 rules auto + Ghostex); a click never goes through this command. Open question to the owner: A if an agent's hand-off should come to the front. | R-04 |

## 5. Batches
Each batch is one implementer run and one local commit; `qa.sh` is green after each (DEFERRED IDs flipped to their "Status when built" in that batch's commit).

| Batch | IDs | Files | Harness |
|---|---|---|---|
| B1 | G-01, G-02, G-04 | `Sources/PullPing/AgentLauncher.swift` (seam); `Tests/PullPingScreenshotTests/LauncherQATests.swift` (new, `@testable import PullPing`), fake runner helper; `QACase.swift` copied into `Tests/PullPingScreenshotTests/` and `Tests/PullPingCoreTests/` | H0, H1 |
| B2 | S-01, S-02, S-03, S-04, S-05, U-01, U-02, U-03, G-05, C-04 | `Sources/PullPing/Store.swift`, `Sources/PullPing/MainView.swift` (seams); `Tests/PullPingScreenshotTests/StoreFocusQATests.swift`, `ButtonsQATests.swift` (new); G-05 into `LauncherQATests.swift` | H2, H3, H4 |
| B3 | R-01, R-02, R-03, R-04, R-05, L-01, G-03, C-01, C-02, C-03, U-04 | `Tests/PullPingCoreTests/FocusQATests.swift` (C-02 moved to `Tests/PullPingScreenshotTests/LauncherQATests.swift` with F-4) (new; reuses `AutomationCLITests`/`LaunchPlannerTests` helpers where they are reachable, else its own temp store); U-04: extend `test_renderOpenFocusReview` with the ask/background rule editors, render into the evidence folder | none new (U-04 uses `RENDER_REVIEW`) |
| Outside batches | L-02, L-03, U-05 (`manual`) | steps in the bodies | run by a person on the owner's Mac, with the owner's OK |

Counts: 27 scenarios; P0 21, P1 5, P2 1. Status (as built): GUARD 18 (U-04 `agent`, U-05 `manual` among them), DECISION 3 (PD-1..3), XFAIL-S 3, XFAIL-C 1, CONTRACT 2 (`manual`). Layers: unit 13, it 10, agent 1, manual 3.

## Not covered
- **C2 (pre-existing): `create-session` refused when PullPing launches from inside an agent session** ("Only your own devices can supply a raw launch plan…"; 4 run records 12-12..12-15). Cause suspected only: `LaunchPlanner.launchEnvironment` (`LaunchPlanner.swift:150-153`) keeps `GHOSTEX_*` / `ZMX_*`; removing them is an open owner decision. It matters more now because `session resume` may default to Keep (PD-3), but it needs a real Ghostex to reproduce. Next round: a PD on the allowlist plus a `unit` check of `launchEnvironment`.
- **S3 (pre-existing): a failed or slow reuse check is read as "not running"** (`AgentLauncher.swift:43`), so a resume can start a second copy on an open transcript. Keep makes the check `sessions --json`. No field hit: automatic runs skip reuse.
- **S4: Keep on a not-running Ghostty, Terminal, iTerm2 or Ghostex may still bring the app forward** (Ghostty keep only drops `activate`, `LaunchPlanner.swift:233-235`). Field: Ghostty 2 runs, Terminal/iTerm2 0. Launch strings are covered by `testOpenWithoutShowingLaunchLines`.
- **Queued and waiting runs start as automatic** (`Store.swift:465,537` → `run(…, auto: true)` → `launch(focus: nil)`). Checked by code reading; driving them needs `Store.handle`, which shows panels.
- **Ghostex `focus --if-running` on a sleeping session** (the Show side of PD-2): unknown; L-03 records the Keep side only.
