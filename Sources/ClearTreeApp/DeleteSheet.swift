import SwiftUI
import ClearTreeCore

/// Confirms a delete. Safe items go in one step; Review items need a second,
/// specific confirmation; a Keep item is only ever confirmed on its own.
struct DeleteSheet: View {
    let request: DeleteRequest
    let onFinish: ([(WorktreeReport, Result<RemovalOutcome, Error>)]) -> Void

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss

    private enum Step { case summary, review }
    @State private var step = Step.summary
    @State private var deleteMergedBranches = false
    @State private var rescue = true
    @State private var isWorking = false

    private var reports: [WorktreeReport] { request.reports }
    private var reviewItems: [WorktreeReport] { reports.filter { $0.assessment.verdict == .review } }
    /// Only reachable from the detail pane: bulk selection never holds a Keep item.
    private var keepItem: WorktreeReport? {
        guard request.single, let r = reports.first, r.assessment.verdict == .keep else { return nil }
        return r
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let report = reports.first, request.single, let block = report.hardBlock {
                blocked(report, block)
            } else if let report = keepItem {
                keep(report)
            } else if step == .review {
                reviewStep
            } else {
                summary
            }
        }
        .padding(20)
        .frame(width: 520)
        .frame(maxHeight: 640)
        .disabled(isWorking)
    }

    // MARK: Steps

    private func blocked(_ report: WorktreeReport, _ reason: Reason) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Clear Tree can't delete \(report.name)", systemImage: "hand.raised")
                .font(.title3.weight(.semibold))
            Text(ErrorCopy.hardBlock(reason))
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("OK") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func keep(_ report: WorktreeReport) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Delete \(report.name)?", systemImage: "lock")
                .font(.title3.weight(.semibold))
            Text("Clear Tree marked this worktree Keep because:")
            VStack(alignment: .leading, spacing: 4) {
                ForEach(report.concerns, id: \.self) { reason in
                    Text("• \(reason.text)")
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            looseFiles([report])
            branchNote
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(report.worktree.isLocked ? "Unlock and delete" : "I understand, delete", role: .destructive) {
                    perform([(report, keepOptions(report))])
                }
            }
            working
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(reports.count == 1 ? "Delete \(reports[0].name)?" : "Delete \(reports.count) worktrees?")
                .font(.title3.weight(.semibold))
            Text("These folders will be removed, about \(CLIFormat.bytes(model.totalSize(of: reports))) in all:")
            List(reports, id: \.id) { report in
                HStack {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(report.name).lineLimit(1).truncationMode(.middle)
                        Text(report.worktree.repo.name).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(Display.size(model.size(of: report))).monospacedDigit().foregroundStyle(.secondary)
                    VerdictChip(verdict: report.assessment.verdict)
                }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(minHeight: 80, idealHeight: CGFloat(min(reports.count, 6)) * 40)
            branchNote
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                if reviewItems.isEmpty {
                    Button(reports.count == 1 ? "Delete 1 worktree" : "Delete \(reports.count) worktrees",
                           role: .destructive) {
                        perform(reports.map { ($0, bulkOptions($0)) })
                    }
                } else {
                    Button("Continue…") { step = .review }
                        .keyboardShortcut(.defaultAction)
                }
            }
            working
        }
    }

    private var reviewStep: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label(reviewItems.count == 1 ? "One worktree needs a closer look"
                                         : "\(reviewItems.count) worktrees need a closer look",
                  systemImage: "exclamationmark.circle")
                .font(.title3.weight(.semibold))
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(reviewItems, id: \.id) { report in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(report.name).font(.headline)
                            ForEach(report.concerns, id: \.self) { reason in
                                Text("• \(reason.text)")
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            ForEach(report.untracked + report.precious, id: \.self) { file in
                                Text(file)
                                    .font(.callout.monospaced())
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 320)
            if reviewItems.contains(where: hasLooseFiles) {
                rescueToggle
            }
            HStack {
                Button("Back") { step = .summary }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Delete anyway", role: .destructive) {
                    perform(reports.map { ($0, bulkOptions($0)) })
                }
            }
            working
        }
    }

    // MARK: Pieces

    @ViewBuilder private func looseFiles(_ items: [WorktreeReport]) -> some View {
        let files = items.flatMap { $0.untracked + $0.precious }
        if !files.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Files git doesn't track:")
                ScrollView {
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(files, id: \.self) { file in
                            Text(file).font(.callout.monospaced()).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 140)
                rescueToggle
            }
        }
    }

    private var rescueToggle: some View {
        VStack(alignment: .leading, spacing: 2) {
            Toggle("Rescue them first", isOn: $rescue)
            Text("Copies these files to ClearTree Rescue in your home folder before deleting.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var branchNote: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(deleteMergedBranches
                 ? "Branches already merged are deleted. Other branches are kept, so you can check them out again."
                 : "Branches are kept, so you can check them out again.")
            Toggle("Also delete branches already merged", isOn: $deleteMergedBranches)
            Text("Clear Tree also tidies git's list of worktrees (git worktree prune).")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var working: some View {
        if isWorking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Deleting…").foregroundStyle(.secondary)
            }
        }
    }

    // MARK: Options

    private func hasLooseFiles(_ r: WorktreeReport) -> Bool {
        !r.untracked.isEmpty || !r.precious.isEmpty
            || r.facts.untrackedCount > 0 || r.facts.preciousIgnoredCount > 0
    }

    private func bulkOptions(_ r: WorktreeReport) -> RemovalOptions {
        let loose = r.assessment.verdict == .review && hasLooseFiles(r)
        return RemovalOptions(rescueUntracked: loose && rescue,
                              allowOverride: loose && !rescue,
                              deleteMergedBranch: deleteMergedBranches)
    }

    private func keepOptions(_ r: WorktreeReport) -> RemovalOptions {
        RemovalOptions(rescueUntracked: hasLooseFiles(r) && rescue,
                       allowOverride: true,
                       deleteMergedBranch: deleteMergedBranches,
                       unlock: r.worktree.isLocked)
    }

    private func perform(_ items: [(WorktreeReport, RemovalOptions)]) {
        isWorking = true
        Task {
            let results = await model.delete(items)
            isWorking = false
            dismiss()
            // Deleted paths drop out of the selection when the rescan lands.
            onFinish(Array(zip(items.map(\.0), results)))
        }
    }
}

