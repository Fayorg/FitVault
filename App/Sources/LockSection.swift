import AppKit
import FitVaultCore
import GarminPersonalAPI
import SwiftUI

struct LockSection: View {
    @Environment(AppModel.self) private var model
    @State private var turnsOn = false
    @State private var confirmsTurningOff = false
    @State private var message: String?

    var isOn: Bool {
        model.vault.lock.isOn
    }

    var isPossible: Bool {
        SecureEnclaveGuard().isAvailable
    }

    var body: some View {
        Section {
            SettingsRow(title: isOn ? "Vault lock is on" : "Vault lock is off", detail: detail) {
                IconTile(symbol: isOn ? "lock.fill" : "lock.open.fill", color: isOn ? .blue : .gray, size: 28)
            } control: {
                if model.lockStep != nil, !turnsOn {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Button(isOn ? "Turn off…" : "Turn on…") {
                        message = nil
                        if isOn {
                            confirmsTurningOff = true
                        } else {
                            turnsOn = true
                        }
                    }
                    .disabled(!model.canChangeLock || (!isOn && !isPossible))
                }
            }
            if isOn, model.lockStep == nil {
                Toggle(isOn: Binding(
                    get: { model.settings.confirmsAllow },
                    set: { value in Task { await setConfirmsAllow(value) } }
                )) {
                    Text("Use Touch ID to allow")
                    Text("FitVault asks for Touch ID or your password after you click Allow. For AI apps that can control your mouse.")
                }
                ReadableCopiesRows()
            }
        } header: {
            Text("Lock")
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if let message {
                    SettingsNote(message, style: Color.statusWarning)
                }
                SettingsNote(note, page: "ai-apps")
            }
        }
        .sheet(isPresented: $turnsOn) {
            LockSheet()
        }
        .confirmationDialog("Turn off the vault lock?", isPresented: $confirmsTurningOff) {
            Button("Turn off", action: turnOff)
        } message: {
            Text("Your data, Garmin key and sign-in go back to how they were. Programs on this Mac can then read them without asking.")
        }
    }

    var detail: String {
        if let step = model.lockStep, !turnsOn {
            return LockText.step(step, turningOn: false)
        }
        if isOn {
            return "Your data is encrypted. Only the FitVault app can open it, after Touch ID or your password."
        }
        if !isPossible {
            return VaultLockError.unavailable.localizedDescription
        }
        return "Encrypt your data on this Mac, so an AI app that can run commands can't get it without asking."
    }

    var note: String {
        if isOn {
            return "FitVault asks you to unlock it once each time it starts."
        }
        return model.canChangeLock ? "FitVault then asks for Touch ID or your password each time it starts." : "Available when the current sync or backup is done."
    }

    func setConfirmsAllow(_ value: Bool) async {
        if !value, await !Presence.confirm("allow AI requests with a click") {
            return
        }
        model.update { $0.confirmsAllow = value }
    }

    func turnOff() {
        Task {
            do {
                try await model.turnLockOff()
            } catch VaultLockError.cancelled {
            } catch {
                message = error.localizedDescription
            }
        }
    }
}

enum LockText {
    static func step(_ step: LockSwitch.Step, turningOn: Bool) -> String {
        switch step {
        case .confirming: return "Waiting for Touch ID or your password…"
        case .activityFiles(let done, let total): return "\(turningOn ? "Encrypting" : "Copying") activity files, \(done) of \(total)"
        case .database: return turningOn ? "Encrypting your data…" : "Copying your data…"
        case .finishing: return "Finishing…"
        }
    }

    static func fraction(_ step: LockSwitch.Step) -> Double? {
        if case .activityFiles(let done, let total) = step {
            return Double(done) / Double(max(total, 1))
        }
        return nil
    }
}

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
