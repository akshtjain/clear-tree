# Clear Tree Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A small native Mac app (and CLI) that finds the git worktrees coding agents leave behind, explains for each one whether deleting it could lose work, and deletes the safe ones in a few clicks.

**Architecture:** One Swift package. `ClearTreeCore` holds every rule (discovery, git facts, verdicts, removal, caches) and has no UI; it shells out to the real `git`, `gh` and `lsof`. The SwiftUI app `ClearTree` and the CLI `cleartree` are thin layers over it. The verdict is a pure function from collected facts, so the rules are tested without touching disk.

**Tech Stack:** Swift 6, SwiftUI + Observation (macOS 14+), Swift Testing, Swift Package Manager, no third-party dependencies. Shell scripts for bundling, GitHub Actions for CI and releases.

**Spec:** `docs/superpowers/specs/2026-12-01-clear-tree-design.md`

## Global Constraints

- macOS 14 (Sonoma) or later; universal binary (arm64 + x86_64) for releases.
- No third-party Swift dependencies. No network calls except `git fetch` and `gh` when the user asks, and the once-a-day GitHub Releases check (can be turned off).
- No telemetry. Not sandboxed.
- Builds, runs and tests with Command Line Tools alone (`swift build`, `swift test`); tests use Swift Testing (`import Testing`), never XCTest.
- Bundle identifier `io.github.akshtjain.cleartree`; app name "Clear Tree"; CLI name `cleartree`; MIT licence; repository `akshtjain/clear-tree`.
- Thresholds: "recent" = activity within **48 hours**; "remote state stale" = last fetch older than **7 days**.
- Never read a worktree's `index` mtime as activity (spec gotcha 1).
- Delete worktrees with `git worktree remove`, never `rm`; `git worktree prune` only for entries whose folder is already gone; orphan folders go to the Trash.
- Hard blocks with no override anywhere (`--force` included): the main worktree; a worktree containing a running process's current directory.
- Rescue folder: `~/ClearTree Rescue/<repo name>/<worktree folder name>/`.
- Copy is plain and calm: no exclamation marks, say what is lost and what is kept.

## Review Focus

1. **Paths with spaces and unicode** (real example: `~/dev/local editor`). Expect every git call, `lsof` parse and rescue copy to work. Pinned in Task 2 (`gitHandlesPathWithSpaces`) and Task 9 (`rescueCopiesFilesWithSpaces`).
2. **Repository with no remote at all.** Expect Review ("no remote"), never Safe, and no crash finding a default branch. Pinned in Task 4 (`noRemoteIsReview`) and Task 3 (`defaultBranchWithoutRemoteFallsBackToMain`).
3. **Worktree folder already gone** (git still lists it, "prunable"). Expect it reported as an orphan entry that "Clean up" prunes, not a scan failure. Pinned in Task 6 (`prunableEntryBecomesOrphan`).
4. **`git` or `gh` missing or failing.** Expect: no `git` → one clear error screen; no `gh` → merged-PR rule silently skipped (merge "not confirmed" → Review). Pinned in Task 5 (`ghMissingReturnsNil`) and Task 2 (`shellReportsMissingExecutable`).
5. **Scan of many repositories / huge folders.** Expect the list to appear before sizes, and one slow repo not to block the rest. Pinned in Task 7 (`scanReturnsBeforeSizes`).

---

## File Structure

```
Package.swift
Sources/ClearTreeCore/
  Shell.swift            run a process, capture output
  Git.swift              typed git queries for one repo/worktree
  Models.swift           Agent, Repo, Worktree, Orphan, WorktreeFacts, Verdict, Reason, Assessment
  AgentLocations.swift   where each agent keeps worktrees; path → Agent
  PreciousFiles.swift    which ignored files count as irreplaceable
  PullRequests.swift     merged-PR head lookup through `gh`
  RunningProcesses.swift process cwds via `lsof`
  VerdictEngine.swift    facts → Assessment (pure)
  Discovery.swift        find repos, worktrees and orphans
  FactCollector.swift    gather WorktreeFacts for one worktree
  Scanner.swift          orchestrates discovery + facts + verdicts; streams sizes
  Sizer.swift            allocated size of a folder
  DiskSpace.swift        free bytes on the home volume
  Remover.swift          guarded deletion, rescue, prune, optional branch delete
  Caches.swift           cache catalogue, sizes, clear, lock holders
  UpdateCheck.swift      compare with latest GitHub release
Sources/cleartree/main.swift              CLI
Sources/ClearTree/                        SwiftUI app
  ClearTreeApp.swift  AppModel.swift  SidebarView.swift  WorktreeListView.swift
  WorktreeDetailView.swift  CachesView.swift  DeleteSheet.swift  StatusBar.swift
Tests/ClearTreeCoreTests/
  Support/TestRepo.swift   builds temp repos with a bare "origin"
  <one test file per Core file>
Resources/Info.plist  Resources/AppIcon.icns
scripts/build-app.sh  scripts/make-dmg.sh  scripts/make-icon.swift
.github/workflows/ci.yml  .github/workflows/release.yml
README.md  LICENSE
```

