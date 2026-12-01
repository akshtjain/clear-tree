import AppKit
import SwiftUI
import ClearTreeCore

/// The caches present on this Mac and their sizes.
@Observable @MainActor
final class CacheList {
    var entries: [CacheEntry] = []
    var sizes: [String: Int64] = [:]

    private let home = FileManager.default.homeDirectoryForCurrentUser

    func load() async {
        entries = Caches.catalogue(home: home)
        sizes = [:]
        for entry in entries {
            let url = entry.path
            sizes[entry.id] = await Task.detached(priority: .utility) { Sizer.allocatedBytes(of: url) }.value
        }
    }

    func measure(_ entry: CacheEntry) async {
        let url = entry.path
        sizes[entry.id] = await Task.detached(priority: .utility) { Sizer.allocatedBytes(of: url) }.value
    }
}

/// One cache: what it holds, what clearing it costs, and how to clear it.
struct CacheDetailView: View {
    @Environment(AppModel.self) private var model
    let entry: CacheEntry
    let caches: CacheList

    @State private var confirmClear = false
    @State private var lockedBy: [ProcessCwd]?
    @State private var errorMessage: String?
    @State private var isClearing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.name)
                        .font(.title2.weight(.semibold))
                    Text(Display.size(caches.sizes[entry.id]))
                        .font(.title3)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Text(entry.explanation)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Text(entry.path.displayPath)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([entry.path])
                    }
                    .buttonStyle(.link)
                }
                Divider()
                action
            }
            .padding(24)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .navigationTitle(entry.name)
        .navigationSubtitle(entry.doNotTouch ? "Don't touch" : "Cache")
        .confirmationDialog("Clear the \(entry.name) cache?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { clear(force: false) }
        } message: {
            Text(entry.explanation)
        }
        .alert("\(entry.name) is in use", isPresented: Binding(get: { lockedBy != nil },
                                                              set: { if !$0 { lockedBy = nil } })) {
            Button("Clear anyway", role: .destructive) { clear(force: true) }
            Button("Cancel", role: .cancel) { lockedBy = nil }
        } message: {
            Text("These programs are using the cache: \(holderNames). Clearing it now could interrupt them.")
        }
        .alert("Clear Tree couldn't clear \(entry.name)", isPresented: Binding(get: { errorMessage != nil },
                                                                              set: { if !$0 { errorMessage = nil } })) {
            Button("OK") { errorMessage = nil }
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var holderNames: String {
        let names = (lockedBy ?? []).map { "\($0.name) (process \($0.pid))" }
        return ListFormatter.localizedString(byJoining: names)
    }

    @ViewBuilder private var action: some View {
        if entry.doNotTouch {
            Label("Clear Tree leaves this alone.", systemImage: "hand.raised")
                .foregroundStyle(.secondary)
        } else {
            switch entry.action {
            case .command(let command):
                clearButton(caption: "Runs \(command.joined(separator: " "))")
            case .trashContents:
                clearButton(caption: "Moves what's inside to the Trash, so you can still get it back.")
            case .trashFolder:
                clearButton(caption: "Moves the folder to the Trash, so you can still get it back.")
            case .manual(let instructions):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Clear Tree doesn't clear this one for you. To do it yourself:")
                    HStack(alignment: .firstTextBaseline) {
                        Text(instructions)
                            .font(.callout.monospaced())
                            .textSelection(.enabled)
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(instructions, forType: .string)
                        } label: {
                            Label("Copy", systemImage: "doc.on.doc")
                        }
                    }
                }
            case .none:
                EmptyView()
            }
        }
    }

    private func clearButton(caption: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Button("Clear…") { confirmClear = true }
                    .disabled(isClearing)
                if isClearing {
                    ProgressView().controlSize(.small)
                    Text("Clearing…").foregroundStyle(.secondary)
                }
            }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func clear(force: Bool) {
        lockedBy = nil
        isClearing = true
        Task {
            let before = DiskSpace.freeBytes(for: FileManager.default.homeDirectoryForCurrentUser)
            do {
                try await model.clear(entry, force: force)
                let after = DiskSpace.freeBytes(for: FileManager.default.homeDirectoryForCurrentUser)
                model.lastFreed = max(0, after - before)
            } catch let locked as CacheLocked {
                lockedBy = locked.holders
            } catch {
                errorMessage = ErrorCopy.message(for: error)
            }
            await caches.measure(entry)
            isClearing = false
        }
    }
}
