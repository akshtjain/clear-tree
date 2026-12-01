import AppKit
import SwiftUI
import ClearTreeCore

@main
struct ClearTreeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var model = AppModel()

    var body: some Scene {
        Window("Clear Tree", id: "main") {
            RootView()
                .environment(model)
                .frame(minWidth: 1000, minHeight: 560)
        }
        .defaultSize(width: 1240, height: 760)
        .commands {
            CommandGroup(after: .newItem) {
                Button("Refresh") { Task { await model.scan() } }
                    .keyboardShortcut("r")
                    .disabled(model.isScanning)
            }
        }

        Settings {
            SettingsView()
                .environment(model)
        }
    }
}

/// Run from the terminal as a SwiftPM executable, the app would otherwise start
/// without a Dock icon or focus.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

/// What the sidebar can show in the main area.
enum SidebarItem: Hashable {
    case allWorktrees
    case repo(URL)
    case leftovers
    case cache(String)
}

/// A request to open the delete sheet for one or more worktrees.
struct DeleteRequest: Identifiable {
    let id = UUID()
    let reports: [WorktreeReport]
    /// Opened from the detail pane for one item, so a Keep item may be confirmed on its own.
    let single: Bool
}

/// One failed removal, ready to show.
struct RemovalFailure: Identifiable {
    let id = UUID()
    let name: String
    let message: String
}

struct RootView: View {
    @Environment(AppModel.self) private var model
    @State private var sidebar: SidebarItem? = .allWorktrees
    @State private var caches = CacheList()
    @State private var focused: URL?
    @State private var deleteRequest: DeleteRequest?
    @State private var failures: [RemovalFailure] = []
    @State private var showFetchErrors = false

    var body: some View {
        NavigationSplitView {
            SidebarView(selection: $sidebar, caches: caches)
                .navigationSplitViewColumnWidth(min: 200, ideal: 240, max: 320)
        } detail: {
            VStack(spacing: 0) {
                banner
                detail
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .toolbar { globalToolbar }
        .task {
            await model.scan()
            await caches.load()
        }
        .task { await model.checkForUpdatesIfDue() }
        .sheet(item: $deleteRequest) { request in
            DeleteSheet(request: request) { results in finish(results) }
                .environment(model)
        }
        .alert(failureTitle, isPresented: Binding(get: { !failures.isEmpty },
                                                  set: { if !$0 { failures = [] } })) {
            Button("OK") { failures = [] }
        } message: {
            Text(failureMessage)
        }
        .alert("Some repositories couldn't be fetched", isPresented: $showFetchErrors) {
            Button("OK") { model.lastErrors = [] }
        } message: {
            Text("Clear Tree used what it already knew for these:\n" + model.lastErrors.joined(separator: "\n"))
        }
    }

    // MARK: Detail

    @ViewBuilder private var detail: some View {
        if let report = model.report, !report.gitAvailable {
            ContentUnavailableView {
                Label("Git isn't installed", systemImage: "exclamationmark.triangle")
            } description: {
                Text("Clear Tree needs git. Install Apple's Command Line Tools with `xcode-select --install`, then reopen Clear Tree.")
            }
        } else if model.report == nil {
            ProgressView("Looking for worktrees…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            switch sidebar ?? .allWorktrees {
            case .allWorktrees:
                WorktreeListView(scope: nil, focused: $focused, deleteRequest: $deleteRequest)
            case .repo(let url):
                WorktreeListView(scope: url, focused: $focused, deleteRequest: $deleteRequest)
            case .leftovers:
                LeftoversView(onFailures: { failures = $0 })
            case .cache(let id):
                if let entry = caches.entries.first(where: { $0.id == id }) {
                    CacheDetailView(entry: entry, caches: caches)
                } else {
                    ContentUnavailableView("This cache is gone", systemImage: "folder.badge.questionmark")
                }
            }
        }
    }

    @ViewBuilder private var banner: some View {
        if let update = model.availableUpdate {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                    Text("Version \(update.version) is available")
                        .font(.headline)
                    Button("Download") { NSWorkspace.shared.open(update.url) }
                        .controlSize(.small)
                    Spacer()
                    Button {
                        model.dismissUpdate()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            .background(.bar)
        }
        if let freed = model.lastFreed {
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    // A tiny delete can measure as nothing; "Freed 0 B" reads like a failure.
                    // Moving to the Trash frees nothing until the Trash is emptied.
                    Text(model.lastMovedToTrash ? "Moved to the Trash. Empty the Trash to get the space back, and look inside first."
                         : freed > 0 ? "Freed \(CLIFormat.bytes(freed))" : "Done")
                        .font(.headline)
                    if !model.lastRescued.isEmpty {
                        Text("The files you kept are in ClearTree Rescue in your home folder.")
                            .foregroundStyle(.secondary)
                        Button("Show") {
                            NSWorkspace.shared.activateFileViewerSelecting(model.lastRescued)
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                    Button {
                        model.dismissFreed()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .buttonStyle(.borderless)
                    .help("Dismiss")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                Divider()
            }
            .background(.bar)
        }
    }

    // MARK: Toolbar

    @ToolbarContentBuilder private var globalToolbar: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Text("\(CLIFormat.bytes(model.freeBytes)) free of \(CLIFormat.bytes(model.totalBytes))")
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .help("Free space on your startup disk")
        }
        ToolbarItemGroup(placement: .primaryAction) {
            if model.isScanning {
                ProgressView()
                    .controlSize(.small)
            }
            Button {
                Task {
                    await model.scan()
                    await caches.load()
                }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .help("Scan again")
            .disabled(model.isScanning)
            Button {
                Task {
                    await model.refreshFromRemote()
                    showFetchErrors = !model.lastErrors.isEmpty
                }
            } label: {
                Label("Refresh from remote", systemImage: "icloud.and.arrow.down")
            }
            .help("Fetch every repository with git fetch, then scan again")
            .disabled(model.isScanning)
        }
    }

    // MARK: Results

    private func finish(_ results: [(WorktreeReport, Result<RemovalOutcome, Error>)]) {
        failures = results.compactMap { (report, result) in
            guard case .failure(let error) = result else { return nil }
            return RemovalFailure(name: report.worktree.path.lastPathComponent,
                                  message: ErrorCopy.message(for: error))
        }
    }

    private var failureTitle: String {
        failures.count == 1
            ? "Clear Tree didn't delete \(failures[0].name)"
            : "Clear Tree didn't delete \(failures.count) items"
    }

    private var failureMessage: String {
        failures.count == 1
            ? failures[0].message
            : failures.map { "\($0.name): \($0.message)" }.joined(separator: "\n\n")
    }
}
