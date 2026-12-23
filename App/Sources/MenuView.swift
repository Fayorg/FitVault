import AppKit
import FitVaultCore
import SwiftUI

struct MenuView: View {
    @Environment(AppModel.self) private var model
    @Environment(Updater.self) private var updater
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @State private var now = Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.needsOnboarding {
                setupCard
            } else {
                statusCard
                watchCard
                todayCard
            }
            Divider()
            actions
        }
        .padding(14)
        .frame(width: 320)
        .task {
            await model.refresh()
        }
        .task {
            while !Task.isCancelled {
                now = Date()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    var header: some View {
        HStack {
            Text("FitVault")
                .font(.headline)
            Spacer()
            if updater.updateAvailable {
                Button("Update available") {
                    updater.checkForUpdates()
                }
                .buttonStyle(.borderless)
                .font(.caption)
            }
        }
    }

    var setupCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Finish setting up FitVault to start downloading your Garmin data.")
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
            Button("Set up…") {
                openWindow(id: "onboarding")
                NSApp.activate(ignoringOtherApps: true)
            }
            .buttonStyle(.borderedProminent)
        }
    }

    var statusCard: some View {
        VStack(alignment: .leading, spacing: 4) {
            if model.syncing {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text(model.progress ?? "Syncing…")
                        .font(.callout)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            } else {
                Label {
                    if let last = model.lastSyncAt {
                        Text("Synced \(last, format: .relative(presentation: .named))")
                    } else {
                        Text("Not synced yet")
                    }
                } icon: {
                    Image(systemName: model.lastError == nil ? "checkmark.circle" : "exclamationmark.triangle.fill")
                        .foregroundStyle(model.lastError == nil ? Color.green : Color.orange)
                }
                .font(.callout)
                if let next = model.nextSyncAt, next > Date() {
                    Text("Next sync \(next, format: .relative(presentation: .named))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = model.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !model.syncing, let outcome = model.lastOutcome, outcome != "Up to date" {
                Text(outcome)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            connectWebLines
            Group {
                if model.backingUp {
                    Text("Backing up…")
                } else if let backup = model.lastBackupAt {
                    Text("Backed up \(backup, format: .relative(presentation: .named))")
                } else {
                    Text("No backup yet")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let error = model.backupError {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    var connectWebLines: some View {
        let pace = model.connectWebPace(now: now)
        if model.syncing, let eta = model.connectWebETA {
            Text("\(model.connectWebDataset == .sleepStages ? "Sleep stages" : "15-minute steps"): about \(PaceText.countdown(eta)) left at \(PaceText.requestPace(pace?.requestInterval ?? model.settings.connectWebPace))")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if let throttle = pace?.garminThrottle {
            Label {
                Text(PaceText.menuLine(throttle, now: now))
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "hourglass")
            }
            .font(.caption)
            .foregroundStyle(.orange)
        } else if !model.syncing, let restore = pace?.restore, restore.remaining > 0, let finish = pace?.restoreFinish {
            Text("Archived days: \(restore.remaining) to go, done around \(PaceText.dayName(finish))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if model.settings.connectWebEnabled, pace?.throttle(.rateLimited) == nil, let error = model.connectWebError {
            Text("Connect web: \(error)")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    var todayCard: some View {
        let card = model.today
        return VStack(alignment: .leading, spacing: 6) {
            Text("Today")
                .font(.subheadline.weight(.semibold))
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                if let weight = card.weightAverage {
                    row("Weight (7-day)", value: String(format: "%.1f kg", weight) + (card.weightChange.map { String(format: " (%+.1f/wk)", $0) } ?? ""))
                }
                if let hours = card.sleepHours {
                    row("Last sleep", value: String(format: "%.1f h", hours) + (card.sleepScore.map { ", score \($0)" } ?? ""))
                }
                if let status = card.hrvStatus {
                    row("HRV", value: status.capitalized)
                }
                if let rhr = card.restingHeartRate {
                    row("Resting HR", value: "\(rhr) bpm")
                }
                if let kcal = card.kcalIn, kcal > 0 {
                    row("Eaten", value: String(format: "%.0f kcal", kcal) + (card.proteinGrams.map { String(format: ", %.0f g protein", $0) } ?? ""))
                }
            }
            .font(.callout)
            if card.sleepHours != nil, !card.sleepStages.isEmpty {
                SleepStagesView(segments: card.sleepStages)
                    .padding(.top, 2)
            }
        }
    }

    @ViewBuilder
    var watchCard: some View {
        let watch = model.watch
        if watch.showsHeartRate || !watch.readings.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(watch.isConnected ? "Watch · live" : "Watch · every 30 s")
                    .font(.subheadline.weight(.semibold))
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    if let bpm = watch.heartRate {
                        row("Heart rate", value: "\(bpm) bpm" + (watch.readings[.restingHeartRate].map { ", resting \($0)" } ?? ""))
                    }
                    if let stress = watch.readings[.stress] {
                        row("Stress", value: "\(stress)")
                    }
                    if let battery = watch.readings[.bodyBattery] {
                        row("Body Battery", value: "\(battery)")
                    }
                    if let breaths = watch.readings[.respiration] {
                        row("Respiration", value: "\(breaths) br/min")
                    }
                    if let steps = watch.readings[.steps] {
                        row("Steps", value: steps.formatted() + (watch.readings[.stepGoal].map { " of \($0.formatted())" } ?? ""))
                    }
                    if let kcal = watch.readings[.calories] {
                        row("Calories", value: "\(kcal.formatted()) kcal" + (watch.readings[.activeCalories].map { ", \($0.formatted()) active" } ?? ""))
                    }
                    if let floors = watch.readings[.floorsClimbed] {
                        row("Floors", value: "\(floors)")
                    }
                }
                .font(.callout)
            }
        }
    }

    func row(_ title: String, value: String) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
        }
    }

    var actions: some View {
        VStack(alignment: .leading, spacing: 2) {
            if model.syncing {
                menuButton("Stop sync", systemImage: "stop.circle") {
                    model.cancelSync()
                }
            } else {
                menuButton("Sync now", systemImage: "arrow.triangle.2.circlepath") {
                    model.sync()
                }
                .disabled(model.needsOnboarding)
            }
            menuButton("Export…", systemImage: "square.and.arrow.up") {
                openWindow(id: "export")
                NSApp.activate(ignoringOtherApps: true)
            }
            .disabled(model.database == nil)
            menuButton("Open data folder", systemImage: "folder") {
                model.openDataFolder()
            }
            menuButton("Connect AI apps…", systemImage: "sparkles") {
                UserDefaults.standard.set(SettingsPane.aiApps.rawValue, forKey: SettingsView.paneKey)
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
            menuButton("Settings…", systemImage: "gearshape") {
                openSettings()
                NSApp.activate(ignoringOtherApps: true)
            }
            if updater.canCheck {
                menuButton("Check for updates…", systemImage: "arrow.down.circle") {
                    updater.checkForUpdates()
                }
            }
            menuButton("Quit FitVault", systemImage: "power") {
                NSApp.terminate(nil)
            }
        }
    }

    func menuButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 3)
    }
}
