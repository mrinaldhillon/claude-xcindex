# Plan: offer the fork's work to upstream, without touching the fork

Written 2026-12-29, revised the same day after discussion. "Upstream" is
`drewalth/claude-xcindex`. "The fork" is `mrinaldhillon/claude-xcindex`,
branch `main`, release 3.0.1, in the clone at `~/Developer/claude-xcindex`.

## Rules agreed

1. **The fork is not touched.** It is stable and in use across projects. Its
   `main`, its tags, its releases and its clone stay exactly as they are. All
   work happens in a separate clone at `~/Developer/xcindex-upstream`. Reading
   the fork (`git show`, `git diff`) is the only use made of it. This file is
   the one exception: it was committed to the fork's `main` on 2026-12-29 at
   the owner's instruction, as a docs-only commit, so that a new session can
   find it. Changes to it are committed the same way and change nothing else.
2. **Only what is relevant to upstream is offered.** A slice goes upstream
   only if a test written against upstream's main fails without it on an
   ordinary Xcode project. It is cut down to what that test needs, and carries
   no cache without a measurement on that slice.
3. **Neither floor moves.** Upstream targets macOS 14 with a Swift tools 6.1
   manifest. Nothing offered raises either.
4. **The maintainer's drafts are named only where a pull request changes the
   same lines as a draft**, and never in an issue.
5. **One issue per defect**, described as a user of upstream's main sees it.
   No umbrella issue.
6. **The fork's current code is the reference, not its commits.** See the
   next section.
7. **Nothing is filed until it is seen on upstream's own build, in a plain
   setup, and checked against upstream's docs.** Some of the fork's fixes
   answered this Mac's configuration or a limit upstream documents. See
   "Before any issue is filed".

## A commit hash here is history, not the code to take

Each pull request below is defined by a defect shown on upstream's main and by
the fork's code as it stands today. The commit hashes say where a fix began,
so its reasons can be read; most of that code has been changed since. Checked
on 2026-12-29 against the fork's current tree:

- **Six fixes stand in the fork today as their commit left them** and move
  almost as they are: pull requests 2, 3, 4, 6, 16 and 18.
- **Six are small rewrites**, because the fork's version sits in a file
  upstream has in another shape, or is mixed with something else: 1, 5, 7, 9,
  10 and 14.
- **Nine must be taken out of code that later commits wove together with
  features this plan holds back** (local package stores, the other-platform
  note, uses read from source text, the December caches): 8, 11, 12, 13, 15,
  17, 19, 20 and 21. These are the real work. For each, the fork's current
  tests for that behaviour are the acceptance check, cut down the same way.
- **Two exist only in history.** The pinned release packages were added to a
  workflow file the fork later deleted (pull request 5). The subagent's tool
  grant was added to a subagent the fork later removed, while upstream still
  has that subagent (part of pull request 10).

## Upstream today

- The last code change on main is release v3.0.2 of 2026-07-16. No open
  issues. No outside pull request has ever been merged. Three stars.