/// Plain copy for every error a removal or cache clear can raise.
enum ErrorCopy {
    static func hardBlock(_ reason: Reason) -> String {
        if case .mainWorktree = reason {
            return "This is the main checkout of the repository. Clear Tree never deletes it."
        }
        return "\(reason.text). Clear Tree won't delete a worktree while it's in use."
    }

    static func message(for error: Error) -> String {
        switch error {
        case let e as RemovalError:
            switch e {
            case .hardBlocked(let reason):
                return hardBlock(reason)
            case .needsOverride(let reasons):
                return "Clear Tree didn't delete it because:\n"
                    + reasons.map { "• \($0.text)" }.joined(separator: "\n")
                    + "\nScan again to see what changed, then decide."
            case .locked:
                return "This worktree is locked. Open it on its own and choose Unlock and delete."
            case .gitFailed(let message):
                return message
            case .cannotCheckProcesses:
                return "Clear Tree couldn't check which programs are running, so it didn't delete anything. Try again in a moment."
            case .notAnOrphan:
                return "This folder belongs to a repository after all, so Clear Tree left it alone."
            }
        case let e as CacheClearFailed:
            let details = e.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return details.isEmpty ? "The tool reported an error but gave no details." : details
        case let e as CacheToolMissing:
            return "\(e.name) isn't installed, so Clear Tree can't clear its cache. You can delete the folder in Finder instead."
        default:
            return error.localizedDescription
        }
    }
}
