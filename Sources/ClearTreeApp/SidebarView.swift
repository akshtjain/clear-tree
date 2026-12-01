import SwiftUI
import ClearTreeCore

struct SidebarView: View {
    @Environment(AppModel.self) private var model
    @Binding var selection: SidebarItem?
    let caches: CacheList

    /// Every repository found, with the worktrees besides its main checkout.
    private var repos: [(url: URL, name: String, reports: [WorktreeReport])] {
        let grouped = Dictionary(grouping: model.allReports) { $0.worktree.repo.url.standardizedFileURL }
        return grouped
            .map { (url: $0.key, name: $0.value[0].worktree.repo.name, reports: $0.value.filter { !$0.isMain }) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        let all = model.worktreeReports
        let orphans = model.report?.orphans ?? []
        List(selection: $selection) {
            Section("Worktrees") {
                row("All worktrees", "square.stack.3d.up",
                    detail: "\(Display.count(all.count, "worktree", "worktrees")) · \(CLIFormat.bytes(model.totalSize(of: all)))")
                    .tag(SidebarItem.allWorktrees)
                ForEach(repos, id: \.url) { repo in
                    row(repo.name, "folder",
                        detail: "\(Display.count(repo.reports.count, "worktree", "worktrees")) · \(CLIFormat.bytes(model.totalSize(of: repo.reports)))")
                        .tag(SidebarItem.repo(repo.url))
                        .help(repo.url.path)
                }
                if !orphans.isEmpty {
                    row("Leftovers", "shippingbox",
                        detail: Display.count(orphans.count, "folder", "folders"))
                        .tag(SidebarItem.leftovers)
                }
            }
            let clearable = caches.entries.filter { !$0.doNotTouch }
            if !clearable.isEmpty {
                Section("Caches") {
                    ForEach(clearable, id: \.id) { entry in
                        row(entry.name, "archivebox",
                            detail: entry.measurable ? Display.size(caches.sizes[entry.id]) : "")
                            .tag(SidebarItem.cache(entry.id))
                    }
                }
            }
            let untouchable = caches.entries.filter(\.doNotTouch)
            if !untouchable.isEmpty {
                Section("Don't touch") {
                    ForEach(untouchable, id: \.id) { entry in
                        row(entry.name, "hand.raised", detail: Display.size(caches.sizes[entry.id]))
                            .tag(SidebarItem.cache(entry.id))
                    }
                }
            }
        }
        .listStyle(.sidebar)
    }

    private func row(_ title: String, _ symbol: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).lineLimit(1).truncationMode(.middle)
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        } icon: {
            Image(systemName: symbol)
        }
    }
}
