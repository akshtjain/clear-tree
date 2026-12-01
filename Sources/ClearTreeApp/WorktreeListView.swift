import Foundation
import SwiftUI
import ClearTreeCore

// MARK: Shared display helpers

extension AppModel {
    /// Every row the app lists, main checkouts included.
    var allReports: [WorktreeReport] { report?.reports ?? [] }

    /// Worktrees that could be cleared: everything but each repository's main checkout,
    /// which is the repository itself. Counts, totals and selection use these.
    var worktreeReports: [WorktreeReport] { allReports.filter { !$0.worktree.isMain } }

    /// Rows of one repository, or of all of them when `scope` is nil, main checkouts included.
    func reports(in scope: URL?) -> [WorktreeReport] {
        guard let scope else { return allReports }
        return allReports.filter { $0.worktree.repo.url.standardizedFileURL == scope }
    }

    func size(of report: WorktreeReport) -> Int64? {
        sizes[report.worktree.path.standardizedFileURL]
    }

    /// Total of the sizes measured so far.
    func totalSize(of reports: [WorktreeReport]) -> Int64 {
        reports.reduce(0) { $0 + (size(of: $1) ?? 0) }
    }
}

extension WorktreeReport {
    var id: URL { worktree.path.standardizedFileURL }
    var name: String { worktree.path.lastPathComponent }
    var hardBlock: Reason? { assessment.reasons.first(where: \.isHardBlock) }
    var isMain: Bool { worktree.isMain }
    /// Reasons that hold the worktree back (Keep and Review).
    var concerns: [Reason] { assessment.reasons.filter { !$0.isReassurance } }
    /// Reasons that show the work is saved elsewhere.
    var reassurances: [Reason] { assessment.reasons.filter(\.isReassurance) }
}

extension Reason {
    var isReassurance: Bool {
        switch self {
        case .mergedIntoDefault, .mergedPullRequest, .onRemoteBranch: true
        default: false
        }
    }
}

extension URL {
    /// The path with the home folder shown as `~`.
    var displayPath: String { (path as NSString).abbreviatingWithTildeInPath }
}

enum Display {
    static func activity(_ date: Date?) -> String {
        guard let date else { return "–" }
        let ago = CLIFormat.ago(date, now: Date())
        return ago == "now" ? "Just now" : "\(ago) ago"
    }

    static func size(_ bytes: Int64?) -> String {
        bytes.map(CLIFormat.bytes) ?? "…"
    }

    static func count(_ n: Int, _ singular: String, _ plural: String) -> String {
        "\(n) \(n == 1 ? singular : plural)"
    }
}

extension Verdict {
    var title: String {
        switch self {
        case .safe: "Safe"
        case .review: "Review"
        case .keep: "Keep"
        }
    }

    var symbol: String {
        switch self {
        case .safe: "checkmark.circle"
        case .review: "exclamationmark.circle"
        case .keep: "lock"
        }
    }

    var color: Color {
        switch self {
        case .safe: .green
        case .review: .orange
        case .keep: .red
        }
    }
}

/// The verdict as a coloured chip with a symbol, so colour isn't the only signal.
struct VerdictChip: View {
    let verdict: Verdict
    var large = false

    var body: some View {
        Label(verdict.title, systemImage: verdict.symbol)
            .font(large ? .body.weight(.semibold) : .callout.weight(.medium))
            .foregroundStyle(verdict.color)
            .padding(.horizontal, large ? 10 : 7)
            .padding(.vertical, large ? 4 : 2)
            .background(verdict.color.opacity(0.14), in: Capsule())
            .accessibilityLabel("Verdict: \(verdict.title)")
    }
}

// MARK: List

/// One table row with sortable keys.
struct WorktreeRow: Identifiable {
    let report: WorktreeReport
    let size: Int64?

    var id: URL { report.id }
    var name: String { report.name }
    var agent: String { report.worktree.agent.displayName }
    var isMain: Bool { report.isMain }
    /// The main checkout's size counts its worktrees too and frees nothing, so it isn't shown.
    var shownSize: Int64? { isMain ? nil : size }
    var sizeKey: Int64 { shownSize ?? -1 }
    var activityKey: Date { report.facts.lastActivity ?? .distantPast }
    var verdict: Verdict { report.assessment.verdict }
}

struct WorktreeListView: View {
    @Environment(AppModel.self) private var model
    /// The repository shown, or nil for every repository.
    let scope: URL?
    @Binding var focused: URL?
    @Binding var deleteRequest: DeleteRequest?

    @State private var sortOrder = [KeyPathComparator(\WorktreeRow.sizeKey, order: .reverse)]
    @State private var showInspector = true

    private var scoped: [WorktreeReport] { model.reports(in: scope) }
    private var clearable: [WorktreeReport] { scoped.filter { !$0.isMain } }

    /// Nothing at all to clear: no worktrees besides main checkouts, and no leftovers.
    private var nothingToClear: Bool {
        scope == nil ? clearable.isEmpty && (model.report?.orphans.isEmpty ?? true) : scoped.isEmpty
    }

    private var visible: [WorktreeReport] {
        scoped.filter {
            (model.filterAgent == nil || $0.worktree.agent == model.filterAgent)
                && (model.filterVerdict == nil || $0.assessment.verdict == model.filterVerdict)
        }
    }

    private var rows: [WorktreeRow] {
        visible.map { WorktreeRow(report: $0, size: model.size(of: $0)) }.sorted(using: sortOrder)
    }

    private var safeInView: Set<URL> { Selection.allSafe(visible.filter { !$0.isMain }) }

