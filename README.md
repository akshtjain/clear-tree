# Clear Tree

Coding agents give every task its own git worktree and rarely clean up. On the machine this app came from, one repository had 108 Claude Code worktrees (40 GB), Cursor held 19 GB more and Codex 9.4 GB, on a disk that was 90% full.

Clear Tree finds those folders, says in plain words which ones are safe to delete, and never deletes work that exists nowhere else. It is a small native Mac app (under 10 MB, SwiftUI) with a command-line tool that uses the same scanner and the same rules.

<!-- screenshot: docs/screenshots/main.png -->

## What it does

- Finds worktrees made by Claude Code (`<repo>/.claude/worktrees`), Cursor (`~/.cursor/worktrees`), Codex (`~/.codex/worktrees`) and any other worktree git knows about, grouped by repository. By default it looks for repositories in `~/dev`, `~/Developer`, `~/code`, `~/projects`, `~/src` and `~/GitHub`; add other folders in Settings or with `--root`.
- Shows size, last activity and one verdict per worktree (Safe, Review or Keep), with every reason listed, and what would be lost: uncommitted files, files never added to git, commits not on any remote.
- Deletes with `git worktree remove`, one at a time or "Select all Safe", and reports the space actually freed, measured from the disk. `git worktree prune` runs only when you clear a leftover whose folder is already gone.
- Offers to copy untracked files to `~/ClearTree Rescue/<repo>/<worktree>/` before removing anything.
- Lists tool caches (uv, npm, pnpm, Homebrew, pip, Xcode DerivedData and others) with what clearing each one costs.

Removing a worktree keeps its branch, so it can be checked out again.

## Install

**DMG.** Download `ClearTree-<version>.dmg` from the [latest release](https://github.com/akshtjain/clear-tree/releases/latest), open it and drag Clear Tree to Applications. A `.zip` is there too.

**Homebrew.**

```sh
brew install --cask akshtjain/tap/clear-tree
```

This also puts `cleartree` on your path. The first-launch steps below apply to Homebrew installs too. Requires macOS 14 (Sonoma) or later, Apple Silicon or Intel.

## First launch

The first releases are not signed with an Apple Developer ID, so macOS will not open the app on a plain double-click. Do this once:

- Right-click (or Control-click) Clear Tree in Applications, choose **Open**, then **Open** again; or
- Try to open it, then go to System Settings → Privacy & Security and click **Open Anyway**.

Why: Apple only waves apps through without that prompt when the developer pays for a Developer ID and has Apple notarise each build. This project does not have one yet. The app is ad-hoc signed, the source is in this repository, and you can build it yourself (see below). Signing and notarisation will be added when a Developer ID exists.

## Safe, Review, Keep

A worktree's committed work counts as preserved when its HEAD is contained in the default branch, contained in a remote branch, or is the head (or an ancestor of the head) of a merged pull request (checked with `gh`, when it is installed and signed in).

- **Keep**: uncommitted changes to tracked files; commits that exist nowhere else; a process running inside it; it is locked; or it is the main worktree.
- **Review**: files never added to git; ignored files that cannot be regenerated (`.env*`, `*.sqlite`, `*.pem`, anything under `.claude/`, `.cursor/`, `.codex/`, `notes/`); a branch that is pushed but not merged; activity in the last 48 hours; remote information older than 7 days, or no remote.
- **Safe**: everything else. Clean, nothing untracked, work already in the default branch or a merged pull request, not used recently.

Regenerable output (`node_modules`, `.venv`, `dist`, `build`, `.next`, `target`, caches) is never counted against a worktree.

**Hard blocks, no override anywhere, `--force` included:** the main worktree, and any worktree with a running process inside it. The app names the process; once it exits, the block lifts on the next scan. Every other Keep reason can be overridden one item at a time, with the reasons repeated. A locked worktree needs an extra confirmation.

## What can go wrong

- Looking at a worktree changes it. `git status` rewrites the `index` file, so Clear Tree never uses it as "last used". Activity comes from the HEAD reflog, the last commit date and running processes.
- A squash-merged branch still looks "ahead" of main. Without `gh`, Clear Tree says "pushed, merge not confirmed" and calls it Review, not Safe.
- Merge state is only as fresh as the last `git fetch`. The app shows its age and fetches only when you click "Refresh from remote".
- Files never added to git are the easiest work to lose. Deleting a worktree that has them needs an extra confirmation that lists them, and Rescue copies them out first.
- Running sessions are found by reading the current directory of running processes (`lsof`). Only processes owned by the current user are visible, so another user's process, or one run with sudo, will not block a delete.
- Removing a folder by hand leaves stale entries in `.git/worktrees`. Clear Tree uses git, and sends folders git does not know about to the Trash.
- Caches can be held open by running tools (for example long-running `uvx` servers). Clear Tree names the processes and offers to clear anyway.
- pnpm hard links and APFS clones mean the freed space can be smaller than the folder size. The reported number is measured from the disk.
- Desktop, Documents, Downloads, Pictures, Movies, Music and Library are not scanned by default, and a scan never walks into them from a parent folder, because macOS asks for permission to read most of them. To scan one, add that folder itself and grant access in Privacy & Security.
- Limits: a tool that uses a worktree without opening a shell or process inside it (for example an editor indexing it from elsewhere) is not detected as running; only the current user's processes are seen; items moved to the Trash free space only after you empty the Trash.
- The app is not sandboxed and is not on the App Store, because it has to run `git` and read your home folder.
- Submodules are checked too: a dirty submodule makes the worktree Keep, whatever its `ignore` setting. A worktree with submodules checked out is never removed; Clear Tree leaves it for you to remove by hand so no submodule work is lost.

## Command line

```sh
cleartree scan                      # table of worktrees and verdicts
cleartree scan --json               # the same, for scripts
cleartree scan --root ~/dev/myrepo  # limit to a folder (repeatable)
cleartree scan --no-github          # do not ask gh about pull requests

cleartree remove PATH...            # shows what would go, then asks y/N in a terminal
cleartree remove PATH... --yes      # no question; needed when there is no terminal to ask in
cleartree remove PATH... --rescue-untracked   # copy untracked files first
cleartree remove PATH... --force              # override Keep reasons (not hard blocks)
cleartree remove PATH... --delete-branch      # also delete the branch, only if merged
```

Exit codes: `0` done, `1` nothing removed (needs review, or declined), `2` blocked (main worktree or a running process).

The `cleartree` binary is also inside the app at `Clear Tree.app/Contents/Resources/cleartree`.

## Building from source

Command Line Tools are enough; Xcode is not required.

```sh
git clone https://github.com/akshtjain/clear-tree.git
cd clear-tree
scripts/test.sh                 # tests (wraps swift test for Command Line Tools)
swift run cleartree scan        # the command-line tool
scripts/build-app.sh 0.1.0      # dist/Clear Tree.app, universal, ad-hoc signed
scripts/make-dmg.sh 0.1.0       # dist/ClearTree-0.1.0.dmg and .zip
```

`scripts/build-app.sh` builds arm64 and x86_64 separately and joins them with `lipo`. Pushing a tag like `v0.1.0` runs the release workflow, which tests, builds and publishes the DMG and zip with their SHA-256 checksums.

## Privacy

No telemetry, no accounts. Clear Tree runs `git fetch` only when you click "Refresh from remote". During scans it runs `gh` by default (when it is installed and signed in) to check which pull requests were merged; turn that off in Settings or with `--no-github`. It also checks the GitHub Releases page once a day for a newer version, and that check can be turned off in Settings. Nothing else from your repositories is sent anywhere.

## License

MIT. See [LICENSE](LICENSE).