---

### Task 0: Repair the local toolchain (owner action, before Task 1)

On the owner's Mac, `swift build` fails even for an empty package: `libPackageDescription.dylib` (29 Apr) doesn't match `PackageDescription.swiftmodule` (19 May) in `/Library/Developer/CommandLineTools`. `swiftc` itself works.

- [ ] **Step 1:** Owner runs `sudo rm -rf /Library/Developer/CommandLineTools` then `xcode-select --install` (or installs Xcode and runs `sudo xcode-select -s /Applications/Xcode.app`).
- [ ] **Step 2:** Verify with a scratch package: `swift package init --type library && swift test` → `Test run with 1 test passed`.

---

### Task 1: Package skeleton, licence, CI

**Files:**
- Create: `Package.swift`, `Sources/ClearTreeCore/Models.swift`, `Sources/cleartree/main.swift`, `Sources/ClearTree/ClearTreeApp.swift`, `Tests/ClearTreeCoreTests/ModelsTests.swift`, `LICENSE` (MIT, "Aksht Jain"), `.gitignore` (`.build/`, `dist/`, `.DS_Store`), `.github/workflows/ci.yml`

**Interfaces:**
- Produces (Models.swift, all `public`, `Sendable`, `Hashable`, `Codable`):
  - `enum Agent: String { case claudeCode, cursor, codex, other }` with `var displayName: String` ("Claude Code", "Cursor", "Codex", "Other").
  - `enum Verdict: String, Comparable { case safe, review, keep }` (order safe < review < keep).
  - `enum Reason` cases: `uncommittedChanges(count: Int)`, `unpreservedCommits(count: Int)`, `runningProcess(name: String, pid: Int32)`, `locked`, `mainWorktree`, `untrackedFiles(count: Int)`, `preciousIgnoredFiles(count: Int)`, `pushedNotMerged`, `mergeNotConfirmed`, `recentActivity(Date)`, `staleRemote(lastFetch: Date?)`, `noRemote`, `mergedIntoDefault(branch: String)`, `mergedPullRequest`, `onRemoteBranch(String)`; `var isHardBlock: Bool` (true only for `runningProcess`, `mainWorktree`); `var text: String` (one plain sentence, e.g. `uncommittedChanges(2)` → "2 changed files not committed").
  - `struct Repo { url: URL; name: String }` (name = last path component of the main worktree).
  - `struct Worktree { path: URL; repo: Repo; branch: String?; head: String; isMain: Bool; isLocked: Bool; isPrunable: Bool; agent: Agent }`
  - `struct Assessment { verdict: Verdict; reasons: [Reason] }`

- [ ] **Step 1:** Write `ModelsTests.swift`: `@Test func verdictOrdering() { #expect(Verdict.safe < .review && Verdict.review < .keep) }`; `@Test func hardBlocks() { #expect(Reason.mainWorktree.isHardBlock); #expect(Reason.runningProcess(name: "claude", pid: 1).isHardBlock); #expect(!Reason.locked.isHardBlock) }`; `@Test func reasonText() { #expect(Reason.uncommittedChanges(count: 2).text == "2 changed files not committed") }`.
- [ ] **Step 2:** `swift test` → fails to compile (types missing).
- [ ] **Step 3:** Write `Package.swift` (tools 6.0, `platforms: [.macOS(.v14)]`, library `ClearTreeCore`, executables `cleartree` and `ClearTree`, test target `ClearTreeCoreTests`), `Models.swift`, stub `main.swift` (prints usage), stub `ClearTreeApp.swift` (`@main` App with empty `WindowGroup`).
- [ ] **Step 4:** `swift test` → 3 tests pass; `swift build` succeeds.
- [ ] **Step 5:** `ci.yml`: on push/PR, `runs-on: macos-15`, steps `swift build` and `swift test`.
- [ ] **Step 6:** Commit `chore: package skeleton, models, CI`.

---

### Task 2: Shell and Git queries

**Files:** Create `Sources/ClearTreeCore/Shell.swift`, `Git.swift`, `Tests/ClearTreeCoreTests/Support/TestRepo.swift`, `Tests/ClearTreeCoreTests/GitTests.swift`

