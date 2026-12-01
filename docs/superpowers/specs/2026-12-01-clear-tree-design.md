# Clear Tree — design

Date: 2026-12-01
Status: draft for approval

## Why

Coding agents (Claude Code, Cursor, OpenAI Codex) give every task its own git
worktree: a full checkout of the repository, usually with its own
`node_modules`, build output and virtualenv. They rarely clean up after
themselves. On the machine this design came from, one repository had 108
Claude worktrees (40 GB), Cursor held 19 GB more, and Codex 9.4 GB, on a disk
that was 90% full.

Cleaning them by hand is slow and risky. A worktree looks like a throwaway
folder, but it can hold the only copy of work: uncommitted edits, files that
were never added to git (research notes, decks, reports), or commits that
were never pushed. Deciding which ones are safe takes several git commands
per folder.

Clear Tree is a small, free, open-source Mac app that finds these folders,
explains each one in plain words, and makes deleting the safe ones a few
clicks, without ever losing work that exists nowhere else.

## Goals

- Find every agent-made worktree on the Mac, grouped by the repository it
  belongs to, and say which agent made it.
- For each one, show size, last activity, and a clear verdict (Safe /
  Review / Keep) with the exact reasons behind it.
- Show what would be lost: uncommitted files, files never added to git,
  commits not on any remote.
- Delete safely: one click per item, or "select all Safe" and delete in one
  go, with the space actually freed reported afterwards.
- Also show the tool caches agents and their toolchains fill (uv, npm,
  pnpm, Homebrew, Xcode DerivedData, Docker), with what clearing each means.
- Ship a command-line tool with the same scanner and the same safety rules.

## Non-goals (v1)

- Windows or Linux.
- General disk analysis (DaisyDisk, GrandPerspective already do that), or
  Downloads/Documents cleanup.
- Finding stale whole projects that are not worktrees.
- Deleting git branches by default (offered only as an explicit option for
  merged branches).
- Background or scheduled cleaning.

## Anti-goals (failure even if it "works")

- Losing work that existed nowhere else. Every delete path must make that
  impossible without an explicit, specific confirmation.
- Breaking an agent session that is running right now.
- Calling a folder Safe on evidence that is known to mislead (see Gotchas).
- Sending anything over the network without the user asking. No telemetry.
- Being heavy: the app should be a few MB and open instantly.

## Approaches considered

1. **Native SwiftUI app + Swift command-line tool (chosen).** Looks and
   behaves like part of macOS, about 5 MB, starts instantly. Runs the real
   `git` binary so merge state is never guessed. The scanner is a separate
   Swift package also shipped as `cleartree`, so scripts and agents can use
   it and a later cross-platform version can reuse its rules.
   Trade-off: Mac only; contributors need Swift.
2. **Tauri (Rust core, web interface).** Could later run on Windows and
   Linux, and more contributors know web UI. Trade-off: two languages, less
   native feel, more glue for Trash, Finder and permissions.
3. **Electron.** Rejected: a 150 MB app that frees disk space undercuts its
   own pitch.

Chosen: 1, because the users are Mac developers with a full disk, and a
small native app earns the trust needed before someone presses Delete.

## Decided

- Name: **Clear Tree** (app), `cleartree` (CLI).
- Public, open source on GitHub, MIT licence.
- Native SwiftUI, macOS 14 (Sonoma) and later, Apple Silicon and Intel.

## What it finds

### Agent worktree locations (seen on a real machine)

| Agent | Where | Notes |
|---|---|---|
| Claude Code | `<repo>/.claude/worktrees/<name>` | Name is the task slug, e.g. `login-form-validation-3f9c21`; branch `claude/<name>` |
| Cursor | `~/.cursor/worktrees/<repo>/<4-char id>` | Opaque ids; the `.git` file points at `<repo>/.git/worktrees/<id>` |
| Codex | `~/.codex/worktrees/<4-char id>/<repo>` | Can leave empty shells holding only `.codex-worktree-name` |
| Any other | wherever `git worktree list` says | Labelled "Manual / other" |

Discovery runs two ways and merges the results:

1. **From the agent folders:** list the known locations above; each
   worktree's `.git` file names its main repository.
2. **From repositories:** scan user-chosen folders (default: `~/dev`,
   `~/Developer`, `~/code`, `~/projects`, `~/src`, `~/GitHub`, if present) to
   a limited depth for git repositories, and run
   `git worktree list --porcelain` in each.

Also reported:
- **Orphans:** folders inside agent worktree locations that git no longer
  knows (unregistered, or empty Codex shells), and git entries whose folder
  is gone ("prunable").
- The **main worktree** of a repository is shown for context but can never be
  deleted.

### Caches tab

