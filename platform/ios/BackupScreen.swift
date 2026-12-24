//
// BackupScreen.swift
//
// Backup and restore (see frontend/ui/nativebackup.lua).
//

import SwiftUI
import UniformTypeIdentifiers

private struct BackupSnapshot: Decodable {
    struct Found: Decodable, Equatable {
        var created: Double
        var device: String?
        var books: Int
        var pick: Int
    }
    struct State: Decodable {
        /// A new backup, and how many have been made.
        var file: String?
        var made: Int?
        /// A backup picked to restore from.
        var found: Found?
        var restored: Bool?
        /// not_backup, too_new, write, restore
        var error: String?
        var reason: String?
    }
    var state: State
}

@MainActor
@Observable
private final class BackupModel {
    var state: BackupSnapshot.State?
    var isBusy = false
}

@MainActor
final class BackupScreen: NativeScreen {
    static let shared = BackupScreen()
    let name = "backup"
    private let model = BackupModel()
    var style: NativeScreenStyle { .sheet(detents: [.large()], undimmed: false) }

    func apply(_ data: Data) throws {
        model.state = try JSONDecoder().decode(BackupSnapshot.self, from: data).state
        model.isBusy = false
    }

    func makeView() -> AnyView { AnyView(BackupView(model: model)) }
}

private struct BackupView: View {
    let model: BackupModel
    @State private var isChoosing = false
    @State private var isConfirming = false
    @State private var readError: String?

    var body: some View {
        NavigationStack {
            Form {
                if model.state?.restored == true { restored } else { actions }
            }
            .navigationTitle("Backup")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { NativeScreens.host("backup")?.dismissByUser() }
                        .disabled(model.isBusy)
                }
            }
        }
        .interactiveDismissDisabled(model.isBusy)
        .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.zip]) { result in
            do {
                let copy = try copyForReading(result.get())
                send("choose", ["path": copy.path])
            } catch {
                readError = error.localizedDescription
            }
        }
        .onChange(of: model.state?.made) { _, made in if made != nil { share() } }
        .onChange(of: model.state?.found) { _, found in isConfirming = found != nil }
    }

    @ViewBuilder private var restored: some View {
        Section {
            Label("Your backup is ready", systemImage: "checkmark.circle")
            Button("Close KOReader") { postScreenEvent("backup", "quit") }
        } footer: {
            Text("KOReader has to close to finish. Your settings, highlights and statistics are in place when you open it again.")
        }
    }

    @ViewBuilder private var actions: some View {
        if let problem {
            Section { Label(problem, systemImage: "exclamationmark.triangle") }
        }
        Section {
            Button("Back Up Now…") { send("create") }
            if model.state?.file != nil {
                Button("Share Again…") { share() }
            }
        } footer: {
            Text("Saves your settings, highlights, notes, reading positions and statistics in one file. The books themselves aren’t in it. It includes any passwords you’ve saved for catalogs and sync services, so keep it somewhere private.")
        }
        .disabled(model.isBusy)
        Section {
            Button("Restore from a Backup…", action: choose)
                .confirmationDialog("Restore this backup?", isPresented: $isConfirming, titleVisibility: .visible) {
                    Button("Restore", role: .destructive) { send("restore") }
                    Button("Cancel", role: .cancel) { postScreenEvent("backup", "cancel") }
                } message: {
                    if let found = model.state?.found { Text(summary(found)) }
                }
        } footer: {
            Text("What’s here now is saved to the Backups folder first, so you can go back.")
        }
        .disabled(model.isBusy)
    }

    private var problem: String? {
        if let readError { return "The file couldn’t be read: \(readError)" }
        let reason = model.state?.reason ?? ""
        switch model.state?.error {
        case nil: return nil
        case "not_backup": return "That file isn’t a KOReader backup."
        case "too_new": return "That backup is from a newer version of KOReader. Update KOReader first."
        case "write": return "The backup couldn’t be made: \(reason)"
        default: return "The backup couldn’t be restored, and nothing was changed: \(reason)"
        }
    }

    private func summary(_ found: BackupSnapshot.Found) -> String {
        let date = Date(timeIntervalSince1970: found.created).formatted(date: .long, time: .shortened)
        let books = found.books == 1 ? "1 book" : "\(found.books.formatted()) books"
        let device = found.device.map { " on \($0)" } ?? ""
        return "Made \(date)\(device). It replaces your settings and statistics, and your place and highlights in \(books)."
    }

    private func send(_ event: String, _ values: [String: Any] = [:]) {
        readError = nil
        model.isBusy = true
        postScreenEvent("backup", event, values)
    }

    private func choose() {
        #if targetEnvironment(simulator)
        // The file picker can't be driven there.
        if let path = ProcessInfo.processInfo.environment["KO_RESTORE"] {
            send("choose", ["path": path])
            return
        }
        #endif
        isChoosing = true
    }

    private func share() {
        guard let file = model.state?.file, let presenter = ko_ios_top_view_controller() else { return }
        shareItems([URL(fileURLWithPath: file)], from: presenter)
    }

    /// The picked file can only be read for a moment.
    private func copyForReading(_ url: URL) throws -> URL {
        let isScoped = url.startAccessingSecurityScopedResource()
        defer { if isScoped { url.stopAccessingSecurityScopedResource() } }
        let copy = URL.temporaryDirectory.appending(path: "restore.zip")
        try? FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: url, to: copy)
        return copy
    }
}