**Interfaces:**
- Produces:
  - `struct ShellResult { status: Int32; stdout: String; stderr: String }`
  - `enum ShellError: Error { case executableNotFound(String) }`
  - `enum Shell { static func run(_ executable: String, _ args: [String], in cwd: URL? = nil, timeout: Duration = .seconds(60)) async throws -> ShellResult }` — resolves `executable` through `PATH` plus `/opt/homebrew/bin`, `/usr/local/bin`, `/usr/bin` (GUI apps get a minimal PATH); throws `executableNotFound` when absent.
  - `struct Git { let repo: URL }` with:
    - `func worktreeList() async throws -> [WorktreeRecord]` (`git worktree list --porcelain -z`); `struct WorktreeRecord { path: URL; head: String; branch: String?; isBare, isDetached, isLocked, isPrunable: Bool }`
    - `func status(at: URL) async throws -> StatusCounts` (`git status --porcelain=v1 -z --ignored=matching --untracked-files=all`); `struct StatusCounts { changed: [String]; untracked: [String]; ignored: [String] }` (paths relative to worktree)
    - `func defaultBranch() async -> String?` — `refs/remotes/origin/HEAD` target, else `origin/main`, `origin/master`, else local `main`/`master`, else nil
    - `func isAncestor(_ a: String, of b: String) async -> Bool` (`merge-base --is-ancestor`)
    - `func remoteBranchesContaining(_ sha: String) async -> [String]` (`branch -r --contains`)
    - `func remotes() async -> [String]`
    - `func lastCommitDate(at: URL) async -> Date?` (`log -1 --format=%ct`)
    - `func lastFetchDate() async -> Date?` (mtime of `<common-dir>/FETCH_HEAD`)
    - `func reflogDate(worktreeGitDir: URL) -> Date?` (mtime of `<gitdir>/logs/HEAD`)
    - `func fetch() async throws`; `func removeWorktree(_ path: URL, force: Bool) async throws`; `func prune() async throws`; `func deleteBranch(_ name: String) async throws` (`branch -d`, never `-D`)
- `TestRepo` (test support): `static func make() async throws -> TestRepo` creates temp dir with a bare `origin.git` and a clone `main` with one commit on `main` pushed; helpers `addWorktree(name:branch:) -> URL`, `commit(in:file:)`, `push(branch:from:)`, `write(_ relPath:, in:)`, `cleanup()`. Use folder names containing a space for at least one worktree.

- [ ] **Step 1:** Write `GitTests.swift`: `worktreeListIncludesNewWorktree` (path, branch `refs/heads/feature` → `"feature"`), `statusCountsChangedUntrackedIgnored` (modify tracked file, add untracked `notes.md`, add ignored `.env` with `.gitignore` → `changed.count == 1`, `untracked == ["notes.md"]`, `ignored.contains(".env")`), `defaultBranchIsOriginMain`, `defaultBranchWithoutRemoteFallsBackToMain` (repo with no remote → `"main"`), `isAncestorAfterMerge`, `remoteBranchesContainingPushedCommit`, `gitHandlesPathWithSpaces` (worktree at `".../my wt"`, `status` works), `shellReportsMissingExecutable` (`Shell.run("definitely-not-a-binary", [])` throws `executableNotFound`).
- [ ] **Step 2:** `swift test --filter GitTests` → fails (missing types).
- [ ] **Step 3:** Implement `Shell` (Foundation `Process`, pipes read concurrently to avoid deadlock on large output) and `Git`.
- [ ] **Step 4:** `swift test --filter GitTests` → all pass.
- [ ] **Step 5:** Commit `feat(core): shell runner and git queries`.

---

### Task 3: Agent locations and precious ignored files

**Files:** Create `AgentLocations.swift`, `PreciousFiles.swift`, tests `AgentLocationsTests.swift`, `PreciousFilesTests.swift`

**Interfaces:**
- Produces:
  - `enum AgentLocations { static func agent(for path: URL, home: URL) -> Agent; static func scanFolders(home: URL) -> [(Agent, URL)] }` — Claude: any path containing `/.claude/worktrees/`; Cursor: under `~/.cursor/worktrees/`; Codex: under `~/.codex/worktrees/`; else `.other`. `scanFolders` returns `~/.cursor/worktrees` and `~/.codex/worktrees` (Claude folders are found per repo).
  - `static let defaultRoots: [String] = ["dev", "Developer", "code", "projects", "src", "GitHub"]` (relative to home; only existing ones used).
  - `enum PreciousFiles { static func isPrecious(_ relativePath: String) -> Bool; static func isRegenerable(_ relativePath: String) -> Bool }`

- [ ] **Step 1:** Tests: `claudePath` (`/u/dev/mono/.claude/worktrees/x` → `.claudeCode`), `cursorPath` (`home/.cursor/worktrees/mono/1oer` → `.cursor`), `codexPath` (`home/.codex/worktrees/f221/mono` → `.codex`), `otherPath`. Precious: `#expect(isPrecious(".env"))`, `.env.local`, `db/dev.sqlite`, `data.db`, `certs/a.pem`, `id.key`, `.claude/notes.md`, `.cursor/x`, `.codex/y`, `notes/todo.md` all true; `node_modules/a/.env` false (inside regenerable wins), `.venv/x`, `dist/a`, `build/a`, `.next/a`, `target/a`, `__pycache__/a.pyc`, `.cache/a` all regenerable and not precious.
- [ ] **Step 2:** Run → fail. **Step 3:** Implement (match on path components; regenerable check first). **Step 4:** Run → pass.
- [ ] **Step 5:** Commit `feat(core): agent locations and precious-file rules`.

---

### Task 4: Verdict engine

**Files:** Create `VerdictEngine.swift`, add `WorktreeFacts` to `Models.swift`, test `VerdictEngineTests.swift`

