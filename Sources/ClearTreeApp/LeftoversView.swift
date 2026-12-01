import AppKit
import SwiftUI
import ClearTreeCore

/// Folders agents left behind that git no longer tracks, and git entries whose folder is gone.
struct LeftoversView: View {
    @Environment(AppModel.self) private var model
    let onFailures: ([RemovalFailure]) -> Void

    @State private var sizes: [URL: Int64] = [:]
    /// Folders whose `.git` file points at a repository that isn't there, read once per list.
    @State private var staleGitlinks: Set<URL> = []
    @State private var pending: [Orphan] = []
    @State private var isWorking = false

    private var orphans: [Orphan] { model.report?.orphans ?? [] }

    var body: some View {
        List {
            Section {
                ForEach(orphans, id: \.path) { orphan in
                    row(orphan)
                }
            } header: {
                Text("Folders agents left behind that git no longer tracks. They go to the Trash, so you can still get them back.")
                    .font(.callout)
                    .textCase(nil)
                    .padding(.bottom, 4)
            }
        }
        .navigationTitle("Leftovers")
        .navigationSubtitle(Display.count(orphans.count, "item", "items"))
        .overlay {
            if orphans.isEmpty {
                ContentUnavailableView("No leftovers", systemImage: "checkmark.circle",
                                       description: Text("Every folder Clear Tree found belongs to a worktree git knows about."))
            }
        }
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Clear all (\(orphans.count))") { pending = orphans }
                    .disabled(orphans.isEmpty || isWorking)
                    .help("Move every leftover folder to the Trash and tidy git's list of missing ones")
            }
        }
        .confirmationDialog(dialogTitle, isPresented: Binding(get: { !pending.isEmpty },
                                                             set: { if !$0 { pending = [] } })) {
            Button(pending.allSatisfy { $0.kind == .prunableEntry } ? "Tidy" : "Move to Trash",
                   role: .destructive) { remove(pending) }
        } message: {
            Text(dialogMessage)
        }
        .task(id: orphans.map(\.path)) {
            staleGitlinks = Set(orphans.filter(Self.isStaleGitlink).map(\.path))
            await measure()
        }
    }

    private func row(_ orphan: Orphan) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: orphan.kind == .prunableEntry ? "questionmark.folder" : "folder")
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(orphan.path.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(description(of: orphan))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                if staleGitlinks.contains(orphan.path) {
                    Text("If this repository lives on a drive that isn't connected, connect it and scan again first.")
                        .font(.callout)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(orphan.path.displayPath)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
            }
            Spacer()
            if orphan.kind != .prunableEntry {
                Text(Display.size(sizes[orphan.path.standardizedFileURL]))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            Text(orphan.agent.displayName)
                .foregroundStyle(.secondary)
                .frame(minWidth: 80, alignment: .trailing)
            if orphan.kind == .prunableEntry {
                Button("Tidy…") { pending = [orphan] }
                    .disabled(isWorking)
            } else {
                Button("Move to Trash…") { pending = [orphan] }
                    .disabled(isWorking)
            }
        }
        .padding(.vertical, 4)
        .contextMenu {
            if orphan.kind != .prunableEntry {
                Button("Reveal in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([orphan.path])
                }
            }
        }
    }

    private func description(of orphan: Orphan) -> String {
        let repo = orphan.repo.map { " Repository: \($0.name)." } ?? ""
        switch orphan.kind {
        case .unregisteredFolder:
            return "A worktree folder git no longer lists." + repo
        case .emptyShell:
            return "Holds only the agent's own bookkeeping files." + repo
        case .prunableEntry:
            return "Git still lists this worktree, but its folder is gone." + repo
        }
    }

    /// A folder whose `.git` file points at a repository that isn't there.
    private static func isStaleGitlink(_ orphan: Orphan) -> Bool {
        guard orphan.kind == .unregisteredFolder else { return false }
        var isDir: ObjCBool = false
        let link = orphan.path.appendingPathComponent(".git")
        return FileManager.default.fileExists(atPath: link.path, isDirectory: &isDir) && !isDir.boolValue
    }

    private var dialogTitle: String {
        if pending.count == 1, let o = pending.first {
            return o.kind == .prunableEntry ? "Tidy git's list for \(o.path.lastPathComponent)?"
                                            : "Move \(o.path.lastPathComponent) to the Trash?"
        }
        return "Clear \(pending.count) leftovers?"
    }

    private var dialogMessage: String {
        let pruneNote = "Pruning also forgets other worktrees whose folders are missing, including ones on drives that aren't connected."
        if pending.allSatisfy({ $0.kind == .prunableEntry }) {
            return "The folder is already gone. This only removes git's record of it (git worktree prune). " + pruneNote
        }
        if pending.contains(where: { $0.kind == .prunableEntry }) {
            return "Folders go to the Trash, so you can still get them back. Entries whose folder is gone are removed from git's list. " + pruneNote
        }
        return "Folders go to the Trash, so you can still get them back."
    }

    private func measure() async {
        for orphan in orphans where orphan.kind != .prunableEntry {
            let url = orphan.path
            sizes[url.standardizedFileURL] = await Task.detached(priority: .utility) { Sizer.allocatedBytes(of: url) }.value
        }
    }

    private func remove(_ items: [Orphan]) {
        pending = []
        isWorking = true
        Task {
            let results = await model.deleteOrphans(items)
            isWorking = false
            let failures = zip(items, results).compactMap { orphan, result -> RemovalFailure? in
                guard case .failure(let error) = result else { return nil }
                return RemovalFailure(name: orphan.path.lastPathComponent, message: ErrorCopy.message(for: error))
            }
            if !failures.isEmpty { onFailures(failures) }
        }
    }
}