    private var focusedReport: WorktreeReport? {
        guard let focused else { return nil }
        return model.allReports.first { $0.id == focused }
    }

    private var title: String {
        guard let scope else { return "All worktrees" }
        return scoped.first?.worktree.repo.name ?? scope.lastPathComponent
    }

    var body: some View {
        Group {
            if nothingToClear {
                ContentUnavailableView {
                    Label("Nothing to clear", systemImage: "checkmark.circle")
                } description: {
                    Text("Coding agents haven't left any worktrees in the folders Clear Tree checks.")
                } actions: {
                    SettingsLink { Text("Choose folders…") }
                }
            } else if visible.isEmpty {
                ContentUnavailableView {
                    Label("No worktrees match these filters", systemImage: "line.3.horizontal.decrease.circle")
                } actions: {
                    Button("Show all") {
                        model.filterAgent = nil
                        model.filterVerdict = nil
                    }
                }
            } else {
                table
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle(title)
        .navigationSubtitle("\(Display.count(clearable.count, "worktree", "worktrees")) · \(CLIFormat.bytes(model.totalSize(of: clearable)))")
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !nothingToClear { StatusBar(deleteRequest: $deleteRequest) }
        }
        .inspector(isPresented: nothingToClear ? .constant(false) : $showInspector) {
            Group {
                if let report = focusedReport {
                    WorktreeDetailView(report: report, size: model.size(of: report)) {
                        deleteRequest = DeleteRequest(reports: [report], single: true)
                    }
                } else {
                    ContentUnavailableView("No worktree selected", systemImage: "sidebar.right",
                                           description: Text("Choose a worktree to see why it's Safe, Review or Keep."))
                }
            }
            .inspectorColumnWidth(min: 250, ideal: 300, max: 460)
        }
        .toolbar { listToolbar }
    }

    private var table: some View {
        Table(rows, selection: $focused, sortOrder: $sortOrder) {
            TableColumn("") { row in
                // The main checkout is the repository itself: nothing to tick.
                if !row.isMain { checkbox(for: row.report) }
            }
            .width(22)
            TableColumn("Name", value: \.name) { row in
                VStack(alignment: .leading, spacing: 1) {
                    Text(row.name)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if scope == nil {
                        Text(row.report.worktree.repo.name)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .opacity(row.isMain ? 0.55 : 1)
                .help(row.report.worktree.path.displayPath)
            }
            .width(min: 140, ideal: 220)
            TableColumn("Verdict", value: \.verdict) { row in
                if row.isMain {
                    Label("Main checkout", systemImage: "house")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    VerdictChip(verdict: row.verdict)
                }
            }
            .width(min: 84, ideal: 110)
            TableColumn("Size", value: \.sizeKey) { row in
                Text(row.isMain ? "–" : Display.size(row.size))
                    .monospacedDigit()
                    .foregroundStyle(row.shownSize == nil ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(min: 64, ideal: 72)
            TableColumn("Last activity", value: \.activityKey) { row in
                Text(Display.activity(row.report.facts.lastActivity))
                    .monospacedDigit()
                    .opacity(row.isMain ? 0.55 : 1)
            }
            .width(min: 70, ideal: 88)
            TableColumn("Agent", value: \.agent) { row in
                Text(row.isMain ? "–" : row.agent)
                    .lineLimit(1)
                    .opacity(row.isMain ? 0.55 : 1)
            }
            .width(min: 70, ideal: 95)
        }
    }

    @ViewBuilder private func checkbox(for report: WorktreeReport) -> some View {
        let selectable = isBulkSelectable(report)
        Toggle("", isOn: Binding(
            get: { model.selection.paths.contains(report.id) },
            set: { on in
                if on { model.selection.paths.insert(report.id) } else { model.selection.paths.remove(report.id) }
            }))
            .toggleStyle(.checkbox)
            .labelsHidden()
            .disabled(!selectable)
            .accessibilityLabel("Select \(report.name)")
            // A disabled control shows no tooltip of its own, so the explanation sits on its container.
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
            .help(selectable ? "" : "Keep: \(report.concerns.first?.text ?? "Clear Tree keeps this one")")
    }

    @ToolbarContentBuilder private var listToolbar: some ToolbarContent {
        @Bindable var model = model
        ToolbarItemGroup(placement: .primaryAction) {
            Menu {
                Picker("Agent", selection: $model.filterAgent) {
                    Text("All agents").tag(Agent?.none)
                    ForEach([Agent.claudeCode, .cursor, .codex, .other], id: \.self) { agent in
                        Text(agent.displayName).tag(Agent?.some(agent))
                    }
                }
                Picker("Verdict", selection: $model.filterVerdict) {
                    Text("All verdicts").tag(Verdict?.none)
                    ForEach([Verdict.safe, .review, .keep], id: \.self) { verdict in
                        Label(verdict.title, systemImage: verdict.symbol).tag(Verdict?.some(verdict))
                    }
                }
            } label: {
                Label("Filter", systemImage: model.filterAgent == nil && model.filterVerdict == nil
                      ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
            }
            .help("Show only some agents or verdicts")

            Button("Select all Safe (\(safeInView.count))") {
                model.selection.paths.formUnion(safeInView)
            }
            .disabled(safeInView.isEmpty)
            .help("Tick every worktree marked Safe in this list")

            Button {
                showInspector.toggle()
            } label: {
                Label("Details", systemImage: "sidebar.right")
            }
            .help(showInspector ? "Hide details" : "Show details")
        }
    }
}