**Interfaces:**
- Produces:
  - `struct WorktreeFacts { isMain, isLocked: Bool; changedCount, untrackedCount, preciousIgnoredCount: Int; hasRemote: Bool; defaultBranch: String?; inDefaultBranch: Bool; remoteBranchesContainingHead: [String]; coveredByMergedPR: Bool?  /* nil = gh unavailable */; unpreservedCommitCount: Int; branchPushed: Bool; lastActivity: Date?; lastFetch: Date?; runningProcess: (name: String, pid: Int32)? }` (make `runningProcess` a small `struct ProcessRef { name: String; pid: Int32 }` for Hashable/Codable).
  - `enum VerdictEngine { static func assess(_ f: WorktreeFacts, now: Date) -> Assessment }`
- Rules, in this order (copy the spec): preserved = `inDefaultBranch || !remoteBranchesContainingHead.isEmpty || coveredByMergedPR == true`. Keep reasons: main, running process, changed > 0, `!preserved && unpreservedCommitCount > 0`, locked. Review reasons (only checked to decide verdict if no Keep reason, but always listed): untracked > 0, precious > 0, `branchPushed && !inDefaultBranch && coveredByMergedPR != true` → `pushedNotMerged`, or with `coveredByMergedPR == nil` → `mergeNotConfirmed`, recent (< 48 h), stale remote (lastFetch nil or > 7 days, only when `hasRemote`), `!hasRemote` → `noRemote`. Safe otherwise, with the positive reason (`mergedIntoDefault`, `mergedPullRequest`, or `onRemoteBranch`) listed.

- [ ] **Step 1:** Tests (build facts with a `static func clean() -> WorktreeFacts` helper: in default branch, has remote, fetched 1 day ago, active 10 days ago):
  - `cleanMergedIsSafe` → `.safe`, reasons contain `.mergedIntoDefault`
  - `squashMergedDeletedBranchIsSafe` (inDefault false, no remote branches, `coveredByMergedPR: true`, `unpreservedCommitCount: 3`) → `.safe`
  - `commitAfterMergedPRIsKeep` (`coveredByMergedPR: false`, unpreserved 1) → `.keep`
  - `uncommittedIsKeep`, `lockedIsKeep`, `mainIsKeepAndHardBlock`, `runningProcessIsKeepAndHardBlock`
  - `untrackedIsReview`, `preciousIgnoredIsReview`
  - `pushedButNotMergedIsReview`, `ghUnavailableIsMergeNotConfirmed` (`coveredByMergedPR: nil`, pushed, not in default → `.review` with `.mergeNotConfirmed`)
  - `recentIsReview` (lastActivity = now − 47 h) and `fortyNineHoursIsNotRecent`
  - `staleFetchIsReview` (lastFetch = now − 8 days), `noRemoteIsReview`
  - `keepWinsOverReview` (changed 1 + untracked 2 → `.keep`, both reasons listed)
- [ ] **Step 2:** Run → fail. **Step 3:** Implement. **Step 4:** Run → pass.
- [ ] **Step 5:** Commit `feat(core): verdict engine`.

---

### Task 5: Merged pull requests and running processes

**Files:** Create `PullRequests.swift`, `RunningProcesses.swift`, tests `PullRequestsTests.swift`, `RunningProcessesTests.swift`

**Interfaces:**
- Produces:
  - `protocol PullRequestLookup: Sendable { func mergedHeadSHAs(repo: URL, branch: String) async -> [String]? }` (nil = unavailable)
  - `struct GhPullRequestLookup: PullRequestLookup` — runs `gh pr list --head <branch> --state merged --json headRefOid --limit 20` in the repo; nil if `gh` missing, not authenticated, or non-zero exit; caches per (repo, branch) for the scan.
  - `static func parse(_ json: String) -> [String]?`
  - `enum RunningProcesses { static func cwds() async -> [ProcessCwd]; static func parse(lsofOutput: String) -> [ProcessCwd]; static func holder(of path: URL, in: [ProcessCwd]) -> ProcessCwd? }` with `struct ProcessCwd { pid: Int32; name: String; path: URL }`. Uses `lsof -a -d cwd -F pcn` for all user processes. `holder` returns a process whose cwd equals or is inside `path` (component-wise, so `/a/wt` does not match `/a/wt2`). Also: `static func holders(ofFile: URL) async -> [ProcessCwd]` via `lsof -F pc <file>` (used for cache lock files).

- [ ] **Step 1:** Tests: `parsesGhJson` (`[{"headRefOid":"abc"}]` → `["abc"]`), `parsesEmptyGhJson` → `[]`, `ghMissingReturnsNil` (lookup constructed with a `ghPath` override to a nonexistent binary → nil), `parsesLsofFields` (sample `p123\ncclaude\nn/Users/x/wt one\n` → pid 123, name "claude", path with space), `holderMatchesInsideNotSibling`.
- [ ] **Step 2:** Run → fail. **Step 3:** Implement. **Step 4:** Run → pass.
- [ ] **Step 5:** Commit `feat(core): merged-PR lookup and process detection`.

