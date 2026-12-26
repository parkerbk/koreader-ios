//
// CloudSettings.swift
//
// What syncs through iCloud, and how it's going (see frontend/ui/nativecloudsettings.lua).
//

import SwiftUI

private struct CloudSnapshot: Decodable {
    /// starting, ready, signed_out, unavailable, other_account
    var state: String
    var positions: Bool
    var library: Bool
    var wifi_only: Bool
    var device_name: String
    var books: Int
    var size: Double
    var uploading: Int
    var downloading: Int
    var waiting: Int
    var error: String?
    var last_change: Double?
}

@MainActor
@Observable
private final class CloudModel {
    var snapshot: CloudSnapshot?
}

@MainActor
final class CloudSettingsScreen: NativeScreen {
    static let shared = CloudSettingsScreen()
    let name = "icloud"
    private let model = CloudModel()
    var style: NativeScreenStyle { .sheet(detents: [.large()], undimmed: false) }

    func apply(_ data: Data) throws {
        model.snapshot = try JSONDecoder().decode(CloudSnapshot.self, from: data)
    }

    func makeView() -> AnyView { AnyView(CloudSettingsView(model: model)) }
}

private struct CloudSettingsView: View {
    let model: CloudModel
    @State private var deviceName = ""
    @State private var confirmingAccount = false
    @FocusState private var naming: Bool

    var body: some View {
        NavigationStack {
            Group {
                if let snapshot = model.snapshot { form(snapshot) }
            }
            .navigationTitle("iCloud")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") {
                        NativeScreens.host("icloud")?.dismissByUser()
                    }
                }
            }
        }
        .onAppear { deviceName = model.snapshot?.device_name ?? "" }
        .onChange(of: naming) { _, isNaming in if !isNaming { set("device_name", deviceName) } }
    }

    private func form(_ snapshot: CloudSnapshot) -> some View {
        Form {
            if let problem = problem(snapshot) {
                Section {
                    Label(problem, systemImage: "exclamationmark.icloud")
                    if snapshot.state == "other_account" {
                        Button("Sync with This Account") { confirmingAccount = true }
                            .confirmationDialog("Sync with this account?", isPresented: $confirmingAccount, titleVisibility: .visible) {
                                Button("Sync") { postScreenEvent("icloud", "use_account") }
                            } message: {
                                Text("Your place, highlights and notes in every book on this device will be copied to this Apple Account\(snapshot.library ? ", and so will the books" : "").")
                            }
                    }
                }
            }
            Section {
                Toggle("Reading Position, Highlights and Details", isOn: toggle(\.positions, "positions"))
                Toggle("Books", isOn: toggle(\.library, "library"))
            } footer: {
                Text("Details are the changes you make to a book’s title, authors, cover and so on. Turning on Books copies your library to iCloud Drive, where it uses your storage. Your other devices show every book and download the ones you open.")
            }
            .disabled(snapshot.state == "unavailable" || snapshot.state == "other_account")
            if snapshot.library, snapshot.state == "ready" {
                Section {
                    LabeledContent("In iCloud", value: "\(snapshot.books) \(snapshot.books == 1 ? "book" : "books"), \(Int64(snapshot.size).formatted(.byteCount(style: .file)))")
                    if snapshot.uploading > 0 { LabeledContent("Uploading", value: snapshot.uploading.formatted()) }
                    if snapshot.downloading > 0 { LabeledContent("Downloading", value: snapshot.downloading.formatted()) }
                    if snapshot.waiting > 0 { LabeledContent("Waiting for Wi-Fi", value: snapshot.waiting.formatted()) }
                    Toggle("Large Books on Wi-Fi Only", isOn: toggle(\.wifi_only, "wifi_only"))
                }
            }
            if snapshot.state != "unavailable" {
                Section {
                    TextField("Name", text: $deviceName).focused($naming).submitLabel(.done)
                } header: {
                    Text("This Device")
                } footer: {
                    Text("Your other devices use this name when they say where you left off.")
                }
            }
            if snapshot.state == "ready" {
                Section {
                    Button("Sync Now") { postScreenEvent("icloud", "sync_now") }
                } footer: {
                    if let time = snapshot.last_change {
                        Text("Last change from another device: \(Date(timeIntervalSince1970: time).formatted(.relative(presentation: .named)))")
                    }
                }
            }
        }
    }

    private func problem(_ snapshot: CloudSnapshot) -> String? {
        switch snapshot.state {
        case "signed_out": "Sign in to iCloud and turn on iCloud Drive in the Settings app to sync. Everything stays on this device until then."
        case "other_account": "This device is signed in to a different Apple Account than the one your reading synced with, so syncing is paused."
        case "unavailable": "This version of KOReader was built without iCloud."
        case "starting": "Connecting to iCloud…"
        default: snapshot.error
        }
    }

    private func toggle(_ value: KeyPath<CloudSnapshot, Bool>, _ key: String) -> Binding<Bool> {
        Binding { model.snapshot?[keyPath: value] ?? false } set: { set(key, $0) }
    }

    private func set(_ key: String, _ value: Any) {
        postScreenEvent("icloud", "set", ["key": key, "value": value])
    }
}