- Six open pull requests, none reviewed. Four are the maintainer's own drafts
  of 2026-11-03, stacked on each other, all with green checks:
  [hooks read the stdin envelope](https://github.com/drewalth/claude-xcindex/pull/21),
  [pick the DerivedData folder this checkout owns](https://github.com/drewalth/claude-xcindex/pull/22),
  [warm the index at launch, faster doctor, fixture index on Swift 6.4](https://github.com/drewalth/claude-xcindex/pull/23),
  [Swift 6.4 tools with strict concurrency checking](https://github.com/drewalth/claude-xcindex/pull/25).
  The other two are a
  [Cursor plugin proof of concept](https://github.com/drewalth/claude-xcindex/pull/13)
  and a [Dependabot bump](https://github.com/drewalth/claude-xcindex/pull/17).
- A change lands as a squash-merge with a conventional-commit title; a push to
  main releases through semantic-release. Checks on a pull request: SwiftLint
  and SwiftFormat, hook tests, build and tests, two external fixtures.
- `plugin.json` says 1.1.0 while the tags are at v3.0.2.

## What was measured

- The fork passes its 199 Swift tests and its hook and release-script tests on
  this Mac (Xcode 27.3). Lint was not run: `swiftlint` is not installed.
- The tip of the maintainer's stack passes its 90 tests and hook tests here.
- The fork's sources and tests build with upstream's floor (macOS 14, tools
  6.1 manifest) and its sources build for Intel, with no errors. The tests
  were not run in that configuration, and no compiler older than Swift 6.4 is
  installed here, so compiling with an older one is unproven.
- Upstream's main is reported by the maintainer's third draft to fail 33 tests
  on Swift 6.4, until a ten-line fix to the test fixture builder. Not re-run.

## Summary

| Step | Pull requests | Issues | Which issues |
|---|---|---|---|
| 1. Independent small fixes, now | 6 | 2 | B, C. The bug report form, the input check, the pinned release packages and the ignore rules need none. |
| 2. Fixes overlapping the drafts, held | 5 | 2 | D, E, both filed as soon as they pass the checks below. The other three are small enough for a pull request alone. |
| 3. Index series | 7 | 5 | F, G (one issue for its two pull requests), H, I, J. The faster restart needs none. |
| 4. Rename series | 2 | 2 | K, L. |
| 5. One skill in place of four | 1 | 1 | M. |
| No pull request | 0 | 1 | N. |
| **Total** | **21** | **13** | |

The first wave the maintainer sees is at most 6 pull requests and 4 issues (B to E),
fewer if a check under "Before any issue is filed" fails.
If 21 is too many for one maintainer, the five held fixes can go as three
(7 with 8, and 9 with 10), making 19.

## Issues

Each is written as a user of upstream's main meets it, with the steps to see
it, and names no draft.

| | Issue | Closed by |
|---|---|---|
| B | The server crashes when it is sent SIGTERM or SIGINT. | 3 |
| C | `find_overrides` stops at direct overrides, and lists a class that only inherits an implementation. | 4 |
| D | The index's date is read from the store folder, which is set once when the store is created, so every file edited since is counted as stale. | 8 |
| E | A relative custom DerivedData location, or a folder without a hash in its name, is not found. | 11 |
| F | An edited file answers twice, once at its old lines; a moved file keeps answering; units Xcode writes later are not seen until a restart. | 12 |
| G | Staleness comes from a list of the session's edits: it misses edits made elsewhere and never clears when Xcode re-indexes. | 13, 14 |
| H | A Swift file outside every built target has no entry in the index, and no answer says that uses there are missing. | 15 |
| I | `find_references` merges every symbol of a name without saying so; `blast_radius` calls a path with no file "safe to edit". | 17 |
| J | A function asked for by its bare name, without labels, is not found. | 18 |
| K | `plan_rename` marks a range green where the old name is not written. | 19 |
| L | `plan_rename` leaves a property's labels at initializer calls, its `$name` and `_name`, and its coding key. Carries the question of swift-syntax as a dependency. | 20 |
| M | Proposal: one skill in place of four skills and the subagent. | 21 |
| N | `plugin.json` stays at 1.1.0 while releases move on, so installed copies do not update. | none |

Optional, left out of the count: the launcher downloads and runs a binary with
no checksum, upstream and fork alike.

There is no issue A any more: upstream's schema already declares `min: 1` for
both limits, so a value below 1 only arrives from a caller that ignores the
schema. Pull request 2 stays as an optional input check, with no issue.

## Before any issue is filed

Each issue passes these four checks, in the new clone, never with the fork's
build:

1. **Upstream's docs.** Read the README, `docs/` and the tool's own
   description. If the behaviour is documented, the issue is a request for an
   improvement and says so, quoting the doc.
2. **Upstream's build.** Reproduce with upstream's released binary and with a
   build of upstream's main, installed the way upstream's README says.
3. **A plain setup.** A small sample Xcode project, DerivedData in its default
   place, the default `PATH`, no private package layout. If the defect needs a
   particular setting, the issue names the setting; if it cannot be shown at
   all, it is dropped.
4. **A failing test** on upstream's main where one can be written. It becomes
   the pull request's acceptance check.

**This Mac is not a plain setup.** Xcode's DerivedData location is set to the
relative folder `DerivedData`, so every index store here sits inside its
project under an unhashed name, and there is none under
`~/Library/Developer/Xcode/DerivedData`. The fork's DerivedData work came from
this setting. Only `/usr/bin/stat` is on the `PATH` today, so the GNU `stat`
problem cannot be seen here now.

Where each stands after reading upstream's main and docs on 2026-12-29.
Nothing below has yet been run on upstream's build.

| | Kind | Seen in upstream's code or docs | Still to do |
|---|---|---|---|
| B | Defect, unverified | Upstream's `main.swift` has the `atexit` closure. | Run it. The crash may need the Swift 6.4 runtime the fork builds with; upstream releases with an older Xcode. |
| C | Defect | `findOverrides` reads one level (`Queries.swift:163`); the docs promise "all overriding implementations in subclasses". | Show the class that only inherits on a sample project. |
| D | Defect, premise unverified | `status` and the hook read the store folder's date (`Queries.swift:301`, `hooks/session-start.sh:116`). | That the folder's date stays still was seen only on this Mac's relative-location stores. Confirm on a store in the default place. |
| E | Defect in a named setup | The docs say a custom location is read "automatically, so no configuration is needed". | It is this Mac's setting. Reproduce, and name the setting (relative location) in the issue. |
| F | Defect, half verified | Upstream opens the index once and never looks for new units (`Queries.swift:24-29`; no poll anywhere). | "An edited file answers twice" needs a store holding two units for one file, such as a project built for two destinations. Show it on a sample project; the fork met it on a private project's store. |
| G | Improvement | The session edit list is upstream's documented design (`docs/how-it-works.md`, "Freshness"). | File as a proposal. Confirm in Claude Code's docs that a compaction starts a session, which empties the list. |
| H | Improvement | Upstream's docs say nothing of files outside built targets. | The fork met it with local package tests. Show it on a sample project with a target that was never built. |
| I | Defect | `find_references` takes no `usr`, though its description sends the caller to `find_symbol` first. "Safe to edit in isolation" is at `MCPServer.swift:510`. | Run `blast_radius` on a path with no file. |
| J | Improvement | Documented twice as a limit: "use the full form: `fetchUser(id:)`, not `fetchUser`" (`docs/tools-reference.md`, `docs/troubleshooting.md`). The tool's own example is the bare `fetchUser`. | File as a proposal, with the count of bare-name misses from real sessions. |
| K | Defect, unverified | Not re-read by hand; a review found green given without reading the source. | A failing test on upstream's test package. |
| L | Improvement | The docs say labels "cannot be verified" (`docs/tools-reference.md:300`). | File as a proposal. |
| M | Proposal | | |
| N | Defect, effect unverified | `plugin.json` is 1.1.0 at v3.0.2, and upstream's launcher never replaces a cached binary (`bin/run:18`). | Confirm in Claude Code's docs how the version decides an update. |

The pull requests with no issue need the same care. Pull request 7 (GNU
`stat`) and the symlink half of 9 answer particular setups and say so, or are
dropped if they cannot be reproduced.

## Pull requests

"As is" means the fork's current code moves with only the changes upstream's
file shape needs. "Rewrite" and "Extract" are explained in the section on
commits above.

### Step 1. Independent of the drafts, against upstream's main, now

| | Title | Issue | State in the fork today |
|---|---|---|---|
| 1 | `fix: the bug report form is not valid YAML` | none | Rewrite. The fork's line also renames `/xcindex-status` to `/xcindex:status`, which belongs to 10; take the quoting only. Began in fc9a835. |
| 2 | `fix: a limit below 1 stops the server` | none | As is: `max(1, …)` at `MCPServer.swift:321` and `:819`. Optional: upstream's schema already says `min: 1`, so this is an input check, not a defect a user meets. Began in 77c0532. |
| 3 | `fix: the server crashes on SIGTERM and SIGINT` | B | As is: `atexit(xcindexTerminateTrackedChildren)` at `main.swift:35`. Reproduce on upstream's main first. Began in 6c2a33f. |
| 4 | `fix: find_overrides follows every level` | C | As is: `findOverrides` and `findOverridden` in `Queries.swift` are unchanged since a4e8559. They call a helper over several index stores, which is one line over upstream's single database. Fix first: two overrides on one line lose one (`Queries.swift:890`). |
| 5 | `ci: pin the packages the release step installs` | none | History only. The fork deleted the workflow; its pins now sit in `scripts/release.sh:138` with a fourth package upstream does not use. Write it against upstream's workflow and its three packages, after checking the failure still occurs. Began in 798117a. |
| 6 | `chore: ignore build and tool state anywhere in the tree` | none | As is. Began in 6de4bfa. |

### Step 2. Overlapping the drafts: issues D and E once verified, pull requests held

Held for two to three weeks. Then: if the drafts merged, rebase and send with
no mention of them. If the maintainer answered step 1 but the drafts are idle,
send 7 to 10 against main with one sentence on the overlap; 11 keeps waiting,
since it rewrites the function the second draft rewrites.

| | Title | Issue | State in the fork today |
|---|---|---|---|
| 7 | `fix: hook and doctor call /usr/bin/stat` | none | Rewrite, for a particular setup (a GNU `stat` earlier on `PATH`), not reproducible on this Mac today. Two calls remain in the fork (`hooks/session-start.sh:199`, `bin/xcindex-doctor:352`); upstream's main has four plain `stat` calls, in other places. Began in 2d679f3. |
| 8 | `fix: the index's date is its newest write, not the store folder's` | D | Extract. Eight later commits changed these lines. Take `hooks/session-start.sh:165-176`, `bin/xcindex-doctor:344-369` and `Queries.swift:684-717`, without the wording about package stores. Began in f4b5a42 and 1e981e3. |
| 9 | `fix: doctor finds the project from a symlinked folder and names mismatched folders` | none | Rewrite: `bin/xcindex-doctor:225`, `:291`, `:307-317`. |
| 10 | `fix: notes, commands and the subagent name the tools as they are` | none | Rewrite, part history only. The hook notes and the commands are current. The subagent's grant is not: the fork removed the subagent, and upstream's still lists only `mcp__xcindex__*` names and lacks `status`, so under a plugin install it has no index tools. Write that part against upstream's file. Began in d368e00 and ca871e8. |
| 11 | `fix: DerivedData lookup with a relative custom location or an unhashed folder` | E | Extract. d368e00 is a 16-file commit that mixes this with the fork's identity. Take the current `DerivedData.swift`, its tests and the bash mirrors; decide whether the "session project" lines added by 0aba855 come along. |

### Step 3. The index series, stacked

| | Title | Issue | State in the fork today |
|---|---|---|---|
| 12 | `fix: answer only from current units, and see new units without a restart` | F | Extract. Package stores, the other-platform note and the caches were built into `IndexQuerier.refresh()` afterwards. Re-derive the one-store form: `UnitTable.selectedOutputFiles`, a refresh over one store, `UnitSelectionTests` and `CurrentUnitsTests`. Adds indexstore-db's `IndexStore` product; opening a querier becomes async, which touches every test. Began in 67469c7, 922e0c5, 37c9b98. |
| 13 | `feat: staleness per file from the index's unit dates` | G | Extract: `IndexQuerier.fileState` and `Dispatcher.staleNote`, without the wording about what re-indexes a file. Leaves the post-edit hook in place. Began in cff132f. |
| 14 | `feat!: remove the post-edit hook and its edit list` | G | Rewrite: a deletion against whatever upstream's hook is by then. The breaking one. |
| 15 | `feat: report the Swift files the index has no unit for` | H | Extract. Six later commits changed it. Take `Coverage.swift:12-85` and the folder walk from `ProjectFiles.swift`; leave out git, the package stores and the platform conditions. Began in 4128b61. |
| 16 | `perf: close the databases on shutdown so the next start reuses them` | none | As is: `shutdownAll` is unchanged since ddee882. Keep upstream's database folder name; the fork's hashed name is needed only with package stores. Add a test that restarts after a source file is deleted. |
| 17 | `fix: tell same-named symbols apart; never call an unread file safe to edit` | I | Extract: later commits added bare names, places read from source and corrected columns to the same functions. Adds `usr` to `find_references`. Began in d8c86be and 3c94fd2. |
| 18 | `fix: find a function by its bare name` | J | As is: unchanged since 77c0532, on top of 17. |

### Step 4. The rename series, stacked on step 3

| | Title | Issue | State in the fork today |
|---|---|---|---|
| 19 | `fix: a green range always holds the old name` | K | Extract. Five later commits changed `RenamePlanner.swift`. Take the source check, the new refusals and the corrected merge with sourcekit-lsp's answer; leave out uses read from source text. Began in cff132f and a4e8559. |
| 20 | `feat: plan_rename covers call labels, $name and coding keys` | L | Extract. First written with a hand-made reader (9018974), then moved to swift-syntax (f8cdbdf). Take the current `SwiftText.swift` without its word and condition readers, the two common stored names (Codable keys, `String` raw values), and a new design for the parser thread. |

### Step 5

| | Title | Issue | State in the fork today |
|---|---|---|---|
| 21 | `feat!: one skill in place of four skills and the subagent` | M | Extract: `skills/swift-symbols/SKILL.md` is 44 lines and describes behaviour held back here; trim it to what upstream has by then. Only if the maintainer wants it. Began in f194929. |

## Held back, not offered unless the maintainer asks

| What | Why |
|---|---|
| The note about code for another platform the index has not read (0aba855) | Arises only when a store keeps an older unit for a different platform. |
| Local packages' own index stores, and the wording about what re-indexes a file (02483f2, c5e69e6) | A real feature and the one used most on this side, but the largest source of complexity: several databases, unit selection across stores, a search of `.build` on every request. |
| Uses the index leaves out, read from source text (`UnindexedUses.swift`, `SwiftScopes.swift`), with the `RenamePatterns` test package | Reads every Swift file on each request; turns `plan_rename` into a partial rename engine. The test package's expected results encode it. |
| The long tail of stored-name rules (Core Data, `where Self: Codable`, text raw types other than `String`) | Rare cases. |
| Listing files with git; the December caches; the 64 MB parser thread; the test-only environment variables; `scripts/latency.py` and `scripts/xcindex-query.py` | They exist to make the rows above fast or testable. |

## Never offered: the fork's own choices

Owner name, marketplace name and URLs; the macOS 27.3 and Apple-silicon floor
with its checks in `bin/run` and the doctor; local CI and release and the
removal of the GitHub workflow; the fork's changelog and version numbers.

## What each offered slice must meet

- No compiler warning. Five exist in the fork today: an unneeded `try` at
  `UnitTable.swift:123` and four redundant `#require` in
  `RenamePlannerTests.swift`.
- No `@unchecked Sendable`, `nonisolated(unsafe)` or `@preconcurrency`. One in
  new source: `SwiftText.swift:27`, the parser thread (pull request 20). The
  others are in test helpers.
- No conditional compilation in the server. Where a test needs a newer
  compiler or SDK, the guard goes in the test: the two tests that build for
  `arm64-apple-ios27.3-simulator` by name should ask the installed SDK for its
  version.
- No private names: `KardiyaReviewTests.swift`, `mrinaldhillon/ios-kit#53` in
  four test headers, fork issue numbers in six Swift test files and two hook
  tests (upstream's same numbers mean other things), "the audited project" in
  `docs/how-it-works.md`.
- A bound on work per request: `indexStoreLibraryPath()` starts `xcrun` four
  times, twice per store opened; `v5/units` is hard-coded in two places.
- `ServerProcessTests` gets a time limit; it can block without one.

Not checked, worth a test before pull request 19: with a live sourcekit-lsp, a
rename of a whole override family may turn yellow, since the language server
is asked about one symbol. Known and only disclosed: names used at run time
(`@IBOutlet`, selectors in storyboards) get a green plan.

## Where the work lives

- **Locally**: a new clone of upstream at `~/Developer/xcindex-upstream`, not
  made yet. The fork is added as a second remote to read code from. Branches
  there: `up/<topic>`, one per pull request, one commit each, cut from
  upstream's main or from the branch before it in a series.
- **Testing on Xcode 27.3**: upstream's main needs the maintainer's ten-line
  fixture fix to run its tests here. It is applied on a local branch that is
  never pushed, and left out of every pull request.
- **On GitHub** (agreed 2026-12-29): the `up/…` branches are pushed to the
  existing fork repository, since GitHub refuses a second fork under the same
  account. Checked on that repository: installs follow `main`, releases read
  `main` and the fork's own tags, GitHub Actions is off, and there are no
  webhooks or rulesets, so other branches are read by nothing. `main` is not
  protected there, so the new clone gets a pre-push hook that refuses any push
  to that repository other than a branch named `up/…`, and refuses every tag.
  Each branch is deleted when its pull request closes.

## Starting the next session

This file is meant to be enough on its own: notes kept by an earlier session
may not be visible from another folder. Start the session in the fork's clone
to read this file, and do the work in the new clone.

1. **Make the clone.** `git clone https://github.com/drewalth/claude-xcindex.git
   ~/Developer/xcindex-upstream`. It holds upstream's tags only.
2. **Add the fork as a remote without its tags.** In the new clone:
   `git remote add fork https://github.com/mrinaldhillon/claude-xcindex.git`,
   then `git config remote.fork.tagOpt --no-tags`, then `git fetch fork`. The
   fork's code is then read as `fork/main`.
3. **Install the guard** as `.git/hooks/pre-push` in the new clone, executable.
   Test it before the first real push: a push of `main` or of a tag to `fork`
   must be refused, and a push of a scratch branch `up/hook-test` must pass
   (delete that branch afterwards). The hook has not been run yet.

   ```sh
   #!/bin/sh
   # Only branches named up/... may be pushed to the stable fork. No tags.
   url="$2"
   case "$url" in
     *mrinaldhillon/claude-xcindex*) ;;
     *) exit 0 ;;
   esac
   while read -r local_ref local_sha remote_ref remote_sha; do
     case "$remote_ref" in
       refs/heads/up/*) ;;
       *) echo "pre-push: refused $remote_ref; only refs/heads/up/* may go to $url" >&2
          exit 1 ;;
     esac
   done
   exit 0
   ```
4. **A local test base.** Upstream's main is reported to fail 33 tests on
   Swift 6.4. Confirm that first with `make test_ci`. If so, keep a local
   branch `local/test-base` holding the maintainer's ten-line fixture fix
   (commit 3a7d00a on upstream's branch `perf/index-warmup`), never pushed,
   and run each `up/…` branch's tests with that commit applied on top.
5. **A plain sample project.** A small Xcode app, outside both clones, with a
   base class and two levels of subclass, a protocol with a default
   implementation, two symbols of one name, a function with labels, and one
   target that is never built. Its index must sit in the default DerivedData
   place. Xcode's setting on this Mac is the relative folder `DerivedData`;
   do not change that setting without asking. Building the sample with
   `xcodebuild -derivedDataPath` pointed under
   `~/Library/Developer/Xcode/DerivedData` is one way round it; whether the
   plugin then finds the store by itself is part of what is being checked, so
   record how the store was made.
6. **Verify the first wave** in this order, by the four checks under "Before
   any issue is filed": issues C, D, B, E; then pull requests 1 to 6. Record
   each result in this file's table before anything is filed.
7. **Ask before each outward step.** Filing an issue, pushing a branch and
   opening a pull request each need the owner's word. Every `gh` command names
   its repository with `-R`.

## Later, and only if wanted

Move the fork's own line to a branch `mrinal/main` and let `main` mirror
upstream. It does not make pull requests cleaner, since they are compared with
upstream's main wherever the fork's `main` points, and it breaks today's
install unless done in order: create `mrinal/main` at today's `main`; point
`scripts/release.sh` and `.releaserc.json` at it and cut one release; make it
the default branch on GitHub; re-add the marketplace on each machine (its
clone tracks `origin/main` today); only then reset `main`.

## Hazards

- `gh` in the fork's clone defaults to upstream; three pull requests went
  there by mistake in August. In the new clone every `gh` command names its
  repository with `-R`.
- Tag names collide between the two repositories (v2.0.0 to v3.0.1 point at
  different commits, and upstream has v3.0.2). This is the fork's side only;
  a pull request carries no tags. The new clone fetches upstream's tags only.
- GitHub usually holds the checks on a first-time contributor's pull request
  until the maintainer approves the run. Not checked for this repository.
- Upstream has one maintainer, and its last activity was in November. Step 1
  is small on purpose; the pace of the rest follows the answers to it.