---

### Task 6: Discovery and fact collection

**Files:** Create `Discovery.swift`, `FactCollector.swift`, add `Orphan` to `Models.swift`, tests `DiscoveryTests.swift`, `FactCollectorTests.swift`

**Interfaces:**
- Consumes: `Git`, `AgentLocations`, `PreciousFiles`, `PullRequestLookup`, `RunningProcesses`, `VerdictEngine`.
- Produces:
  - `struct Orphan { path: URL; kind: Kind; agent: Agent; repo: Repo? }`, `enum Kind { case unregisteredFolder, emptyShell, prunableEntry }`
  - `struct DiscoveryResult { repos: [Repo]; worktrees: [Worktree]; orphans: [Orphan] }`
  - `struct Discovery { init(home: URL, roots: [URL], maxDepth: Int = 4) ; func run() async -> DiscoveryResult }` — (1) walk roots to `maxDepth` for folders containing `.git` *directory* (skip `node_modules`, `.build`, `Library`, hidden folders except `.claude`); (2) read each agent scan folder; a subfolder whose `.git` file points to `<repo>/.git/worktrees/<id>` adds that repo; (3) `git worktree list` per repo; (4) folders under agent locations that no repo lists → `.unregisteredFolder`, or `.emptyShell` when they contain no files besides `.codex-worktree-name`/`.DS_Store`; records with `isPrunable` → `.prunableEntry`. Each repo is processed in its own task; a failure in one repo is skipped, not fatal.
  - `struct FactCollector { init(prLookup: PullRequestLookup, processes: [ProcessCwd], now: Date); func facts(for: Worktree) async -> WorktreeFacts }` — `unpreservedCommitCount` = `git rev-list --count HEAD --not --remotes` (plus `<default>` when local); `coveredByMergedPR` = nil if lookup nil, else true if HEAD equals or is an ancestor of any merged head SHA; `lastActivity` = max(reflog mtime, last commit date, now if a process holds it); never the index mtime.

- [ ] **Step 1:** Discovery tests with `TestRepo` under a temp "home": `findsRepoUnderRoot`, `findsClaudeWorktreeAndLabelsAgent` (worktree at `<repo>/.claude/worktrees/task-1` → `.claudeCode`), `findsCursorWorktreeFromHomeFolder` (worktree created at `<home>/.cursor/worktrees/repo/ab12` with repo outside roots → repo still discovered), `unregisteredFolderIsOrphan`, `codexEmptyShellIsOrphan` (`<home>/.codex/worktrees/018c/.codex-worktree-name` only → `.emptyShell`), `prunableEntryBecomesOrphan` (add worktree, `rm -rf` its folder → `.prunableEntry`, not in `worktrees`), `skipsNodeModules`.
- [ ] **Step 2:** FactCollector tests: `mergedWorktreeFactsAreClean` (branch merged into main and pushed → `inDefaultBranch`, counts 0), `unpushedCommitCounted` (`unpreservedCommitCount == 1`), `statusDoesNotChangeLastActivity` (record facts, run `git status` in the worktree, collect again → same `lastActivity`), `dirtySubmoduleCountsAsChanged` (worktree with a submodule holding an uncommitted edit → `changedCount >= 1`, so the verdict is Keep), `mergedPRCoverage` (fake lookup returning the HEAD sha → `coveredByMergedPR == true`; returning an older ancestor sha while HEAD has one more commit → false).
- [ ] **Step 3:** Run → fail. **Step 4:** Implement. **Step 5:** Run → pass.
- [ ] **Step 6:** Commit `feat(core): discovery and fact collection`.

---

### Task 7: Scanner, sizes, disk space

**Files:** Create `Scanner.swift`, `Sizer.swift`, `DiskSpace.swift`, test `ScannerTests.swift`

