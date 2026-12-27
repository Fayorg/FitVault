import AppKit
import FitVaultCore
import GarminPersonalAPI
import SwiftUI

@MainActor
@Observable
final class RestoreSession {
    enum Phase {
        case empty
        case opening(Double?)
        case locked
        case ready(RestorePreview)
        case restoring(String, Double?)
        case done(RestorePreview, RestoreResult)
        case failed(String)
    }

    var phase: Phase = .empty
    var origin: RestoreOrigin?
    var unlocking = false
    var unlockMessage: String?
    var hasPassword = true

    private var opened: OpenedBackup?
    private var task: Task<Void, Never>?

    var isRestoring: Bool {
        if case .restoring = phase {
            return true
        }
        return false
    }

    func close() {
        task?.cancel()
        opened?.discard()
        opened = nil
        phase = .empty
        origin = nil
        unlocking = false
        unlockMessage = nil
    }

    func open(_ origin: RestoreOrigin, model: AppModel, unlock: BackupUnlock = .keychain) {
        guard !isRestoring else {
            return
        }
        task?.cancel()
        opened?.discard()
        opened = nil
        self.origin = origin
        if case .keychain = unlock {
            phase = .opening(nil)
        } else {
            unlocking = true
        }
        unlockMessage = nil
        let manager = RestoreManager(vault: model.vault)
        let database = model.database
        task = Task {
            do {
                let backup = try await manager.open(origin, unlock: unlock) { done, total in
                    Task { @MainActor in
                        if self.origin == origin, case .opening = self.phase, total > 0 {
                            self.phase = .opening(Double(done) / Double(total))
                        }
                    }
                }
                guard !Task.isCancelled else {
                    backup.discard()
                    return
                }
                opened = backup
                phase = .ready(try await manager.preview(backup, database: database))
            } catch {
                guard !Task.isCancelled else {
                    return
                }
                show(error)
            }
            unlocking = false
        }
    }

    private func show(_ error: any Error) {
        switch error {
        case BackupError.locked(let header):
            hasPassword = header.hasPassword
            phase = .locked
        case BackupError.wrongPassphrase, BackupError.wrongWords, is RecoveryWordsError:
            unlockMessage = error.localizedDescription
            phase = .locked
        default:
            phase = .failed(error.localizedDescription)
        }
    }

    func restore(_ preview: RestorePreview, options: RestoreOptions, model: AppModel) {
        guard let opened, let origin, !model.backingUp, !model.restoringBackup else {
            return
        }
        phase = .restoring("Preparing…", nil)
        model.restoringBackup = true
        let manager = RestoreManager(vault: model.vault)
        let database = model.database
        task = Task {
            do {
                let result = try await manager.restore(opened, from: origin, options: options, database: database) { event in
                    Task { @MainActor in
                        self.handle(event)
                    }
                }
                phase = .done(preview, result)
            } catch {
                phase = .failed(error.localizedDescription)
            }
            opened.discard()
            self.opened = nil
            await model.restored()
        }
    }

    private func handle(_ event: RestoreEvent) {
        guard isRestoring else {
            return
        }
        switch event {
        case .waitingForSync:
            phase = .restoring("Waiting for the sync to finish…", nil)
        case .savingCurrentState:
            phase = .restoring("Saving your current data…", nil)
        case .restoring:
            phase = .restoring("Restoring…", nil)
        case .copyingFiles(let done, let total):
            phase = .restoring("Copying activity files, \(done) of \(total)", Double(done) / Double(max(total, 1)))
        }
    }
}

