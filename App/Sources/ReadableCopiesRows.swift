import AppKit
import FitVaultCore
import GarminPersonalAPI
import SwiftUI

struct ReadableCopiesRows: View {
    @Environment(AppModel.self) private var model
    @State private var copies = ReadableCopies()
    @State private var places: [BackupPlace] = []
    @State private var uncheckedPlaces: [BackupPlace] = []
    @State private var searching = true
    @State private var confirmsDelete = false
    @State private var keyFileIsDifferent = false
    @State private var message: String?

    var body: some View {
        Group {
            SettingsRow(title: "Readable copies", detail: summary) {
                if searching {
                    ProgressView()
                        .controlSize(.small)
                }
            }
            .task {
                await find()
            }
            if let file = copies.garminKeyFile {
                row("Your Garmin key is also in a file", AppLocation.display(file)) {
                    Button("Delete…") {
                        confirmsDelete = true
                    }
                }
                .confirmationDialog("Delete the file with your Garmin key?", isPresented: $confirmsDelete) {
                    Button("Delete", role: .destructive) {
                        delete(file)
                    }
                } message: {
                    Text(keyFileIsDifferent
                        ? "This file has a different key than the one FitVault uses. Other tools that read this file stop working."
                        : "FitVault keeps the key in your vault. Other tools that read this file stop working.")
                }
            }
            ForEach(places) { place in
                row(place.id == BackupPlace.thisMacID ? "Readable backups on this Mac" : "Readable backups in \(place.name)", detail(place)) {
                    Button("Encrypt") {
                        Task {
                            await model.encryptReadableBackups(in: place)
                            await find()
                        }
                    }
                    .disabled(model.backingUp)
                }
            }
            if !copies.folders.isEmpty {
                row("An old vault that couldn't be opened", "FitVault kept it when you restored a backup.") {
                    Button("Show") {
                        NSWorkspace.shared.activateFileViewerSelecting(copies.folders)
                    }
                }
            }
            if copies.exports > 0 {
                row(copies.exports == 1 ? "1 export" : "\(copies.exports) exports", "Exports stay readable. Delete the ones you don't need.") {
                    Button("Show") {
                        NSWorkspace.shared.open(model.vault.paths.exports)
                    }
                }
            }
            if let message {
                SettingsNote(message, style: Color.statusWarning)
            }
        }
    }

    var summary: String {
        if searching {
            return "Looking for copies that aren't encrypted…"
        }
        let found = copies.isEmpty && places.isEmpty ? "FitVault found no copies that other programs can read." : "Other programs can still read these."
        return uncheckedPlaces.isEmpty ? found : "\(found) It couldn't check \(uncheckedPlaces.map(\.name).formatted(.list(type: .and)))."
    }

    func row(_ title: String, _ detail: String, @ViewBuilder control: () -> some View) -> some View {
        SettingsRow(title: title, detail: detail) {
            IconTile(symbol: "eye.fill", color: .orange, size: 28)
        } control: {
            control()
        }
    }

    func detail(_ place: BackupPlace) -> String {
        guard let activity = model.backupActivity, activity.placeID == place.id else {
            return "Made before you turned the lock on."
        }
        return activity.fraction.map { "\(activity.text) \($0.formatted(.percent.precision(.fractionLength(0))))" } ?? activity.text
    }

    func find() async {
        copies = await ReadableCopies.find(model.vault)
        if let file = copies.garminKeyFile {
            let key = try? await FileAPIKeyProvider(url: file).apiKey()
            keyFileIsDifferent = key != (try? model.vault.apiKey())
        }
        (places, uncheckedPlaces) = await model.readableBackupPlaces()
        searching = false
    }

    func delete(_ file: URL) {
        do {
            try FileManager.default.removeItem(at: file)
            message = nil
        } catch {
            message = error.localizedDescription
        }
        Task { await find() }
    }
}
