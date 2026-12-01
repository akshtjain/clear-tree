import AppKit
import SwiftUI
import ClearTreeCore

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @State private var chosen: Set<URL> = []
    @State private var denied: Set<URL> = []

    static let permissionNote = "macOS will ask for permission to read this folder. If scanning it fails, allow Clear Tree in System Settings → Privacy & Security → Full Disk Access."

    var body: some View {
        @Bindable var model = model
        Form {
            Section {
                List(selection: $chosen) {
                    ForEach(model.roots, id: \.self) { root in
                        VStack(alignment: .leading, spacing: 2) {
                            Label(root.displayPath, systemImage: "folder")
                            if denied.contains(root) || isProtected(root) {
                                Text(Self.permissionNote)
                                    .font(.caption)
                                    .foregroundStyle(denied.contains(root) ? .orange : .secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .tag(root)
                    }
                }
                .listStyle(.bordered(alternatesRowBackgrounds: true))
                .frame(minHeight: 140)
                HStack(spacing: 0) {
                    Button { addFolders() } label: { Image(systemName: "plus") }
                        .help("Add a folder")
                    Button {
                        model.roots.removeAll { chosen.contains($0) }
                        chosen = []
                        rescan()
                    } label: { Image(systemName: "minus") }
                        .disabled(chosen.isEmpty)
                        .help("Stop checking the selected folders")
                }
                .buttonStyle(.borderless)
            } header: {
                Text("Folders to check")
            } footer: {
                Text("Clear Tree looks for repositories in these folders and in the places Claude Code, Cursor and Codex keep their worktrees.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section {
                Toggle("Ask GitHub about merged pull requests", isOn: $model.useGitHub)
                Text("Uses the gh command, if you have it signed in, to tell when a squashed or rebased branch was merged.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Check for updates daily", isOn: $model.checkForUpdates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .frame(minHeight: 420)
        .onAppear { checkAccess() }
        .onChange(of: model.report?.scannedAt) { checkAccess() }
    }

    private var home: URL { FileManager.default.homeDirectoryForCurrentUser }

    /// Folders macOS guards with its own permission prompt.
    private func isProtected(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return ["Desktop", "Documents", "Downloads"].contains { name in
            let guarded = home.appendingPathComponent(name).path
            return path == guarded || path.hasPrefix(guarded + "/")
        }
    }

    /// Marks roots that can't be listed because macOS said "Operation not permitted".
    private func checkAccess() {
        denied = Set(model.roots.filter { root in
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: root.path)
                return false
            } catch let error as CocoaError {
                return error.code == .fileReadNoPermission
                    || (error.underlying as? POSIXError)?.code == .EPERM
            } catch {
                return false
            }
        })
    }

    private func addFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose folders where your repositories live."
        guard panel.runModal() == .OK else { return }
        let existing = Set(model.roots.map(\.standardizedFileURL))
        model.roots += panel.urls.filter { !existing.contains($0.standardizedFileURL) }
        rescan()
    }

    private func rescan() {
        checkAccess()
        Task { await model.scan() }
    }
}