struct RestoreView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var session = RestoreSession()
    @State private var placeID = BackupPlace.thisMacID
    @State private var backups: [StoredBackup] = []
    @State private var loading = false
    @State private var listMessage: String?
    @State private var reload = 0
    @State private var addsPlace = false
    @State private var keepsNewer = true
    @State private var restoresSettings = false

    struct ListRequest: Hashable {
        let place: String
        let count: Int
    }

    var isFresh: Bool {
        model.settings.historyStart == nil
    }

    var selection: Binding<StoredBackup.ID?> {
        Binding(
            get: {
                if case .place(_, let backup) = session.origin {
                    return backup.id
                }
                return nil
            },
            set: { id in
                if let place = model.settings.backupPlace(placeID), let backup = backups.first(where: { $0.id == id }) {
                    open(.place(place, backup))
                }
            }
        )
    }

    var body: some View {
        if model.isLocked {
            LockedView()
                .frame(width: 720, height: 470)
                .bringToFront()
        } else {
            content
        }
    }

    var content: some View {
        HStack(spacing: 0) {
            sidebar
                .frame(width: 230)
                .disabled(session.isRestoring)
            Divider()
            detail
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(width: 720, height: 470)
        .task(id: ListRequest(place: placeID, count: reload)) {
            await load()
        }
        .onAppear(perform: openRequestedFile)
        .onChange(of: model.backupToRestore) {
            openRequestedFile()
        }
        .onDisappear {
            if !session.isRestoring {
                session.close()
            }
        }
        .sheet(isPresented: $addsPlace) {
            BackupPlaceSheet(forRestore: true) { place in
                model.reloadSettings()
                model.refreshBackups()
                placeID = place.id
                reload += 1
            }
        }
        .bringToFront()
    }

    var sidebar: some View {
        VStack(spacing: 0) {
            Picker("From", selection: $placeID) {
                ForEach(model.settings.backupPlaces) { place in
                    Text(place.name).tag(place.id)
                }
            }
            .padding(12)
            List(selection: selection) {
                ForEach(backups) { backup in
                    row(backup)
                        .tag(backup.id)
                }
            }
            .listStyle(.inset)
            .scrollContentBackground(.hidden)
            .overlay {
                if loading {
                    ProgressView()
                        .controlSize(.small)
                } else if backups.isEmpty {
                    Text(listMessage ?? (isFresh ? "No backups here yet. Open a file, or add the place that has them." : "No backups here yet."))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding()
                }
            }
            Divider()
            HStack {
                Button("Open a file…", action: chooseFile)
                Spacer()
                Button {
                    addsPlace = true
                } label: {
                    Image(systemName: "plus")
                }
                .help("Add a place that has backups")
                .accessibilityLabel("Add a place that has backups")
            }
            .padding(12)
        }
    }

    func row(_ backup: StoredBackup) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 1) {
                Text(BackupText.short(backup.date))
                if let mac = backup.mac {
                    Text("From \(mac)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 4)
            if backup.isEncrypted {
                Image(systemName: "lock.fill")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Encrypted")
            }
            Text(BackupText.size(backup.bytes))
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }

    @ViewBuilder
    var detail: some View {
        switch session.phase {
        case .empty:
            message("Choose a backup", "FitVault checks it and shows what is inside before anything changes.", symbol: "clock.arrow.circlepath")
        case .opening(let fraction):
            progress("Opening and checking…", fraction)
        case .locked:
            VStack(alignment: .leading, spacing: 16) {
                SheetTitle(title: "This backup is encrypted", text: session.hasPassword ? "Enter your FitVault password, or your 12 recovery words." : "It was made with a PIN, so it opens with your 12 recovery words.")
                UnlockFields(working: session.unlocking, message: session.unlockMessage, button: "Open", hasPassword: session.hasPassword) { unlock in
                    if let origin = session.origin {
                        session.open(origin, model: model, unlock: unlock)
                    }
                }
                Spacer()
            }
            .padding(20)
        case .ready(let preview):
            contents(preview)
        case .restoring(let text, let fraction):
            progress(text, fraction)
        case .done(let preview, let result):
            finished(preview, result)
        case .failed(let text):
            message("This didn't work", text, symbol: "exclamationmark.triangle")
        }
    }

    func message(_ title: String, _ text: String, symbol: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(text)
                .textSelection(.enabled)
        }
    }

    func progress(_ text: String, _ fraction: Double?) -> some View {
        VStack(spacing: 10) {
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1))
                    .frame(width: 220)
            } else {
                ProgressView()
                    .controlSize(.small)
            }
            Text(text)
                .foregroundStyle(.secondary)
        }
    }

    func contents(_ preview: RestorePreview) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(preview.date.formatted(date: .long, time: .shortened))
                            .font(.headline)
                        Label("Checked: complete and readable", systemImage: "checkmark.circle.fill")
                            .font(.callout)
                            .foregroundStyle(Color.statusGood)
                    }
                    LabeledContent("History", value: history(preview))
                    LabeledContent("Activities", value: activities(preview))
                    LabeledContent("Your logs", value: preview.logs.isEmpty ? "None" : preview.logs.map(\.text).joined(separator: ", "))
                    if !preview.mac.isEmpty, !preview.isFromThisMac {
                        LabeledContent("Made on", value: preview.mac)
                    }
                }
                if preview.newerCount > 0 || (preview.hasSettings && !isFresh) {
                    Section {
                        if preview.newerCount > 0 {
                            Text("You logged \(BackupText.list(preview.newerEntries.map(\.text))) after this backup.")
                            Toggle(preview.newerCount == 1 ? "Keep that entry" : "Keep those \(preview.newerCount) entries", isOn: $keepsNewer)
                        }
                        if preview.hasSettings, !isFresh {
                            Toggle("Also restore FitVault's settings", isOn: $restoresSettings)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            VStack(alignment: .leading, spacing: 12) {
                SettingsNote(note(preview))
                HStack {
                    if model.backingUp {
                        Text("Available when the backup is done.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Cancel", role: .cancel) {
                        dismissWindow(id: "restore")
                    }
                    .keyboardShortcut(.cancelAction)
                    Button("Restore") {
                        session.restore(preview, options: RestoreOptions(keepsNewerEntries: keepsNewer, restoresSettings: restoresSettings), model: model)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.backingUp || model.restoringBackup)
                }
            }
            .padding(16)
        }
    }

    func history(_ preview: RestorePreview) -> String {
        guard let first = preview.firstDay.flatMap({ CalendarDate($0) }), let last = preview.lastDay.flatMap({ CalendarDate($0) }) else {
            return "No days yet"
        }
        return "\(day(first)) to \(day(last))"
    }

    func day(_ date: CalendarDate) -> String {
        date.startOfDay(in: .current).formatted(.dateTime.day().month(.abbreviated).year())
    }

    func activities(_ preview: RestorePreview) -> String {
        guard preview.activities > 0 else {
            return "None"
        }
        let files = preview.activityFiles >= preview.activities ? "all with FIT files" : (preview.activityFiles == 0 ? "without FIT files" : "\(preview.activityFiles.formatted()) with FIT files")
        return "\(preview.activities.formatted()), \(files)"
    }

    func note(_ preview: RestorePreview) -> String {
        let gap = "Garmin data from after \(BackupText.day(preview.date)) downloads again with the next sync."
        return isFresh ? gap : "FitVault saves a copy of your current data first, so you can undo this. \(gap)"
    }

    func finished(_ preview: RestorePreview, _ result: RestoreResult) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Your data is back", systemImage: "checkmark.circle.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(Color.statusGood)
            Text(summary(preview, result))
                .fixedSize(horizontal: false, vertical: true)
            if let folder = result.damagedVault {
                SettingsNote("The old data couldn't be opened. It's kept in \(AppLocation.display(folder)).")
            }
            if result.canUndo {
                SettingsNote("Not what you expected? Undo the restore in Settings › Backups within a week.")
            }
            Spacer()
            HStack {
                Spacer()
                if model.needsOnboarding {
                    Button("Add your Garmin key…") {
                        openWindow(id: "onboarding")
                        dismissWindow(id: "restore")
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") {
                        dismissWindow(id: "restore")
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    func summary(_ preview: RestorePreview, _ result: RestoreResult) -> String {
        var sentences = ["FitVault now has the data from \(preview.date.formatted(date: .long, time: .shortened))."]
        if result.keptEntries > 0 {
            sentences.append("\(result.keptEntries) newer \(result.keptEntries == 1 ? "entry was" : "entries were") kept.")
        }
        if result.missingFiles > 0 {
            sentences.append("\(result.missingFiles) activity \(result.missingFiles == 1 ? "file downloads" : "files download") again from Garmin.")
        }
        return sentences.joined(separator: " ")
    }

    func open(_ origin: RestoreOrigin) {
        guard session.origin != origin else {
            return
        }
        keepsNewer = true
        restoresSettings = false
        session.open(origin, model: model)
    }

    func openRequestedFile() {
        guard let file = model.backupToRestore else {
            return
        }
        model.backupToRestore = nil
        guard !session.isRestoring else {
            return
        }
        session.close()
        open(.file(file))
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose a FitVault backup (.fitvault, or .sqlite from older versions)."
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        session.close()
        open(.file(url))
    }

    func load() async {
        guard let place = model.settings.backupPlace(placeID) else {
            placeID = BackupPlace.thisMacID
            return
        }
        loading = true
        listMessage = nil
        backups = []
        do {
            let found = try await BackupPlaces(vault: model.vault).backups(in: place)
            guard !Task.isCancelled else {
                return
            }
            backups = found
        } catch {
            guard !Task.isCancelled else {
                return
            }
            listMessage = error.localizedDescription
        }
        loading = false
    }
}