**Interfaces:**
- Produces:
  - `struct WorktreeReport { worktree: Worktree; facts: WorktreeFacts; assessment: Assessment; untracked: [String]; changed: [String]; precious: [String] }` (file lists capped at 200 entries each, plus total counts in facts)
  - `struct ScanReport { reports: [WorktreeReport]; orphans: [Orphan]; repos: [Repo]; gitAvailable: Bool; scannedAt: Date }`
  - `struct ScanOptions { home: URL; roots: [URL]; useGitHub: Bool = true }`
  - `actor Scanner { init(options: ScanOptions); func scan() async -> ScanReport; func sizes(for paths: [URL]) -> AsyncStream<(URL, Int64)> }`
  - `enum Sizer { static func allocatedBytes(of: URL) -> Int64 }` (FileManager enumerator, `totalFileAllocatedSizeKey`, skip symlinks, don't descend into other volumes)
  - `enum DiskSpace { static func freeBytes(for: URL) -> Int64 }` (`volumeAvailableCapacityForImportantUsageKey`)

- [ ] **Step 1:** Tests: `scanProducesSafeAndKeep` (one merged clean worktree → `.safe`, one with a changed file → `.keep`), `scanReturnsBeforeSizes` (`scan()` returns reports with no size field involved; `sizes` stream later yields one value per path, each > 0), `gitMissingSetsFlag` (Scanner with a git path override to a missing binary → `gitAvailable == false`, empty reports, no crash).
- [ ] **Step 2:** Run → fail. **Step 3:** Implement (repos processed concurrently with `withTaskGroup`, max 4 at a time). **Step 4:** Run → pass.
- [ ] **Step 5:** Commit `feat(core): scanner, sizes, free space`.

---

### Task 8: Remover

**Files:** Create `Remover.swift`, test `RemoverTests.swift`

**Interfaces:**
- Produces:
  - `struct RemovalOptions { rescueUntracked: Bool; allowOverride: Bool; deleteMergedBranch: Bool; unlock: Bool }`
  - `enum RemovalError: Error { case hardBlocked(Reason), needsOverride([Reason]), locked, gitFailed(String) }`
  - `struct RemovalOutcome { path: URL; rescuedTo: URL?; branchDeleted: Bool }`
  - `struct Remover { init(home: URL); func remove(_ report: WorktreeReport, options: RemovalOptions) async throws -> RemovalOutcome; func remove(_ orphan: Orphan) async throws }`
- Order inside `remove`: hard-block reasons → throw `hardBlocked`; verdict `.keep` without `allowOverride` → `needsOverride`; locked without `unlock` → `locked`; rescue if asked (copy untracked + precious files, preserving relative paths, into the rescue folder; add a numeric suffix if the folder exists); `git worktree remove` (with `--force` only when untracked/precious files exist and rescue or override was confirmed; `git worktree unlock` first when `unlock`); `git worktree prune`; `git branch -d` only if `deleteMergedBranch` and the branch is in the default branch. Orphans: unregistered/empty → `FileManager.trashItem`; prunable → `git worktree prune`.

- [ ] **Step 1:** Tests: `removesSafeWorktreeAndKeepsBranch` (folder gone, `git worktree list` no longer has it, `git branch --list feature` still non-empty), `refusesMainWorktree` (throws `hardBlocked(.mainWorktree)` even with `allowOverride`), `refusesRunningProcess` (report whose facts have a process → `hardBlocked`), `keepNeedsOverride`, `lockedNeedsUnlock`, `rescueCopiesFilesWithSpaces` (untracked `my notes/a b.md` and precious `.env` land in `<home>/ClearTree Rescue/<repo>/<wt>/` with the same relative paths, then worktree removed), `deletesMergedBranchWhenAsked`, `orphanFolderGoesToTrash` (folder no longer at path).
- [ ] **Step 2:** Run → fail. **Step 3:** Implement. **Step 4:** Run → pass.
- [ ] **Step 5:** Commit `feat(core): guarded removal with rescue`.

---

### Task 9: Caches

**Files:** Create `Caches.swift`, test `CachesTests.swift`

**Interfaces:**
- Produces:
  - `struct CacheEntry { id: String; name: String; path: URL; explanation: String; clearCommand: [String]?; manualCommand: String?; lockFile: URL?; doNotTouch: Bool }`
  - `enum Caches { static func catalogue(home: URL) -> [CacheEntry]; static func clear(_ entry: CacheEntry, force: Bool) async throws }`
- Catalogue (only entries whose path exists are shown):
  | id | path | clear |
  |---|---|---|
  | uv | `~/.cache/uv` | `uv cache clean` (`--force` when `force`); lock `~/.cache/uv/.lock` |
  | npm | `~/.npm` | `npm cache clean --force` |
  | pnpm | `~/Library/pnpm/store` | `pnpm store prune` |
  | homebrew | `~/Library/Caches/Homebrew` | `brew cleanup -s` |
  | pip | `~/Library/Caches/pip` | `pip cache purge` |
  | xcode-derived | `~/Library/Developer/Xcode/DerivedData` | move contents to Trash |
  | puppeteer | `~/.cache/puppeteer` | move to Trash |
  | huggingface | `~/.cache/huggingface` | manual only (models may be large to redownload) |
  | whisper | `~/.cache/whisper` | move to Trash |
  | docker | `~/Library/Containers/com.docker.docker` | manual: `docker system prune -a` ("add --volumes only if you don't need local database data") |
  | claude-vm | `~/Library/Application Support/Claude/vm_bundles` | doNotTouch: "Used by the Claude desktop app; it downloads it again if removed." |
  | cursor-state | `~/Library/Application Support/Cursor/User/globalStorage` | doNotTouch: "Holds Cursor's chat history." |
  Explanations are one sentence each, ending with what clearing costs, e.g. uv: "Python packages uv downloaded. Clearing it means they download again the next time a project needs them."
- `clear` throws `CacheLocked([ProcessCwd])` when `lockFile` has holders and `force == false`.

- [ ] **Step 1:** Tests: `catalogueOnlyListsExisting` (temp home with only `.npm` → one entry), `doNotTouchHasNoCommand`, `lockedCacheReportsHolders` (inject a holder provider closure returning one process → throws with that process).
- [ ] **Step 2:** Run → fail. **Step 3:** Implement (holder provider injectable, defaulting to `RunningProcesses.holders(ofFile:)`). **Step 4:** Run → pass.
- [ ] **Step 5:** Commit `feat(core): cache catalogue`.

---

### Task 10: CLI

**Files:** Modify `Sources/cleartree/main.swift`; test via `Tests/ClearTreeCoreTests/CLIFormattingTests.swift` (formatting helpers live in Core as `enum CLIFormat`)

**Interfaces:**
- Consumes: `Scanner`, `Remover`, `WorktreeReport`.
- Produces commands:
  - `cleartree scan [--json] [--root PATH]... [--no-github]` — table grouped by repo: verdict, agent, size, last activity, path, first reason; `--json` prints `[WorktreeReport]` + orphans (Codable, ISO-8601 dates).
  - `cleartree remove PATH... [--rescue-untracked] [--force] [--delete-branch] [--yes]` — prints what will happen and asks `y/N` unless `--yes`; hard blocks print the reason and exit 2 regardless of `--force`; Keep without `--force` exits 1 with reasons.
  - `cleartree --version`, `cleartree help`.
  - `enum CLIFormat { static func bytes(_: Int64) -> String /* "1.4 GB" */; static func ago(_: Date, now: Date) -> String /* "3d", "5h", "now" */; static func row(_: WorktreeReport, size: Int64?) -> String }`

- [ ] **Step 1:** Tests: `bytesFormatting` (`1_503_238_553` → "1.4 GB"), `agoFormatting` (now−3d → "3d", now−5h → "5h", now−30s → "now").
- [ ] **Step 2:** Run → fail. **Step 3:** Implement `CLIFormat` and `main.swift` (manual argument parsing, no dependency). **Step 4:** Run → pass; `swift run cleartree scan --root <temp repo>` prints a table.
- [ ] **Step 5:** Commit `feat: cleartree CLI`.

---

### Task 11: App model

**Files:** Create `Sources/ClearTree/AppModel.swift`, move pure selection/summary logic into Core as `Sources/ClearTreeCore/Selection.swift` with test `SelectionTests.swift`

**Interfaces:**
- Produces:
  - Core: `struct Selection { var paths: Set<URL>; static func allSafe(_ reports: [WorktreeReport]) -> Set<URL>; func totalBytes(sizes: [URL: Int64]) -> Int64; func requiresSecondConfirmation(_ reports: [WorktreeReport]) -> Bool /* any review */; func blocked(_ reports: [WorktreeReport]) -> [WorktreeReport] /* keep → excluded from bulk */ }`
  - App: `@Observable @MainActor final class AppModel { var report: ScanReport?; var sizes: [URL: Int64]; var selection: Selection; var filterAgent: Agent?; var filterVerdict: Verdict?; var freeBytes: Int64; var isScanning: Bool; var lastFreed: Int64?; var roots: [URL] /* persisted in UserDefaults */; func scan() async; func refreshFromRemote() async /* git fetch per repo, then scan */; func delete(_ reports: [WorktreeReport], options: RemovalOptions) async -> [Result<RemovalOutcome, Error>]; func clear(_ cache: CacheEntry, force: Bool) async throws }` — `delete` measures `DiskSpace.freeBytes` before and after and sets `lastFreed`.

- [ ] **Step 1:** Selection tests: `allSafeSelectsOnlySafe`, `bulkExcludesKeep`, `reviewNeedsSecondConfirmation`, `totalBytesSumsKnownSizes`.
- [ ] **Step 2:** Run → fail. **Step 3:** Implement `Selection`, then `AppModel`. **Step 4:** Run → pass; `swift build` succeeds.
- [ ] **Step 5:** Commit `feat(app): app model and selection rules`.

---

### Task 12: App interface

**Files:** Create `SidebarView.swift`, `WorktreeListView.swift`, `WorktreeDetailView.swift`, `CachesView.swift`, `DeleteSheet.swift`, `StatusBar.swift`; modify `ClearTreeApp.swift`

Layout follows the spec's sketch: `NavigationSplitView` with sidebar (Worktrees grouped by repo with count and size; "Leftovers" for orphans; Caches; Don't touch), a `Table` (checkbox, name, agent, size, last activity, verdict chip; sortable by size/activity/verdict; agent and verdict filter menus in the toolbar), and a detail column (verdict and every `Reason.text`, changed / untracked / precious file lists, branch, Reveal in Finder, Open in Terminal, Delete). Toolbar: free space "89 GB free of 460 GB", Refresh, "Refresh from remote", "Select all Safe (N)". Status bar: "N selected · frees about X" and "Delete N worktrees…".

