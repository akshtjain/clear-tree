import ClearTreeCore
import Foundation

let usage = """
Usage: cleartree <command> [options]

Commands:
  scan [--json] [--root PATH]... [--no-github]
      List worktrees left behind by coding agents, with a verdict for each.
  remove PATH... [--rescue-untracked] [--force] [--delete-branch] [--yes] [--root PATH]... [--no-github]
      Remove worktrees. Their branches are kept unless --delete-branch is given
      and the branch is merged. --rescue-untracked copies new and worth-keeping
      ignored files to ~/ClearTree Rescue first.
  help         Show this text.
  --version    Print the version.

Exit codes: 0 done, 1 nothing removed (needs review, or declined), 2 blocked.
"""

func out(_ s: String) { FileHandle.standardOutput.write(Data((s + "\n").utf8)) }
func err(_ s: String) { FileHandle.standardError.write(Data((s + "\n").utf8)) }

func fail(_ message: String, code: Int32 = 1) -> Never {
    err("cleartree: \(message)")
    exit(code)
}

struct Args {
    var flags: Set<String> = []
    var roots: [String] = []
    var positional: [String] = []
}

func parse(_ items: [String], valueFlags: Set<String>, boolFlags: Set<String>) -> Args {
    var args = Args()
    var i = 0
    while i < items.count {
        let item = items[i]
        if item == "--" {
            args.positional.append(contentsOf: items[(i + 1)...])
            break
        }
        if valueFlags.contains(item) {
            guard i + 1 < items.count, !items[i + 1].hasPrefix("-") else { fail("\(item) needs a value") }
            args.roots.append(items[i + 1])
            i += 2
            continue
        }
        if boolFlags.contains(item) {
            args.flags.insert(item)
        } else if item.hasPrefix("-") {
            fail("unknown option \(item). Run cleartree help for usage.")
        } else {
            args.positional.append(item)
        }
        i += 1
    }
    return args
}

