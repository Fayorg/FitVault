import AppKit
import FitVaultCore
import SwiftUI
import UniformTypeIdentifiers

struct BackupSettings: View {
    enum Sheet: Identifiable {
        case add
        case edit(BackupPlace)
        case security

        var id: String {
            switch self {
            case .add: return "add"
            case .edit(let place): return place.id
            case .security: return "security"
            }
        }
    }

    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage(SettingsView.paneKey) private var pane: SettingsPane = .backups
    @State private var sheet: Sheet?
    @State private var choosesCopy = false
    @State private var confirmsUndo = false
    @State private var copyMessage: String?
    @State private var savingCopy = false

    var places: [BackupPlace] {
        model.settings.backupPlaces
    }

    var busy: Bool {
        model.backingUp || model.restoringBackup || model.database == nil
    }

    var body: some View {
        @Bindable var model = model
        Form {
            PaneHeader(pane: .backups, title: title, text: summary) {
                Button(model.backingUp ? "Backing up…" : "Back up now") {
                    Task { await model.backUp() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(busy)
            }
            notices
            Section("Places") {
                ForEach(places) { place in
                    BackupPlaceRow(place: place) {
                        sheet = .edit(place)
                    }
                }
                Button("Add a place…") {
                    sheet = .add
                }
                .disabled(model.restoringBackup)
            }
            Section {
                encryptionRow
            }
            Section {
                restoreRows
            } footer: {
                if let copyMessage {
                    SettingsNote(copyMessage)
                }
            }
        }
        .task {
            model.reloadSettings()
            model.refreshBackups()
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add:
                BackupPlaceSheet { place in
                    Task { await model.placeSaved(place, previous: nil) }
                }
            case .edit(let place):
                BackupPlaceSheet(original: place) { saved in
                    Task { await model.placeSaved(saved, previous: place) }
                }
            case .security:
                SecuritySetupSheet()
            }
        }
        .alert("Encrypt the backups already in \(model.readableBackupsPlace?.name ?? "")?", isPresented: Binding(
            get: { model.readableBackupsPlace != nil },
            set: { shown in
                if !shown {
                    model.readableBackupsPlace = nil
                }
            }
        ), presenting: model.readableBackupsPlace) { place in
            Button("Encrypt them") {
                Task {
                    await model.encryptReadableBackups(in: place)
                    await model.backUp([place.id])
                }
            }
            Button("Leave them readable", role: .cancel) {
                Task { await model.backUp([place.id]) }
            }
        } message: { _ in
            Text("New backups there are encrypted from now on. FitVault can also replace the older, readable ones with encrypted copies.")
        }
        .confirmationDialog("Undo the restore?", isPresented: $confirmsUndo) {
            Button("Undo restore") {
                Task { await model.undoRestore() }
            }
        } message: {
            Text("Your data goes back to how it was before the restore. Meals, notes, plans and sets you logged since then are kept.")
        }
        .confirmationDialog("Encrypt this copy?", isPresented: $choosesCopy) {
            Button("Encrypted") {
                saveCopy(encrypted: true)
            }
            Button("Readable") {
                saveCopy(encrypted: false)
            }
        } message: {
            Text("An encrypted copy opens with your \(model.settings.backupEncryption?.hasPassword == false ? "" : "password or ")recovery words. Anyone who has a readable copy can see your health data.")
        }
    }

    var title: String {
        model.lastBackupAt.map { "Backed up \(lowercasedDay(BackupText.short($0)))" } ?? "No backup yet"
    }

    func lowercasedDay(_ text: String) -> String {
        for day in ["Today", "Yesterday"] where text.hasPrefix(day) {
            return day.lowercased() + " at" + text.dropFirst(day.count)
        }
        return "on " + text
    }

    var summary: String {
        if let activity = model.backupActivity {
            let name = activity.placeID.flatMap { model.settings.backupPlace($0)?.name }
            return [name, activity.text].compactMap { $0 }.joined(separator: ": ")
        }
        let scheduled = places.filter { $0.schedule != .manual }
        let due = BackupPlanner.due(model.settings, state: model.backupState, now: Date())
        let current = scheduled.filter { !due.contains($0) && model.backupState[$0.id].problem == nil }
        guard places.count > 1 else {
            return "Add a second place, so a broken or lost Mac doesn't take your backups with it."
        }
        let waiting = scheduled.filter { model.backupState[$0.id].problem?.kind == .waiting }
        let count = current.count == scheduled.count ? "All places are up to date." : "\(current.count) of \(scheduled.count) places are up to date."
        guard !waiting.isEmpty else {
            return count
        }
        return "\(count) \(BackupText.list(waiting.map(\.name))) \(waiting.count == 1 ? "follows when it" : "follow when they") can be reached."
    }

    @ViewBuilder
    var notices: some View {
        if model.backupMessage != nil || !model.backupNotices.isEmpty {
            Section {
                if let message = model.backupMessage {
                    warning("The backup didn't finish", message) {
                        EmptyView()
                    }
                }
                ForEach(model.backupNotices) { notice in
                    warning(notice.title, notice.message) {
                        switch notice.kind {
                        case .heldBack:
                            Button("That's fine") {
                                model.acceptSmallerVault()
                            }
                        case .needsYou, .overdue:
                            Button("Check…") {
                                if let place = model.settings.backupPlace(notice.placeID) {
                                    sheet = .edit(place)
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    func warning(_ title: String, _ text: String, @ViewBuilder control: () -> some View) -> some View {
        SettingsRow(title: title, detail: text) {
            IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
        } control: {
            control()
        }
    }

    @ViewBuilder
    var encryptionRow: some View {
        let isOn = model.settings.backupEncryption != nil
        SettingsRow(title: isOn ? "Encryption is on" : "Encryption is off", detail: encryptionDetail) {
            IconTile(symbol: isOn ? "lock.fill" : "lock.open.fill", color: isOn ? .blue : .gray, size: 28)
        } control: {
            if isOn {
                Button("Security…") {
                    pane = .security
                }
            } else {
                Button("Set a password…") {
                    sheet = .security
                }
            }
        }
    }

    var encryptionDetail: String {
        guard model.settings.backupEncryption != nil else {
            return "Recommended for every place outside this Mac. Backups use the same password as FitVault."
        }
        let readable = places.filter { !$0.encrypted }.map(\.name)
        let scope: String
        if readable.isEmpty {
            scope = "For every place."
        } else if readable.count == places.count {
            scope = "No place uses it yet. Click a place to turn it on there."
        } else {
            scope = "For every place except \(BackupText.list(readable))."
        }
        let saved = model.settings.recoveryWordsSavedAt.map { " Recovery words saved \(BackupText.day($0))." } ?? ""
        return scope + saved
    }

    @ViewBuilder
    var restoreRows: some View {
        SettingsRow(title: "Restore", detail: "From any of your places, or from a file") {
            IconTile(symbol: "arrow.counterclockwise", color: .orange, size: 28)
        } control: {
            Button("Restore…") {
                openWindow(id: "restore")
                NSApp.activate(ignoringOtherApps: true)
            }
            .disabled(model.restoringBackup)
        }
        if let undo = model.restoreUndo {
            SettingsRow(title: "Backup restored", detail: "Made \(undo.backupDate.formatted(date: .abbreviated, time: .shortened)). You can go back to the data from before until \(BackupText.day(undo.restoredAt.addingTimeInterval(RestoreUndo.lifetime))).") {
                IconTile(symbol: "arrow.uturn.backward", color: .gray, size: 28)
            } control: {
                Button("Undo restore…") {
                    confirmsUndo = true
                }
                .disabled(busy)
            }
        }
        SettingsRow(title: "Save a copy", detail: "One file with everything in it, for a new Mac or a drawer") {
            IconTile(symbol: "square.and.arrow.down.fill", color: .teal, size: 28)
        } control: {
            Button(savingCopy ? "Saving…" : "Save a copy…") {
                if model.settings.backupEncryption == nil {
                    saveCopy(encrypted: false)
                } else if model.vault.lock.isOn {
                    saveCopy(encrypted: true)
                } else {
                    choosesCopy = true
                }
            }
            .disabled(savingCopy || busy)
        }
    }

    func saveCopy(encrypted: Bool) {
        guard let database = model.database else {
            return
        }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "FitVault \(Date().formatted(.iso8601.year().month().day())).fitvault"
        panel.allowedContentTypes = [.fitVaultBackup]
        panel.canCreateDirectories = true
        if !encrypted {
            panel.message = "This copy isn't encrypted. Anyone who has the file can read it."
        }
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        savingCopy = true
        copyMessage = nil
        let runner = BackupRunner(vault: model.vault, database: database)
        Task {
            defer { savingCopy = false }
            do {
                try await runner.saveCopy(to: url, encrypted: encrypted)
                copyMessage = "Saved \(url.lastPathComponent), \(encrypted ? "encrypted" : "not encrypted")."
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                copyMessage = "The copy couldn't be saved: \(error.localizedDescription)"
            }
        }
    }
}

extension UTType {
    static let fitVaultBackup = UTType(exportedAs: "ch.eliebaier.fitvault.backup")
}

extension BackupPlace {
    var color: Color {
        switch kind {
        case .thisMac: return .gray
        case .folder: return .brown
        case .iCloudDrive: return .cyan
        case .smb: return .indigo
        case .sftp: return .black
        case .s3: return .orange
        case .webdav: return .teal
        case .googleDrive, .oneDrive, .dropbox: return .blue
        }
    }
}

struct BackupPlaceRow: View {
    @Environment(AppModel.self) private var model

    let place: BackupPlace
    let action: () -> Void

    var state: BackupPlaceState {
        model.backupState[place.id]
    }

    var activity: BackupActivity? {
        model.backupActivity.flatMap { $0.placeID == place.id ? $0 : nil }
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                IconTile(symbol: place.symbol, color: place.color, size: 28)
                VStack(alignment: .leading, spacing: 2) {
                    Text(place.name)
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(needsAttention ? AnyShapeStyle(Color.statusWarning) : AnyShapeStyle(.secondary))
                        .lineLimit(2)
                    if let fraction = activity?.fraction {
                        ProgressView(value: min(max(fraction, 0), 1))
                            .controlSize(.small)
                    }
                }
                Spacer(minLength: 12)
                if activity != nil {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Text(state.lastSuccessAt.map { BackupText.short($0) } ?? "No backup yet")
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Shows the settings of this place")
    }

    var needsAttention: Bool {
        activity == nil && state.problem.map { $0.kind != .waiting } ?? false
    }

    var detail: String {
        if let activity {
            return activity.text
        }
        let encryption = place.encrypted ? "Encrypted" : nil
        switch state.problem?.kind {
        case .waiting:
            let message = state.problem?.message ?? ""
            let reason = message.hasSuffix("can't be reached right now.") ? "Not reachable right now" : message.trimmingCharacters(in: CharacterSet(charactersIn: "."))
            return [reason, encryption].compactMap { $0 }.joined(separator: " · ")
        case .retrying, .needsYou:
            return state.problem?.message ?? ""
        case nil:
            let stored = state.backups.map { count in
                "\(count) \(count == 1 ? "backup" : "backups"), \(BackupText.size(state.bytes ?? 0))"
            }
            return [place.schedule.title, stored, encryption].compactMap { $0 }.joined(separator: " · ")
        }
    }
}