uv (`~/.cache/uv`), npm (`~/.npm`), pnpm store, Homebrew cache, pip, Xcode
DerivedData, puppeteer, Hugging Face / Whisper model caches, and Docker (via
`docker system df` when Docker is running). Each shows size, what it is,
what clearing it costs ("downloads again next time"), and clears with the
tool's own command where one exists (`uv cache clean`, `npm cache clean
--force`, `pnpm store prune`, `brew cleanup`). Docker is shown with the
command to run, not run for the user, because it can remove database
volumes.

Some large folders are shown as **Don't touch, with the reason**, never with
a Delete button: Claude desktop's `vm_bundles`, Cursor's `globalStorage`
(chat history).

## The verdict

Each worktree gets one verdict, and the detail pane lists every reason.

**First, "is the work already somewhere else?"** A worktree's committed work
counts as preserved when its HEAD is any of:
- contained in the default branch (`origin/HEAD`, else `main`/`master`);
- contained in some remote branch;
- equal to, or an ancestor of, the head commit of a **merged** pull request
  (via `gh`; see Gotcha 2). Matching the branch name alone is not enough,
  because agents keep committing after a merge; a commit after the merged
  PR's head is unpreserved. This rule is what makes squash-merged worktrees
  whose remote branch was deleted come out Safe.

**Keep** if any of:
- uncommitted changes to tracked files;
- committed work that is not preserved (above);
- a process is running inside it right now (agent, dev server, shell);
- it is locked (`git worktree lock`);
- it is the main worktree.

**Review** if none of the above, but any of:
- files that were never added to git;
- ignored files that can't be regenerated (`.env*`, `*.sqlite`, `*.db`,
  `*.pem`, `*.key`, and anything under `.claude/`, `.cursor/`, `.codex/`,
  `notes/`). Regenerable ignored output (`node_modules`, `.venv`, `dist`,
  `build`, `.next`, `target`, `__pycache__`, caches) is never counted;
- the branch is pushed but not merged into the default branch;
- activity in the last 48 hours;
- remote state is stale (last fetch older than 7 days) or no remote.

**Safe** otherwise: clean, nothing untracked, its commits are contained in
the default branch (`origin/HEAD`, else `main`/`master`), or its pull
request is merged (see squash merges below), and not used recently.

Detached-HEAD worktrees: commits reachable only from that HEAD count as
"not on any remote" → Keep.

**Hard blocks** (no override in the app or the CLI, `--force` included):
the main worktree, and a worktree with a running process inside it. The UI
names the process; once it exits, the block lifts on the next scan.
Every other Keep reason can be overridden one item at a time (UI) or with
`--force` (CLI), with the reasons repeated. A locked worktree needs an
extra "Unlock and delete" confirmation.

Rescue first copies untracked files and the non-regenerable ignored files
listed above.

## Gotchas the design must handle

1. **Checking a worktree makes it look used.** `git status` rewrites the
   worktree's `index` file, so the index modification time is useless as
   "last used". Last activity = the latest of: the worktree's HEAD reflog
   (`<gitdir>/logs/HEAD`), its last commit date, and process activity.
   Never the index.
2. **Squash and rebase merges.** A branch merged by squash still shows
   commits "ahead" of main. If `gh` is installed and signed in, Clear Tree
   asks GitHub whether the branch's pull request is merged and treats a
   merged PR as merged. Without `gh` it says "pushed, merge not confirmed"
   (Review), not Safe.
3. **Stale remote refs.** Merge state is only as fresh as the last
   `git fetch`. Clear Tree shows how old it is and offers "Refresh from
   remote" (runs `git fetch` per repository, only when clicked).
4. **Files never added to git.** The easiest way to lose real work. Deleting
   a worktree with untracked files requires an extra confirmation that lists
   them, and offers **Rescue first**: copy them to
   `~/ClearTree Rescue/<repo>/<worktree>/` before removal.
5. **Running sessions.** A worktree in use by an agent must not be deleted.
   Clear Tree reads the current directory of every running process (`lsof
   -d cwd`) and marks worktrees that contain one, naming the process.
6. **Delete with git, not `rm`.** Removing the folder by hand leaves stale
   entries in `.git/worktrees`. Clear Tree uses `git worktree remove`, which
   also removes git's own entry for it. It runs `git worktree prune` only
   when cleaning up an entry whose folder is already gone, and says first
   that prune also forgets other missing worktrees, including ones on drives
   that aren't connected. Orphan folders git doesn't know about go to the
   Trash.
7. **Branches survive.** Removing a worktree keeps its branch, so it can be
   checked out again. The UI says so. Deleting merged branches is a separate,
   opt-in checkbox.
8. **Locked caches.** A cache can be held by a running tool (for example
   ten long-running `uvx` MCP servers holding the uv cache lock). Clear Tree
   names the processes holding it and offers: quit them, or clear anyway
   ("tools using it will re-download on next start").
9. **Shared and cloned space.** pnpm hard-links and APFS clones mean freed
   space can be smaller than the folder size. Clear Tree measures free disk
   space before and after and reports the real number.
10. **macOS privacy prompts.** Scanning Desktop, Documents or Downloads
   triggers permission prompts or "Operation not permitted". Clear Tree
   doesn't scan those by default; if a user adds them it explains the prompt
   and how to grant Full Disk Access.
11. **App Store sandbox.** A sandboxed app can't read the home folder freely
   or run `git`, so Clear Tree is distributed outside the App Store, signed
   and notarised.
12. **Submodules and nested repositories** inside a worktree are checked
   too; a dirty submodule makes the worktree Keep.
13. **Large scans.** Sizes are computed in the background and streamed in;
   the list is usable before sizes arrive.

## Interface

One window, three parts.

```
┌ Clear Tree ─────────────────────────────────────────────────────────────┐
│ 89 GB free of 460 GB      [Refresh from remote]   [Select all Safe (76)] │
├───────────────┬─────────────────────────────────────────┬───────────────┤
│ WORKTREES     │ acme/web-app · 108 worktrees · 40 GB     │ login-form-v… │
│  acme/web-app │ ☐ Name              Agent  Size  Active  │ Claude Code   │
│   40 GB       │ ☑ search-filters…   Claude 1.0G  8d  Safe│ 2.8 GB        │
│  side-proj    │ ☐ login-form-vali…  Claude 2.8G  1h  Keep│ Keep because: │
│ CACHES        │ ☐ 1oer               Cursor 1.5G 30d  Rev │ • 2 changed   │
│  uv  12 GB    │ ☐ cache-layer-sp…   Claude 0.3G 40d  Rev │   files       │
│  npm 4.5 GB   │   …                                     │ • claude is   │
│ DON'T TOUCH   │                                         │   running here│
│               │                                         │ [Reveal] [Del]│
├───────────────┴─────────────────────────────────────────┴───────────────┤
│ 3 selected · frees about 3.4 GB                  [Delete 3 worktrees…]  │
└─────────────────────────────────────────────────────────────────────────┘
```

- Sidebar: repositories (with total size and count), Caches, Don't touch.
- List: sortable by size, last activity, verdict; filter by agent and
  verdict. Verdict as a coloured chip (green Safe, amber Review, red Keep).
- Detail: the reasons, the lists of changed / untracked files and unpushed
  commits, the branch name, and Reveal in Finder, Open in Terminal, Delete.
- Delete confirmation summarises what will be removed and what is kept
  (branches). Review items need a second, specific confirmation; Keep items
  cannot be bulk-deleted, only one at a time with the reasons repeated.
- After deleting: "Freed 21.3 GB" measured from the disk.

## Command-line tool

`cleartree scan [--json] [--root PATH]...` and
`cleartree remove PATH... [--rescue-untracked] [--yes]`, using the same
scanner library and the same verdict rules. `remove` refuses Keep items
unless `--force` is given with the reason printed.

## Architecture

- `ClearTreeCore` (Swift package): discovery, git queries (runs `/usr/bin/git`
  or the user's `git` via `Process`, porcelain output only), verdict rules,
  size measurement, process detection, deletion. No UI code. Fully unit-tested
  against temporary repositories built in tests.
- `ClearTree` (SwiftUI app) and `cleartree` (CLI) both depend on it.
- Built with Swift Package Manager so contributors can build, run and test
  with Command Line Tools alone (Xcode is not required); a script assembles
  the `.app` bundle. Tests use Swift Testing (ships with the Swift 6
  toolchain), not XCTest. The icon is a checked-in `.icns` made with
  `iconutil`, no asset catalog. Release CI may use Xcode on GitHub's macOS
  runners for signing and notarisation.
- Not sandboxed. No network access except `git fetch` and `gh` when the user
  asks for them.

## Distribution

- GitHub repository on the owner's **personal account**
  (`akshtjain/clear-tree`; can move to an org later), MIT licence, README
  with screenshots and the gotchas above.
- **First releases are unsigned** (no Apple Developer account yet).
  GitHub Actions builds a universal `.dmg` and a `.zip` on tagged releases,
  ad-hoc signed. The README explains the one-time right-click → Open (or
  System Settings → Privacy & Security → Open Anyway) step and why.
- Homebrew through the owner's own tap
  (`brew install --cask akshtjain/tap/clear-tree`), since the main
  Homebrew cask list doesn't accept unsigned apps.
- No auto-updater in the unsigned phase: the app checks the GitHub
  Releases API once a day (can be turned off) and shows "Version X is
  available" with a link.
- Later, once a Developer ID exists: signing and notarisation in the same
  workflow (certificate as repository secrets), Sparkle updates, and a
  submission to the main Homebrew cask list.
- Bundle identifier: `io.github.akshtjain.cleartree`.

## Left to the builder

- Exact scan depth and folder exclusions.
- Exact visual styling within macOS conventions.
- Icon.
- How Sparkle and the release workflow are wired.
