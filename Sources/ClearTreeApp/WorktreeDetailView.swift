import AppKit
import SwiftUI
import ClearTreeCore

/// The inspector for one worktree: its verdict, every reason, the files at stake, and actions.
struct WorktreeDetailView: View {
    let report: WorktreeReport
    let size: Int64?
    let onDelete: () -> Void

    private var verdict: Verdict { report.assessment.verdict }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                header
                reasons
                facts
                FileList(title: "Changed files", files: report.changed,
                         total: report.facts.changedCount)
                FileList(title: "New files not tracked by git", files: report.untracked,
                         total: report.facts.untrackedCount)
                FileList(title: "Ignored files worth keeping", files: report.precious,
                         total: report.facts.preciousIgnoredCount)
                actions
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(report.name)
                .font(.title3.weight(.semibold))
                .textSelection(.enabled)
                .lineLimit(3)
            Text(report.isMain ? report.worktree.repo.name
                               : "\(report.worktree.agent.displayName) · \(Display.size(size))")
                .foregroundStyle(.secondary)
            if report.isMain {
                Label("Main checkout", systemImage: "house")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.top, 2)
            } else {
                VerdictChip(verdict: verdict, large: true)
                    .padding(.top, 2)
            }
        }
    }

    @ViewBuilder private var reasons: some View {
        if report.isMain {
            Text("This is the repository itself. Clear Tree never deletes it.")
                .fixedSize(horizontal: false, vertical: true)
        } else {
            verdictReasons
        }
    }

    private var verdictReasons: some View {
        VStack(alignment: .leading, spacing: 6) {
            let concerns = report.concerns
            if !concerns.isEmpty {
                Text("\(verdict.title) because:")
                    .font(.headline)
                ForEach(concerns, id: \.self) { reason in
                    reasonRow(reason.text,
                              symbol: reason.isHardBlock ? "hand.raised.fill" : verdict.symbol,
                              color: reason.isHardBlock ? .red : verdict.color)
                }
            }
            if !report.reassurances.isEmpty {
                Text(concerns.isEmpty ? "\(verdict.title) because:" : "Already saved:")
                    .font(.headline)
                    .padding(.top, concerns.isEmpty ? 0 : 6)
                ForEach(report.reassurances, id: \.self) { reason in
                    reasonRow(reason.text, symbol: "checkmark.circle", color: .green)
                }
            }
        }
    }

    private func reasonRow(_ text: String, symbol: String, color: Color) -> some View {
        Label {
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(color)
        }
    }

    private var facts: some View {
        Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
            GridRow {
                Text("Branch").foregroundStyle(.secondary)
                Text(report.worktree.branch ?? "None (detached at \(String(report.worktree.head.prefix(7))))")
                    .textSelection(.enabled)
            }
            GridRow {
                Text("Repository").foregroundStyle(.secondary)
                Text(report.worktree.repo.name)
            }
            GridRow {
                Text("Last activity").foregroundStyle(.secondary)
                Text(report.facts.lastActivity.map {
                    $0.formatted(date: .abbreviated, time: .shortened)
                } ?? "Unknown")
            }
            GridRow {
                Text("Location").foregroundStyle(.secondary)
                Text(report.worktree.path.displayPath)
                    .textSelection(.enabled)
                    .font(.callout)
                    .lineLimit(4)
                    .truncationMode(.middle)
            }
        }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([report.worktree.path])
                } label: {
                    Label("Reveal in Finder", systemImage: "folder")
                }
                Button {
                    openInTerminal(report.worktree.path)
                } label: {
                    Label("Open in Terminal", systemImage: "terminal")
                }
            }
            if !report.isMain {
                Button(role: .destructive, action: onDelete) {
                    Label("Delete…", systemImage: "trash")
                }
            }
        }
    }
}

/// A collapsible list of file paths with a count; the scan keeps at most `listCap` names.
struct FileList: View {
    let title: String
    let files: [String]
    let total: Int
    @State private var expanded = true

    var body: some View {
        if total > 0 || !files.isEmpty {
            DisclosureGroup(isExpanded: $expanded) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(files, id: \.self) { file in
                        Text(file)
                            .font(.callout.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .help(file)
                    }
                    if total > files.count {
                        Text("and \(total - files.count) more")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                }
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            } label: {
                Text("\(title) (\(max(total, files.count)))")
                    .font(.headline)
            }
        }
    }
}

func openInTerminal(_ folder: URL) {
    guard let terminal = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") else { return }
    NSWorkspace.shared.open([folder], withApplicationAt: terminal,
                            configuration: NSWorkspace.OpenConfiguration())
}