func resolved(_ path: String) -> URL {
    URL(fileURLWithPath: (path as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL
}

let home = FileManager.default.homeDirectoryForCurrentUser

func roots(explicit: [String], extra: [URL] = []) -> [URL] {
    if !explicit.isEmpty { return explicit.map(resolved) + extra }
    return AgentLocations.existingDefaultRoots(home: home) + extra
}

func measure(_ scanner: ClearTreeCore.Scanner, _ report: ScanReport) async -> [String: Int64] {
    let paths = report.reports.map(\.worktree.path) + report.orphans.map(\.path)
    var sizes: [String: Int64] = [:]
    for await (url, bytes) in scanner.sizes(for: paths) { sizes[url.path] = bytes }
    return sizes
}

func runScan(_ items: [String]) async -> Int32 {
    let args = parse(items, valueFlags: ["--root"], boolFlags: ["--json", "--no-github"])
    if let extra = args.positional.first { fail("unexpected argument \(extra)") }
    let options = ScanOptions(home: home, roots: roots(explicit: args.roots), useGitHub: !args.flags.contains("--no-github"),
                              includeAgentFolders: args.roots.isEmpty)
    let scanner = ClearTreeCore.Scanner(options: options)
    let report = await scanner.scan()
    let json = args.flags.contains("--json")
    guard report.gitAvailable || json else { fail("git was not found. Install the Command Line Tools with xcode-select --install.") }
    let sizes = await measure(scanner, report)

    if json {
        guard let data = try? CLIJSON.encode(report, sizes: sizes) else { fail("could not encode the scan") }
        FileHandle.standardOutput.write(data)
        out("")
        return 0
    }

    if report.reports.isEmpty && report.orphans.isEmpty {
        out("No worktrees left by coding agents were found.")
        return 0
    }
    let grouped = Dictionary(grouping: report.reports, by: { $0.worktree.repo.url.path })
    for key in grouped.keys.sorted() {
        let rows = grouped[key] ?? []
        guard let repo = rows.first?.worktree.repo else { continue }
        out("\(repo.name) (\(repo.url.path)) — \(rows.count) \(rows.count == 1 ? "worktree" : "worktrees")")
        out("  " + CLIFormat.header())
        for r in rows {
            out("  " + CLIFormat.row(r, size: sizes[r.worktree.path.path], now: report.scannedAt))
        }
        out("")
    }
    if !report.orphans.isEmpty {
        out("Leftover folders")
        for o in report.orphans {
            let kind: String
            switch o.kind {
            case .unregisteredFolder: kind = "git does not list this folder"
            case .emptyShell: kind = "only agent bookkeeping files"
            case .prunableEntry: kind = "git entry whose folder is gone"
            }
            let size = sizes[o.path.path].map(CLIFormat.bytes) ?? "-"
            out("  \(o.agent.displayName)  \(size)  \(o.path.path)  \(kind)")
        }
    }
    return 0
}

func describe(_ error: RemovalError) -> String {
    switch error {
    case .hardBlocked(let r): r.text
    case .needsOverride(let rs): rs.map(\.text).joined(separator: "; ")
    case .locked: "This worktree is locked"
    case .gitFailed(let m): "git failed: \(m)"
    case .cannotCheckProcesses: "Clear Tree could not check which programs are running, so nothing was removed"
    case .notAnOrphan: "This folder is not a leftover"
    }
}

func runRemove(_ items: [String]) async -> Int32 {
    let args = parse(items, valueFlags: ["--root"],
                     boolFlags: ["--rescue-untracked", "--force", "--delete-branch", "--yes", "--no-github"])
    guard !args.positional.isEmpty else { fail("remove needs at least one PATH") }
    let targets = args.positional.map(resolved)
    let options = ScanOptions(home: home, roots: roots(explicit: args.roots, extra: targets),
                              useGitHub: !args.flags.contains("--no-github"),
                              includeAgentFolders: args.roots.isEmpty)
    let scanner = ClearTreeCore.Scanner(options: options)
    let scan = await scanner.scan()
    guard scan.gitAvailable else { fail("git was not found. Install the Command Line Tools with xcode-select --install.") }
    func report(for target: URL, in scan: ScanReport) -> WorktreeReport? {
        scan.reports.first { $0.worktree.path.resolvingSymlinksInPath().standardizedFileURL == target }
    }

    // A target outside the roots: look in the repository its own .git file names.
    var reports: [URL: WorktreeReport] = [:]
    for target in targets {
        if let r = report(for: target, in: scan) {
            reports[target] = r
        } else if let repo = Discovery.ownRepository(of: target) {
            let own = ScanOptions(home: home, roots: [repo], useGitHub: !args.flags.contains("--no-github"),
                                  includeAgentFolders: false)
            reports[target] = report(for: target, in: await ClearTreeCore.Scanner(options: own).scan())
        }
    }

    let force = args.flags.contains("--force")
    var worst: Int32 = 0
    var plan: [WorktreeReport] = []
    for (raw, target) in zip(args.positional, targets) {
        guard let report = reports[target] else {
            err("cleartree: \(raw) is not a worktree Clear Tree knows about")
            worst = max(worst, 1)
            continue
        }
        let reasons = report.assessment.reasons
        out("\(report.worktree.path.path)  \(report.assessment.verdict.rawValue.uppercased())")
        for r in reasons { out("  - \(r.text)") }
        if let blocker = reasons.first(where: \.isHardBlock) {
            err("cleartree: not removed. \(blocker.text)")
            worst = max(worst, 2)
            continue
        }
        if report.assessment.verdict == .keep && !force {
            err("cleartree: not removed. Run again with --force to remove it anyway.")
            worst = max(worst, 1)
            continue
        }
        let branchNote = args.flags.contains("--delete-branch") ? "Branch is deleted if it is merged" : "Branch is kept"
        out("  \(branchNote)")
        plan.append(report)
    }
    if plan.isEmpty { return worst }

    if !args.flags.contains("--yes") {
        guard isatty(0) != 0 else {
            err("cleartree: nothing removed. Run again with --yes to confirm.")
            return max(worst, 1)
        }
        FileHandle.standardOutput.write(Data("Remove \(plan.count) worktree\(plan.count == 1 ? "" : "s")? [y/N] ".utf8))
        let answer = (readLine() ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        guard answer == "y" || answer == "yes" else {
            out("Nothing removed.")
            return max(worst, 1)
        }
    }

    let remover = Remover(home: home, prLookup: args.flags.contains("--no-github") ? NoLookup() : GhPullRequestLookup())
    let removal = RemovalOptions(rescueUntracked: args.flags.contains("--rescue-untracked"),
                                 allowOverride: force, deleteMergedBranch: args.flags.contains("--delete-branch"),
                                 unlock: force)
    for report in plan {
        do {
            let outcome = try await remover.remove(report, options: removal)
            out("Removed \(outcome.path.path)")
            if let rescued = outcome.rescuedTo { out("Rescued files to \(rescued.path)") }
            if outcome.branchDeleted { out("Deleted merged branch") }
        } catch let e as RemovalError {
            var hint = ""
            if case .needsOverride = e { hint = ". Use --rescue-untracked to keep those files, or --force to remove anyway" }
            err("cleartree: \(report.worktree.path.path) not removed. \(describe(e))\(hint)")
            if case .hardBlocked = e { worst = max(worst, 2) } else { worst = max(worst, 1) }
        } catch {
            err("cleartree: \(report.worktree.path.path) not removed. \(error)")
            worst = max(worst, 1)
        }
    }
    return worst
}

struct NoLookup: PullRequestLookup {
    func mergedHeadSHAs(repo: URL, branch: String) async -> [String]? { nil }
}

let argv = Array(CommandLine.arguments.dropFirst())
guard let command = argv.first else {
    out(usage)
    exit(0)
}
let rest = Array(argv.dropFirst())
switch command {
case "--version", "-v", "version": out("cleartree \(ClearTreeVersion)"); exit(0)
case "help", "--help", "-h": out(usage); exit(0)
case "scan": exit(await runScan(rest))
case "remove": exit(await runRemove(rest))
default: fail("unknown command \(command). Run cleartree help for usage.")
}
