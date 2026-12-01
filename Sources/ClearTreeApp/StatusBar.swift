import SwiftUI
import ClearTreeCore

/// Bottom bar: what is ticked, what it frees, and the bulk delete button.
struct StatusBar: View {
    @Environment(AppModel.self) private var model
    @Binding var deleteRequest: DeleteRequest?

    /// Ticked worktrees in every repository, never Keep ones.
    private var selected: [WorktreeReport] {
        model.worktreeReports.filter { model.selection.paths.contains($0.id) && isBulkSelectable($0) }
    }

    var body: some View {
        let items = selected
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if items.isEmpty {
                    Text("Tick the worktrees you want to delete")
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                } else {
                    Text("\(items.count) selected · frees about \(CLIFormat.bytes(model.totalSize(of: items)))")
                        .monospacedDigit()
                        .lineLimit(1)
                        .layoutPriority(1)
                    Button("Clear selection") { model.selection.paths.removeAll() }
                        .buttonStyle(.link)
                }
                Spacer()
                Button(items.count == 1 ? "Delete 1 worktree…" : "Delete \(items.count) worktrees…") {
                    deleteRequest = DeleteRequest(reports: items, single: false)
                }
                .disabled(items.isEmpty || model.isScanning)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }
}
