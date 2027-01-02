# Contributing to Arkt

Arkt is built by a small team. This guide is the working agreement: how work is chosen, claimed, built, reviewed and
merged, so that two or more people can work in parallel without stepping on each other. The technical rules in the
plans (`docs/plans/*`, "Rules" sections) still apply; this file collects the ones every change needs and adds the
team workflow around them.

The workflow skills in `.claude/skills/` turn this guide into short step-by-step checklists. Where a rule is
spelled out in a skill, this guide links to it instead of repeating it.

Contents:

1. Roles and ownership
2. Issues and statuses
3. Claiming work and avoiding collisions
4. Branches and worktrees
5. Commits
6. Pull requests and review
7. Code rules
8. Engine work with more than one developer
9. Plans, results and decisions
10. Communication
11. Main, releases and tags
12. Repository settings to enable (maintainer)

## 1. Roles and ownership

- **Maintainer** (@krystianslowik): owns the roadmap (#30), decides product and scope questions, sets issue order,
  holds the release signing identity and does the steps the plans list under "Needs the user". Has the final word
  when two contributors disagree on a technical question that review did not settle.
- **Contributors**: pick up `status:ready` issues, write the code, tests and results, review each other's pull
  requests, and raise product questions instead of deciding them.

Product questions (behavior, Arc parity choices, naming, bundle ids, what ships) are decided by the maintainer and
recorded in the issue and the plan they affect (section 9). Technical choices inside an accepted plan are made by the
person doing the work and explained in the pull request.

### Areas and owners

Each area has one owner. The owner reviews pull requests that touch the area (see `.github/CODEOWNERS`) and keeps
the area's plan and results files current. Anyone may work in any area.

| Area | Labels | Paths | Owner |
|---|---|---|---|
| Shell | `area:shell` | `app/ArktShell/App`, `app/ArktShell/ShellKit` (ShellUI, Motion, CoreBridge, EngineAPI, FakeEngineKit), `app/ArktShell/project.yml` | @krystianslowik |
| Core | `area:core` | `app/ArktCore` (SidebarModel, Persistence) | @krystianslowik |
| Engine | `area:engine`, `area:compat` | `engine/` (overlay, patches, tools, branding) | @krystianslowik |
| Import and archive | `area:import`, `area:archive` | `app/ArktCore/Sources/ArcImport`, `app/ArktCore/Sources/Archive` and their tests | @krystianslowik |
| Design and brand | `area:design` | `design/` (brand kit, tokens, logos, social images) | @krystianslowik |
| Docs and plans | `type:chore` | `docs/`, `README.md`, `CONTRIBUTING.md`, `.github/` | @krystianslowik |

When the second developer joins, they add their GitHub handle as owner of the areas they take over, in this table
and in `.github/CODEOWNERS` (the commented placeholder lines there show where), in one small pull request.

## 2. Issues and statuses

Every piece of work is a GitHub issue. Backlog items found outside a plan become an issue right away
(`status:triage`); the Roadmap issue (#30) lists them by order. Use the issue templates: feature, bug or task. Small
docs or housekeeping changes (typos, templates, this file) may go straight to a pull request without an issue.

### Labels

| Kind | Labels | Meaning |
|---|---|---|
| Status | `status:*` (below) | Where the issue is. Exactly one per open issue. |
| Area | `area:shell`, `area:core`, `area:engine`, `area:import`, `area:archive`, `area:compat`, `area:design` | Which code it touches. One or more. |
| Type | `type:feature`, `type:bug`, `type:chore` | What kind of work. Exactly one. |
| Order | `order:1` ... `order:7` | Priority. Lower runs first (below). |

### Statuses

| Label | Meaning | Who sets it |
|---|---|---|
| `status:triage` | New, not yet checked against the definition of ready. | Whoever opens the issue (the templates add it). |
| `status:ready` | Meets the definition of ready, no open dependencies, nobody assigned. Free to claim. | Maintainer, or anyone when the last dependency closes. |
| `status:in-progress` | Assigned and being worked on, or a draft pull request is open. | The assignee, when they start. |
| `status:in-review` | A pull request for it is open and ready for review. | The pull request author. |
| `status:blocked` | Cannot move. A comment names the blocker: open issues (`#N`) or the exact external reason. | Whoever finds the blocker. |
| `status:needs-user` | The next step is the maintainer's: a decision, a manual check, or a "Needs the user" step from a plan. | Whoever reaches that step. |
| Done | Closed by its merged pull request. No status label needed. | The merge. |

Rules:

- **One status label at a time.** Swap labels in one edit:
  `gh issue edit <N> --add-label status:in-progress --remove-label status:ready`.
- **Precedence** when more than one seems to fit: `in-review` > `in-progress` > `blocked` > `needs-user` > `ready`.
  An issue that waits on open issues and also has a maintainer step after them is `status:blocked`; its blocker
  comment says that a maintainer step follows.
- **One assignee per issue.** The assignee is the one person responsible for moving it. Pairing is fine; one name
  still owns it. Every `status:in-progress` and `status:in-review` issue has an assignee.
- **Blocked needs a comment.** `status:blocked` without a comment naming the blocker is not allowed. Examples:
  "Blocked by #12 and #21." or "Blocked: the `out/Arkt` link needs a quiet machine." When the blocker clears,
  whoever notices moves the issue to `status:ready` (or back to `status:in-progress` if it is assigned).
- **Needs-user maps to the plans.** Steps under a plan's "Needs the user" heading are the only steps that need the
  maintainer. When an issue reaches one, set `status:needs-user` and list the exact steps in a comment.
  `status:needs-user` replaces the old `needs-user` label.
- The Roadmap issue (#30) carries no status label; it is the index.

### Order labels

`order:N` is the priority. Pick work from the lowest order that has `status:ready` issues. Within one order, follow
the "Depends on" lists in the issues and the lane tables in the plans. Only the maintainer changes an issue's order;
ask in the issue if you think it should move.

### Definition of ready

An issue is ready (`status:ready`) when it has:

- a Context section that says why,
- acceptance criteria as a checklist that someone else can verify,
- a Plan link (a file and task in `docs/plans/`, or a section of `docs/spec/`), or a short plan in the issue for small
  work,
- a "Depends on" list in which every issue is closed (or no dependencies),
- one `type:*`, at least one `area:*` and one `order:*` label,
- no open product question. If there is one, it goes to the maintainer first (`status:needs-user`).

### Definition of done

An issue is done when:

- every acceptance criterion is checked, or explicitly deferred in a comment that links a follow-up issue,
- tests were written first and pass, with counts reported in the pull request,
- the pull request was reviewed and approved (section 6),
- the results file and every doc the change affects are updated (section 9),
- the merged pull request said `Closes #N`, so the issue closed with the merge. If a maintainer step remains, the
  pull request says `Refs #N` instead, and the issue moves to `status:needs-user` with the steps listed.

## 3. Claiming work and avoiding collisions

To claim an issue:

1. Check that it is `status:ready` and has no assignee.
2. Assign yourself, swap the label and leave a one-line comment with your branch and first step:

   ```zsh
   gh issue edit <N> --add-assignee @me --add-label status:in-progress --remove-label status:ready
   gh issue comment <N> --body "Taking this. Branch feat/<N>-<slug>. Starting with <first step>."
   ```

3. Before writing code, check open pull requests for the files you need:

   ```zsh
   gh pr list --state open
   gh pr diff <PR> --name-only
   ```

   If another open pull request touches them, decide the merge order yourself, note it on your issue and on that
   pull request, and start (`.claude/skills/arkt-issue-loop/SKILL.md`, "Decide or ask").

Do not start on an issue someone else is assigned to. If an assignee has been silent for a few days, ask in the
issue; the maintainer can reassign.

### Repo hot files

These files are touched by most features and conflict often. Before changing one, leave a comment in your issue
("Touching `AppSession.swift`: adding the Archive window hook") so the other developer can rebase early or wait:

- `app/ArktShell/App/AppSession.swift`
- `app/ArktShell/ShellKit/Sources/ShellUI/Window/ShellWindowController.swift`
- `app/ArktShell/App/MainMenu.swift`
- `app/ArktCore/Package.swift`, `app/ArktShell/ShellKit/Package.swift`, `app/ArktShell/project.yml`
- `docs/plans/*-results.md`
- `engine/patches/chromium/.patches` (section 8)

Keep edits to these files small and in their own commits. Before you push a branch for the first time, merge the
latest `main` into it (`git fetch origin && git merge origin/main`); it has no reviewers yet, so you may also rebase
it then. Once a branch is pushed, merge `main` into it and never rebase or force-push. After a pull request is open,
update it from `main` only for the reasons in `.claude/skills/arkt-pr-review/SKILL.md`, "Keeping a branch current".

The engine plans also name "hot files" on the Chromium side (`browser_window_features.cc`, `tab_features.cc`). Those
are upstream files our patches avoid; their hunk count is tracked in the patch budget of the engine results file.

## 4. Branches and worktrees

- **One branch per issue**, named `<type>/<issue#>-<slug>`:
  - `feat/` new capability, `fix/` bug, `docs/` docs only, `engine/` Chromium overlay or patches, `chore/` build or
    housekeeping, `spike/` time-boxed experiment whose result is a written decision.
  - Examples: `feat/27-split-view`, `fix/25-command-bar-latency`, `engine/16-seam-fixes`.
  - A docs change without an issue (section 2) uses `docs/<slug>`, for example `docs/faster-review-merge`.
- Branch from the latest `origin/main`. Do not branch from another open feature branch unless both pull requests say
  they land in that order.
- **Worktrees.** Keep the main checkout on `main` and work on each issue in its own worktree in a sibling folder:

  ```zsh
  git -C <repo> fetch origin
  git -C <repo> worktree add ../arkt-wt/<N>-<slug> -b feat/<N>-<slug> origin/main
  ```

  Never touch another person's or another issue's worktree. Remove yours after the merge (section 6).
- **Public history only.** This repository is public. Never push a branch that holds private notes, local paths,
  personal data or commits from a private repository. If a branch picked up something like that, rebuild it from
  `origin/main` with only the clean commits before pushing.

## 5. Commits

- Plain, imperative, descriptive messages: "Add the Archive window", "Fix the late command bar show". Add a body when
  the why is not obvious. No trailers and no emojis.
- **Pathspec staging only.** Name the files: `git add <path> <path>`. Never `git add -A` or `git add .`; worktrees
  hold build leftovers and local tool directories. For engine work, name each file, not a directory. Check
  `git diff --cached --stat` before committing.
- **Author identity.** Commit with your GitHub noreply address so no personal email lands in public history:

  ```zsh
  git config user.name "<Your Name>"
  git config user.email "<id>+<handle>@users.noreply.github.com"
  ```

  The address is listed in GitHub settings under Emails; turn on "Keep my email addresses private" there too.
- Exported Chromium patches and `.patches` are committed together with the overlay change that needs them.

## 6. Pull requests and review

- **Small and single-purpose**: one issue per pull request, one pull request per issue. Split large work into issues
  first.
- **Draft pull requests for work in progress.** Open a draft early for visibility; the issue stays
  `status:in-progress`. Mark it ready for review when the template checklist is complete, then move the issue to
  `status:in-review`.
- **Ready for the first pass.** Before asking for review, the pull request carries everything on the
  first-pass-ready checklist (`.claude/skills/arkt-issue-loop/SKILL.md`, step 6): the deliberate break, baseline + N
  counts, 20 runs under load for GUI and timing tests, `main` merged in with the lints run, product decisions listed
  under "Needs the maintainer", overlap with open pull requests, and hot files announced.
- **Body.** Fill in the template (`.github/pull_request_template.md`): summary, `Closes #N` (or `Refs #N` when a
  maintainer step remains), plan and results links, changes, tests run with counts, deviations from the plan, manual
  checks needed, and screenshots or a screen recording for UI changes.
- **Review.** Once two developers are active (the second developer has write access), every pull request needs an
  approving review from someone other than the author; no self-merge. The maintainer may authorize a merge after an
  independent review in place of a GitHub approval. Until a second developer is active, the maintainer may merge
  their own pull requests after re-reading the diff.
- **Merge.** Maintainers merge, squash only, with the pull request title as the squash subject and the reviewed head
  commit pinned (`--match-head-commit`). When a branch needs updating first, when pull requests may merge back to
  back, and what to do when `main` is red: `.claude/skills/arkt-pr-review/SKILL.md`, "Keeping a branch current" and
  "Merge". After the merge the author cleans up their worktree and branch (`.claude/skills/arkt-issue-loop/SKILL.md`,
  step 7).

### Reviewer checklist

Review code in two passes. Docs-only and test-only pull requests get one light pass instead: accurate, consistent,
nothing weakened (`.claude/skills/arkt-pr-review/SKILL.md`, "Light review").

**Pass 1, spec.** Does the change do what the issue and the plan say?

- Every acceptance criterion is met, or deferred with a follow-up issue.
- Deviations from the plan are listed and justified; no product question was decided silently.
- Tests cover the new behavior; the reported counts match "baseline + N".
- Results file, README or plan updated where the change affects them.

**Pass 2, quality.**

- Layering: only the app target (`app/ArktShell/App/*.swift`) imports `Persistence`; nothing in
  `ShellKit/Sources` imports `Persistence` or `GRDB`; nothing in `ShellKit/Sources/ShellUI` imports `SidebarModel`,
  `Archive`, `ArcImport`, `Persistence` or `GRDB`. `IsolationTests/CoreIsolationTests` is the gate.
- Only `FakeEngineKit` imports WebKit; `IsolationTests/WebKitIsolationTests` is the gate.
- Concurrency: Swift 6 mode, no new warnings, no `@unchecked Sendable` and no `nonisolated(unsafe)` in production
  code; diagnostics fixed at the root.
- The main thread never waits on disk: database, file and Arc reads run in `@concurrent` functions or GRDB's queue;
  main-actor code only `await`s.
- Hot paths (sidebar, command bar, window chrome, toasts, Archive table) are AppKit + Core Animation with frames set
  directly; no SwiftUI lists and no Auto Layout there.
- Engine: upstream changes only as exported patches; no widely included upstream header edited; patch budget table
  updated.
- Banned content: no emojis; no real browsing data, Arc data, titles, URLs, credentials, signing identities, team
  ids, personal paths or email addresses in code, fixtures, logs, docs or commit messages.

Use "Request changes" for anything that must change and plain comments for suggestions. The author answers every
comment (a fix, or a reason not to) before merging.

### Two pull requests on the same hot file

1. The one approved first merges first. If neither is approved yet, the smaller one goes first. They merge one at a
   time, not back to back.
2. The other author merges the new `main` into their branch, resolves the conflict keeping both changes, reruns the
   full test set and posts the new counts in the pull request.
3. If the resolution changes behavior (not just text), the reviewer looks again before the merge.
4. In `docs/plans/*-results.md`, keep both sections; each change appends its own section and never rewrites another
   change's numbers.
5. For `.patches` and patch files, follow section 8.

## 7. Code rules

- **Shell: zsh.** Commands in docs and scripts are written for zsh.
- **No emojis** anywhere: sources, comments, logs, fixtures, commit messages, issues and pull requests.
- **No "Arc" in user-facing copy**: menus, toasts, alerts, empty states and accessibility labels say "browser
  data" instead; code identifiers, file paths, doc comments and logs may still name Arc as the data source.
- **Swift 6** language mode with complete concurrency checking, macOS 15 deployment target. No `@unchecked Sendable`
  or `nonisolated(unsafe)` in production code.
- **TDD.** Write the test first, run it and watch it fail (a compile error counts), implement, run it again. Pure
  logic goes into Swift Testing tests; anything that opens windows goes into `ShellKitGUITests`.
- **Hot paths** (sidebar, command bar, window chrome) are AppKit + Core Animation, not SwiftUI lists or Auto Layout.
- **Explicit state.** Behavior whose state spans several flags that must change together follows "Explicit state"
  in `.claude/skills/arkt-swift-ui-quality/SKILL.md`.
- **Upstream Chromium changes** live only as patch files in `engine/patches/chromium`; follow the workflow in
  `engine/README.md`.
- **Capacity.** While a Chromium build runs on the machine, Swift builds and tests run with `nice -n 20` and two
  jobs (`swift test -j 2`, `xcodebuild ... -jobs 2`), and at most two Swift builds run at once.
- **Processes.** Stop processes you started by their PID; never `pkill` or `killall`.

### Testing one fix

While you work, run only the tests of the code you change; run the full commands below once, before the pull request.
The filter is a regular expression over `<target>.<class>/<test>`:

```zsh
cd app/ArktShell/ShellKit
swift test --filter 'ShellUITests.SplitReflowTests'                 # one class
swift test --filter 'ToastMotionTests/.reduce motion fades only'    # one test
swift test --filter 'ShellKitGUITests.DialogLabelColorTests'        # one GUI class; opens windows
swift test --filter 'LintTests|IsolationTests'                      # the lints
cd ../../ArktCore
swift test --filter 'ArchiveTests.ArchiveSettingsTests'
```

- Read the count in the last line. A filter that matches nothing still exits 0, so "no failures" can mean "no tests".
  `swift test list` prints the names.
- Keep `.build` between runs. On a busy Mac with `-j 4`, the first ShellKit build took 2 minutes. After an edit inside
  one `ShellUI` function the whole command took 22 s, and with nothing to build 4 to 11 s. Adding, removing or
  renaming a declaration in `ShellUI` took over 2 minutes, because the files that depend on the module compile again.
- A UI test: `-only-testing` (below), or in CI with `ui_test_filter` (section 12).

### Before opening a pull request

```zsh
(cd app/ArktCore && swift test)
(cd app/ArktShell/ShellKit && swift test --skip ShellKitGUITests)
```

Run the GUI tests (`swift test --filter ShellKitGUITests`, logged-in GUI session) when you touch the shell UI, and
build the app (`xcodegen generate`, then `xcodebuild`, see `README.md`) when you touch `app/ArktShell/App` or
`project.yml`.

### Speed gates

One rule for every speed gate, frame time and main-thread CPU (#804, #842): a gate asserts when its class runs alone,
or when `ARKT_PACING_GATE=1` is set, and only when the 1-minute load is below the core count and the run is not niced
(for example under `nice -n 20`, see "Capacity" above). Otherwise it prints its numbers and passes, so a longer batch,
a busy machine and CI only report. `ARKT_PACING_GATE=1` lifts only the class-alone part.

CPU gates (`SpaceSwipeHitchTests`, `FolderMotionBudgetTests`, `CommandBarKeystrokeBudgetTests`, the `show()` budget in
`CommandBarTests`, the drop preview in `SidebarDragDropTests`, the page loading line in `PageLoadingPacingTests`) apply
it through `PacingEnvironment.checkCPUGate`, which prints a `<name>.cpu` line per budget with `asserted=yes`, or
`asserted=no` and the reason. Assertions that do not depend on speed always run.

Four gates in `SpaceSwipeHitchTests` keep the main thread busy between the measured passes, so macOS does not run them
on a slow core. They also print what the same takes without that, as `<name>.slowcore`, never asserted, and limit the
instructions of the passes (`<name>.instructions`). Those limits hold under any load, on a machine that counts them;
in a batch most of them are only printed.

`StartSpeedTests/testRealistic` limits the main thread's instructions from the loaded sidebar to the first frame
(`start.window.realistic.instructions`), in a debug build and only for the first window of a process: run the class
alone. Its `AtOnce` tests limit the pass that begins the first swipe or switch after that frame (`firstPassMillion`), in
any window of the process; a later window after other classes may take about a fifth more, which the limits allow for.

Frame-time gates (no frame over 8.6 ms at 120 Hz: Space pager, split divider and reflow, sidebar reveal, Peek) apply
this rule through `PacingEnvironment.checkFrameGate`. Every run measures and prints a `<name>.pacing` summary line per
interaction, with `asserted=yes` or `asserted=no`. The test is skipped as NOT-MEASURABLE on a screen below 120 Hz or at
a 1-minute load at or above the core count or in a niced run, and the hitch count is reported but not asserted when the
load read after measuring reaches the core count. Inside a longer GUI batch a gate only reports, because the tests
before it leave main-thread work in its frames; it asserts when its class runs alone or when `ARKT_PACING_GATE=1` is
set. `PageLoadingPacingTests` is the exception: it asserts main-thread CPU time and only reports its frame lengths, next
to those of a plain moving layer (#649, #1134).

Check all of them before each release, on a quiet 120 Hz machine on AC power, one class at a time. Batches and CI only
print, so a broken gate goes unnoticed without this:

```zsh
cd app/ArktShell/ShellKit
swift build --build-tests
for c in SpacePager SplitPacing SplitReflowPacing SidebarHide PeekMotionOnScreen PageLoadingPacing SpaceSwipeHitch \
  FolderMotionBudget CommandBarKeystrokeBudget CommandBar SidebarDragDrop ArktMarkMotion ParticleField \
  ThemeGrainRenderer StartSpeed; do
  ARKT_PACING_GATE=1 swift test --skip-build --filter "ShellKitGUITests.${c}Tests/" 2>&1 |
    grep -E "asserted=|error:|skipped|Executed [1-9]"
done
ARKT_FAVICON_GATE=1 swift test --skip-build --filter drawingDecodedFaviconsSkipsTheDecode
ARKT_HOST_DISPLAY_GATE=1 swift test -Xswiftc -O --filter theTopDomainCheckCostIsMeasured
```

The switch is needed for the Space switch with the banner, which is skipped without it. The last line builds everything
again, optimized. Read the lines with `asserted=no` too: a limit was not checked there. These always say it: the
`slowcore` lines, the web view's split divider (`split-divider-webkit`), the two frame lines of the page loading line
and the `.phase` lines of `StartSpeedTests`. Any other one means the machine was busy or the run was niced; run that
class again.

Usual `slowcore` values in ms: first visit to an empty Space 20 to 27, Space switch 6 to 8, with the banner 7 to 9,
first swipe into an imported Space 5 to 9. They change from run to run, so only a large rise means something.

`ARKT_PACING_GATE=1` over a batch of classes in one process is a diagnostic for the work earlier tests leave behind,
not a gate check. That work can still make a split view gate fail there (#671):

```zsh
ARKT_PACING_GATE=1 swift test --filter '(SpacePager|SplitPacing|SplitReflowPacing|SidebarHide|PeekMotionOnScreen)Tests'
```

Run the UI tests (XCUITest, scheme `ArktShellUITests`) when you touch `app/ArktShell/App`, `ShellUI` accessibility
identifiers or a flow they cover. CI runs them only nightly and by hand (section 12), so on a pull request your local
run is the check; report its counts in the pull request. They launch the Debug app into a throwaway data folder and defaults suite and drive
it with the real pointer and keyboard, so run them in a logged-in GUI session with the display awake and unlocked,
and keep your hands off the keyboard and mouse until they finish:

```zsh
cd app/ArktShell && xcodegen generate
ARTIFACTS="${ARTIFACTS:-$TMPDIR/arkt-ui}"; mkdir -p "$ARTIFACTS"
xcodebuild -project ArktShell.xcodeproj -scheme ArktShellUITests -derivedDataPath build \
  -resultBundlePath "$ARTIFACTS/ui-$(date +%s).xcresult" -collect-test-diagnostics never test
```

Result bundles are large. Set `ARTIFACTS` to your artifacts folder (one subfolder per issue); where that folder
goes, the free space to check, and when to delete the bundle are in `.claude/skills/arkt-local-app-safety/SKILL.md`,
section 2.

Add `-only-testing:ArktShellUITests/<Class>/<test>` for one test. To scale the harness wait timeouts (default 10 s),
set `TEST_RUNNER_ARKT_UITEST_TIMEOUT_SCALE=3` in the environment of `xcodebuild`; as a build setting argument it does
not reach the test runner.

Attachments: XCUITest keeps screenshots and attachments in testmanagerd's container,
`~/Library/Daemon Containers/<id>/Data/tmp/Attachments`, outside the repo and outside `build/`. The scheme's test plan
(`app/ArktShell/ArktShellUITests.xctestplan`) sets the system and user attachment lifetimes to `deleteOnSuccess`, and
the tests' own `XCTAttachment`s use `.deleteOnSuccess`, so a passing run leaves nothing there and only failures keep
their screenshots. Keep the lifetime when you add an attachment. If old runs left files behind, clear them with
`rm -rf ~/Library/Daemon\ Containers/*/Data/tmp/Attachments/*` (quit Xcode and `xcodebuild` first).

One-time setup on a developer Mac (admin password once each):

1. Developer mode for the tools: `DevToolsSecurity -enable` (your account must be in the `_developer` group).
2. Automation mode without a password prompt on every run:
   `automationmodetool enable-automationmode-without-authentication`.
3. If macOS asks on the first run to let the test runner, Terminal or Xcode control the computer, allow it in System
   Settings > Privacy & Security > Accessibility (and Automation if asked). If the prompt was dismissed, add your
   terminal app there and run again.
4. Signing stays ad hoc (`CODE_SIGN_IDENTITY: "-"` in `project.yml`); no Apple Development identity is needed. Do
   not pass `CODE_SIGNING_ALLOWED=NO` to the UI test run: the test runner needs the ad-hoc signature.

### Settings in tests

A test that needs user defaults takes `MemoryDefaults()` (`ShellKit/Tests/MemoryDefaults`), never
`UserDefaults(suiteName:)`: a suite leaves a file in `~/Library/Preferences` that `removePersistentDomain` does not
delete. For a relaunch, hand the same object to the second store. `TestDefaultsLintTests` is the gate.

### Privacy

Test fixtures are synthetic. Never commit real browsing data, Arc data, titles, URLs, credentials or signing
identities. Never open, copy or grep real Arc data; tests use the synthetic fixtures under
`app/ArktCore/Tests/ArcImportTests/Fixtures/`. Logs print counts and enum case names, never titles, URLs or paths of
user data.

## 8. Engine work with more than one developer

The workflow in `engine/README.md` and the Rules section of the current engine plan apply in full. On top of that:

- **Own checkout, own outputs.** Each developer has their own `$CHROMIUM_ROOT` (depot_tools, `chromium/src` at the
  pinned tag) and their own `out/Spike` and `out/Arkt` directories. Checkouts and output directories are never
  shared between people.
- **Own overlay link.** `$CR/arkt` points at the `engine/arkt` of your own engine worktree. Before every build,
  `readlink $CR/arkt` must print that path; a wrong link means a stale build.
- **Patch author identity.** Commits on the Chromium branch `arkt` use one shared identity, so Export writes the
  same `From:` line for everyone. Set it once per checkout:

  ```zsh
  git -C $CR config user.name "Arkt contributors"
  git -C $CR config user.email "noreply@arkt.invalid"
  ```

  If an Export changes only the `From:` line of a patch you did not touch, restore that file before committing.
- **Patch numbers are claimed in the pull request.** A pull request that adds a patch states its number in the
  description ("adds patch 0004"). The number is reserved while that pull request is open; check open engine pull
  requests before choosing one.
- **Renumbering on conflict.** If another patch lands first with your number: merge `origin/main` into your branch, run
  Apply onto a fresh `arkt` branch (it now includes the merged patch), cherry-pick your commit on top, run Export
  (`format-patch` numbers by commit order), commit the renamed patch files and `.patches` together, update the patch
  budget table in the results file and the number in the pull request description.
- **One `.patches` change at a time.** Only one person changes the set or order of patches in `.patches` at a time.
  Announce it in the issue ("Exporting patches now"), export, commit, push, and say when you are done; then the other
  developer may export. Two pull requests that both add patches land one after the other, with a merge of `main` and a
  re-export in between.
- **Launch flags.** Every test launch passes `--user-data-dir` (a throwaway profile) and `--use-mock-keychain`, as
  `engine/README.md` requires. Only the maintainer launches without the mock keychain, for the release check.
- **Signing identities are personal.** Each developer signs local test bundles with their own Apple Development
  identity. Identity names, team ids, provisioning profiles and certificate hashes are never committed;
  `engine/arkt/branding/BRANDING` keeps `MAC_TEAM_ID` empty. The release signing identity belongs to the maintainer.
- **Disk and memory.** Each machine follows the disk, swap and quiet-machine rules in `engine/README.md` ("Release
  build (out/Arkt)"). A build stopped for space is recorded in the results file, never fixed by deleting files.

## 9. Plans, results and decisions

- **Plans** live in `docs/plans/<date>-<name>.md`: Rules, tasks with steps and checks, time-boxes, and an "Open
  questions (product decisions)" section. A plan is written before a multi-issue track starts and is reviewed like
  code.
- **Results** live in `docs/plans/<date>-<name>-results.md`, one section per task: what was done, the commands and
  numbers (test counts, timings, sizes), and what remains. Append your own section; do not rewrite another task's
  numbers.
- **Deviations.** When you do something different from the plan, record it in the results section (what changed and
  why), in the "Deviations from the plan" part of the pull request, and in the plan itself when later tasks depend
  on it. Never silently follow a different plan.
- **Decisions.** Product decisions are made by the maintainer in the issue (or a decision issue, section 10) and
  then copied into the plan's "Decisions" or "Open questions (product decisions)" section with the issue link, so the
  plan stays the one place to read them.
- **What stays out.** Notes that cannot be public (machine-specific details, private research, third-party material
  that cannot be redistributed, anything with user data) stay out of this repository. Put the public conclusion in
  the plan or results file instead.

## 10. Communication

- **Issues are the source of truth.** Decisions, blockers, hand-offs and status changes go into issue comments. If
  something was agreed elsewhere, summarize it in the issue.
- **Weekly roadmap update.** Once a week the maintainer updates the Roadmap issue (#30): what closed, what is in
  progress and by whom, what is blocked and on what, and what comes next by order.
- **Product questions.** For a question inside one issue, ask in a comment and set `status:needs-user`. For a
  question that affects several issues, open a task issue titled "Decision: <question>" with the options and their
  costs, label it `status:needs-user`, and link it from the affected issues. The maintainer answers there, and the
  answer is copied into the plan (section 9).
- **Heads-up comments** before touching a repo hot file or exporting patches (sections 3 and 8).

## 11. Main, releases and tags

- `main` is always green and buildable: both Swift packages' tests pass and the app builds against the FakeEngine.
  `main`'s own CI run is the last check after merges. When it goes red, no more pull requests merge until it is
  green again; revert the change that broke it, or fix it in a new pull request.
- Everything reaches `main` through a squash-merged pull request; no direct pushes.
- No release branches and no tags yet. Versioned tags start with the first build meant for users; this section will
  describe them then.

## 12. Repository settings to enable (maintainer)

Recommendations only; repository settings are changed by the maintainer.

- **Branch protection on `main`:** require a pull request before merging, 1 approving review, dismiss stale approvals
  on new commits, require review from code owners (this is what enforces `.github/CODEOWNERS`), require linear
  history, block force pushes and deletions, and require the status check **`Swift tests`** (CI, below).
- **Merge options:** allow squash merging only; turn on "Automatically delete head branches".
- **Projects board:** a GitHub Projects board for the repository with a Status field whose values mirror the labels
  (Triage, Ready, In progress, In review, Blocked, Needs user, Done), plus Order and Area fields. The labels stay the
  source of truth until the board is automated.
- **CI:** `.github/workflows/swift-tests.yml` runs on every pull request, on pushes to `main`, nightly on `main` and
  by hand, on GitHub-hosted `macos-26` runners with a pinned Xcode. Hosted macOS runners are capped at 5 at once for
  the repository, so a run starts only the macOS jobs the change needs. Those few runners serve every pull request
  and `main`, so do not start runs that are not needed: no update from `main` without a reason, no reruns of real
  failures, and fixes batched into one push. Reruns are for infra failures only
  (`.claude/skills/arkt-pr-review/SKILL.md`, "CI").

  | Job | Runner | Runs when the change touches |
  |---|---|---|
  | "Changes" | Ubuntu | always (works out the areas below) |
  | "Isolation greps and lint" | Ubuntu | always |
  | "ArktCore tests" | macOS | core, ci |
  | "ShellKit tests" | macOS | shell, core, app, engine, design, ci |
  | "App build (Debug)" | macOS | app, shell, core, ci |
  | "ShellKit GUI tests (informative)" | macOS | shell, app, ci (pull requests only) |
  | "UI tests (informative)" | macOS | never on a change: nightly and by hand |
  | "Prune build caches" | Ubuntu | never on a pull request: runs on `main` only |

  Areas: core is `app/ArktCore`; shell is `app/ArktShell/ShellKit`; app is the rest of `app/ArktShell` (`App`,
  `project.yml`, `Engine.xcconfig`, `UITests`); engine is `engine/`; design is `design/`; ci is `.github/`. ShellKit
  depends on ArktCore, its isolation tests read every Swift file under `app/ArktShell` and the engine header, and its
  brand tests read `design/brand/tokens`, which is why so many areas run it. Anything else (`docs/`, `README.md`,
  this file, `scripts/`) is docs only and starts no macOS job. A pull request is compared with its base (only its own
  changes count); a push to `main` with the commit before it, and a push to `main` runs the required jobs only.
  Nightly and manual runs run every job, except a manual run with `ui_test_filter` (below).

  **Engine variant.** `.github/workflows/engine-swift-check.yml` compiles the Engine and Distribution configurations
  against a stub engine app, without Chromium. It is not required. It runs weekly on `main`, on pull requests that
  change the app target, the engine packages or the build settings, and by hand:
  `gh workflow run engine-swift-check.yml --ref <branch>`. Run it on the commit to release. What it does not prove is
  at the top of the file.

  **Build caches.** "ArktCore tests" and "ShellKit tests" restore the newest SwiftPM build of `main` and compile only
  what changed and what depends on it; the driver compares files by content, not by time. A change to a
  `Package.swift` or `Package.resolved` builds from nothing. Only `main` saves caches, and it keeps two of each. The
  nightly run builds from nothing, but it does not replace a cache that has the same key. If you suspect a stale
  build, delete all caches of that package (`gh cache list --key shellkit-build`, `gh cache delete <id>`) and rerun;
  the next run on `main` that builds the package saves a new one.

  "Isolation greps and lint" holds the import layering rules of section 6 as a source grep, the UI test source lint
  (no sleeps, no network) and the parity report script tests. "ArktCore tests" runs `swift test` in `app/ArktCore`,
  "ShellKit tests" runs `swift test --skip ShellKitGUITests`, and "App build (Debug)" runs `xcodegen generate`, then a
  Debug `xcodebuild` without signing. The gate job **`Swift tests`** always runs; it passes when "Changes" and the
  isolation job passed and every other required job passed or was skipped, and fails on any failed or cancelled job.
  It is the one check to require on `main`. A newer push to the same pull request, or to `main`, cancels the run it
  supersedes; a cancelled `main` run leaves its areas to the next push that touches them and to the nightly run.

  "ShellKit GUI tests (informative)" runs the GUI suite on the runner's virtual display and may fail without
  blocking; its frame-timing gates (command bar latency and the frame-time gates of section 7) and the two tests
  that catch a Space settle mid-flight skip themselves as NOT-MEASURABLE on a screen below 120 Hz or a load at or
  above the core count (the rule of the app's SmokeRunner), which shared runners always meet, and assert on a
  developer machine (a frame-time gate only when run alone or with `ARKT_PACING_GATE=1`, section 7, "Speed gates").
  GUI tests and timing gates stay a local check (section 7).

  "UI tests (informative)" builds the Debug app and runs the XCUITest scheme `ArktShellUITests` with wait timeouts
  scaled by 3. It takes about 20 minutes of a macOS runner, so it runs nightly on `main` (02:23 UTC) and by hand, not
  on pull requests; run it locally when your change needs it (section 7). To run it in CI for a branch, start the
  workflow by hand, which runs every job:

  ```zsh
  gh workflow run swift-tests.yml --ref <branch>
  gh run list --workflow swift-tests.yml --event workflow_dispatch --limit 1
  ```

  For one UI test class, add `-f ui_test_filter=ArktShellUITests/<Class>`. That run starts the UI test job alone, and
  it does not report the **`Swift tests`** check, so it says nothing about whether a pull request may merge. It does not
  cancel a full manual run on the same branch either.

  It is not part of the gate and may fail without blocking. When it fails it uploads the result bundle
  (`ui-tests-xcresult`, kept 7 days) with the failing test's window screenshot, accessibility tree and sandbox file
  listing. It is promoted to a required check only after 10 consecutive green nightly runs on `main` and a local
  20-iteration run without a failure (`-test-iterations 20 -run-tests-until-failure`). Chromium is not built in CI
  (hours of build time and over 100 GB of disk); engine changes are verified locally and reported in the pull
  request.