- `DeleteSheet`: lists what will be removed and states "Branches are kept, so you can check them out again." Checkbox "Also delete branches already merged". If any Review item: a second step listing their untracked/precious files with "Rescue them first" (default on) and a "Delete anyway" button. A Keep item opened alone shows its reasons and an "I understand, delete" button; hard-blocked items show the reason and no delete button. Locked items: "Unlock and delete".
- After deleting: a banner "Freed 21.3 GB" using `lastFreed`.
- Empty state (no worktrees): "Nothing to clear. Coding agents haven't left any worktrees in the folders Clear Tree checks." with a "Choose folders…" button. Git missing: "Clear Tree needs git. Install Apple's Command Line Tools with `xcode-select --install`, then reopen Clear Tree."
- Caches view: size, explanation, Clear button (or the manual command with a Copy button; doNotTouch rows show the reason only). Locked cache → alert naming the processes with "Clear anyway" and "Cancel".
- Settings scene: roots list (add/remove; adding a folder under Desktop, Documents or Downloads shows: "macOS will ask for permission to read this folder. If scanning it fails, allow Clear Tree in System Settings → Privacy & Security → Full Disk Access."; a scan that hits "Operation not permitted" shows the same note on that root), "Ask GitHub about merged pull requests" toggle (`useGitHub`), "Check for updates daily" toggle.

- [ ] **Step 1:** Build views; `swift build` succeeds.
- [ ] **Step 2:** Manual check against a temp folder of test repos (`swift run ClearTree` with `CLEARTREE_ROOTS=/tmp/...`): Safe/Review/Keep shown correctly, Delete removes a Safe one, Keep can't be bulk-selected, Freed banner appears. Record screenshots in `docs/screenshots/`.
- [ ] **Step 3:** Commit `feat(app): main window, delete flow, caches`.

---

### Task 13: Update check

**Files:** Create `UpdateCheck.swift`, test `UpdateCheckTests.swift`; wire into `AppModel` (once per 24 h, `UserDefaults` timestamp, off when the setting is off)

**Interfaces:**
- Produces: `enum UpdateCheck { static func latest(owner: String = "akshtjain", repo: String = "clear-tree") async -> (version: String, url: URL)?; static func isNewer(_ remote: String, than local: String) -> Bool }` (strip leading `v`, compare numeric components).

- [ ] **Step 1:** Tests: `isNewer("v1.2.0", than: "1.1.9")`, `!isNewer("1.0.0", than: "1.0.0")`, `isNewer("1.10.0", than: "1.9.0")`.
- [ ] **Step 2–4:** fail → implement → pass.
- [ ] **Step 5:** Commit `feat(app): daily update check`.

---

### Task 14: Bundle, icon, release pipeline, README

**Files:** Create `Resources/Info.plist` (`CFBundleIdentifier` `io.github.akshtjain.cleartree`, `CFBundleName` "Clear Tree", `LSMinimumSystemVersion` 14.0, `CFBundleShortVersionString` from tag), `scripts/make-icon.swift` (draws the icon with CoreGraphics into an `.iconset`, then `iconutil`), `Resources/AppIcon.icns` (generated, committed), `scripts/build-app.sh`, `scripts/make-dmg.sh`, `.github/workflows/release.yml`, `README.md`

- `build-app.sh VERSION`: `swift build -c release --arch arm64 --arch x86_64 --product ClearTree` and `--product cleartree`; assemble `dist/Clear Tree.app/Contents/{MacOS,Resources,Info.plist}`, copy the CLI to `Contents/Resources/cleartree`; `codesign --force --deep -s - "dist/Clear Tree.app"` (ad-hoc).
- `make-dmg.sh VERSION`: `hdiutil create` a DMG with the app and an Applications link → `dist/ClearTree-VERSION.dmg`; also `ditto -c -k` a zip.
- `release.yml`: on tag `v*`, `macos-15`: `swift test`, build, DMG + zip, create GitHub Release with both and SHA-256s; then update `Casks/clear-tree.rb` in `akshtjain/homebrew-tap` (needs a `TAP_TOKEN` secret; owner creates the tap repo).
- README: what it is (the 40 GB story in two lines), screenshot, install (DMG and `brew install --cask akshtjain/tap/clear-tree`), the one-time "right-click → Open" step and why (unsigned until a Developer ID exists), what Safe / Review / Keep mean, the gotchas list from the spec, CLI usage, building from source, licence.

- [ ] **Step 1:** Run `scripts/build-app.sh 0.1.0` locally → `dist/Clear Tree.app` launches with `open`.
- [ ] **Step 2:** Run `scripts/make-dmg.sh 0.1.0` → DMG mounts and contains the app.
- [ ] **Step 3:** Commit `chore: app bundle, icon, release workflow, README`.

---

### Task 15: Publish (owner-approved)

- [ ] **Step 1:** Ask the owner before anything public. On yes: `gh repo create akshtjain/clear-tree --public --source . --push`.
- [ ] **Step 2:** Owner creates `akshtjain/homebrew-tap` and the `TAP_TOKEN` secret (or approves doing it).
- [ ] **Step 3:** Tag `v0.1.0`, watch the release workflow, download the DMG, open it on this Mac, run a real scan of `~/dev`.
