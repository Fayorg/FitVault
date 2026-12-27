import AppKit
import FitVaultCore
import GarminPersonalAPI
import SwiftUI

struct MenuView: View {
    struct Metric: Identifiable {
        let title: String
        let symbol: String
        let tint: Color
        let value: String
        var unit: String?
        var period: String?
        var note: String?

        var id: String { title }
    }

    struct Reading: Identifiable {
        let title: String
        let value: String
        var unit: String?
        var note: String?

        var id: String { title }
    }

    static let width: CGFloat = 340
    static let screenMargin: CGFloat = 24

    @Environment(AppModel.self) private var model
    @Environment(Updater.self) private var updater
    @Environment(Feedback.self) private var feedback
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openURL) private var openURL
    @Environment(\.dismiss) private var dismiss
    @State private var now = Date()
    @State private var showsDetails = false
    @State private var contentHeight: CGFloat = 0

    var maximumHeight: CGFloat {
        (NSScreen.main?.visibleFrame.height ?? 900) - Self.screenMargin
    }

    var body: some View {
        Group {
            if contentHeight > maximumHeight {
                ScrollView {
                    measuredContent
                }
                .scrollIndicators(.never)
                .frame(height: maximumHeight)
            } else {
                measuredContent
            }
        }
        .frame(width: Self.width)
        .background(PopupWindowFitter(height: min(contentHeight, maximumHeight)))
        .task {
            await model.ai.findAppsToRestart(model.settings)
        }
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

    var measuredContent: some View {
        content
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                contentHeight = height
            }
    }

    var content: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if model.isLocked {
                lockedCard
            } else if model.needsOnboarding {
                setupCard
            } else {
                if model.syncing {
                    progressCard
                }
                notices
                if showsDetails {
                    detailsCard
                }
                watchCard
                sleepCard
                metricTiles
                if model.today == TodayCard(), !model.syncing {
                    MenuNotice(title: nil, text: "Your sleep, weight and heart data show up here after a sync.", symbol: "heart.text.square") {
                        EmptyView()
                    }
                }
            }
            Divider()
            quickActions
        }
        .padding(.horizontal, 14)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .fixedSize(horizontal: false, vertical: true)
    }

    var header: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text("FitVault")
                    .font(.system(size: 15, weight: .semibold))
                if model.isLocked || model.needsOnboarding {
                    Text(model.isLocked ? "Locked" : "Not set up yet")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                } else {
                    statusButton
                }
            }
            Spacer(minLength: 8)
            if let version = updater.availableVersion {
                Button("Update") {
                    checkForUpdates()
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .help("FitVault \(version) is available")
            }
            syncButton
            moreMenu
        }
        .padding(.horizontal, 2)
    }

    var statusButton: some View {
        Button {
            showsDetails.toggle()
        } label: {
            HStack(spacing: 5) {
                Circle()
                    .fill(statusTint)
                    .frame(width: 7, height: 7)
                Text(statusText)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .rotationEffect(.degrees(showsDetails ? 180 : 0))
            }
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(showsDetails ? "Hide sync details" : "Show sync details")
        .accessibilityLabel(statusText)
        .accessibilityHint(showsDetails ? "Hides sync details" : "Shows sync details")
    }

    var syncButton: some View {
        Button {
            if model.syncing {
                model.cancelSync()
            } else {
                model.sync()
            }
        } label: {
            Image(systemName: model.syncing ? "stop.fill" : "arrow.clockwise")
        }
        .buttonStyle(CircleButtonStyle())
        .keyboardShortcut("r")
        .disabled(model.isLocked || model.needsOnboarding)
        .help(model.syncing ? "Stop sync" : "Sync now")
        .accessibilityLabel(model.syncing ? "Stop sync" : "Sync now")
    }

    var moreMenu: some View {
        Menu {
            if updater.canCheck {
                Button("Check for Updates…") {
                    checkForUpdates()
                }
                Divider()
            }
            if feedback.portal != nil {
                Button("Send Feedback…") {
                    open(window: Feedback.windowID)
                }
            }
            Button("FitVault on GitHub") {
                dismiss()
                openURL(AppLinks.repository)
            }
            Divider()
            Button("Quit FitVault") {
                NSApp.terminate(nil)
            }
            .keyboardShortcut("q")
        } label: {
            Image(systemName: "ellipsis")
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(CircleButtonStyle())
        .fixedSize()
        .help("More")
        .accessibilityLabel("More")
    }

    var statusText: String {
        if model.syncing {
            return "Syncing…"
        }
        if model.lastError != nil {
            return "Sync problem"
        }
        if !model.backupNotices.isEmpty {
            return "Backup problem"
        }
        guard let last = model.lastSyncAt else {
            return "Not synced yet"
        }
        return "Synced \(relative(last))"
    }

    var statusTint: Color {
        if model.syncing {
            return .blue
        }
        if model.lastError != nil || !model.backupNotices.isEmpty {
            return .orange
        }
        return model.lastSyncAt == nil ? .gray : .green
    }

    var lockedCard: some View {
        MenuCard {
            VStack(spacing: 12) {
                HStack(spacing: 10) {
                    IconTile(symbol: "lock.fill", color: .blue, size: 36)
                    Text("Your vault is locked. FitVault can't sync or answer AI apps until you unlock it.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                if let error = model.lastError {
                    Text(error)
                        .font(.system(size: 12))
                        .foregroundStyle(Color.statusWarning)
                        .fixedSize(horizontal: false, vertical: true)
                }
                UnlockButtons()
                    .controlSize(.large)
            }
        }
    }

    var setupCard: some View {
        MenuCard {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    IconTile(symbol: "heart.text.square.fill", color: .pink, size: 36)
                    Text("Finish setting up FitVault to start downloading your Garmin data.")
                        .font(.system(size: 12))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    open(window: "onboarding")
                } label: {
                    Text("Set up…")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
    }

    var progressCard: some View {
        let parts = (model.progress ?? "Syncing…").split(separator: ": ", maxSplits: 1).map(String.init)
        return MenuCard {
            VStack(alignment: .leading, spacing: 2) {
                Text(parts.first ?? "Syncing…")
                    .fontWeight(.semibold)
                if parts.count > 1 {
                    Text(parts[1])
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                ProgressView()
                    .progressViewStyle(.linear)
                    .controlSize(.small)
                    .padding(.vertical, 3)
                if let eta = model.connectWebETA {
                    Text("About \(PaceText.countdown(eta)) left at \(PaceText.requestPace(model.connectWebPace(now: now)?.requestInterval ?? model.settings.connectWebPace))")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 12))
        }
    }

    @ViewBuilder
    var notices: some View {
        if let error = model.lastError {
            MenuNotice(title: "Sync problem", text: error, symbol: "exclamationmark.triangle.fill", tint: .statusWarning) {
                Button("Retry") {
                    model.sync()
                }
                .disabled(model.syncing || model.database == nil)
            }
        } else if !model.syncing, let outcome = model.lastOutcome, outcome != "Up to date" {
            MenuNotice(title: nil, text: outcome, symbol: "info.circle") {
                EmptyView()
            }
        }
        ForEach(model.backupNotices) { notice in
            MenuNotice(title: notice.title, text: notice.message, symbol: "externaldrive.badge.exclamationmark", tint: .statusWarning) {
                Button("Backups") {
                    showSettings(.backups)
                }
            }
        }
        if !model.ai.appsToRestart.isEmpty {
            MenuNotice(
                title: "Restart \(model.ai.appsToRestart.formatted(.list(type: .and)))",
                text: "FitVault now asks you before AI apps get your data. This works after a restart.",
                symbol: "hand.raised",
                tint: .statusWarning
            ) {
                Button("Settings") {
                    showSettings(.aiApps)
                }
            }
        }
        let pace = model.connectWebPace(now: now)
        if let throttle = pace?.garminThrottle {
            MenuNotice(title: "Connect web is paused", text: PaceText.menuLine(throttle, now: now), symbol: "hourglass", tint: .statusWarning) {
                EmptyView()
            }
        }
        if model.settings.connectWebEnabled, pace?.throttle(.rateLimited) == nil, let error = model.connectWebError {
            MenuNotice(title: "Connect web", text: error, symbol: "globe") {
                Button("Settings") {
                    showSettings(.account)
                }
            }
        }
    }

    var detailsCard: some View {
        MenuCard {
            VStack(spacing: 6) {
                detail("Last sync", model.lastSyncAt.map(relative) ?? "Never")
                if let next = model.nextSyncAt, next > now {
                    Divider()
                    detail("Next sync", relative(next))
                }
                Divider()
                detail("Last backup", model.backupActivity != nil ? "Backing up…" : (model.lastBackupAt.map(relative) ?? "Never"))
                if let pace = model.connectWebPace(now: now), let restore = pace.restore, restore.remaining > 0, let finish = pace.restoreFinish {
                    Divider()
                    detail("Archived days", "\(restore.remaining) to go, done around \(finish.formatted(.dateTime.day().month(.abbreviated)))")
                }
            }
            .font(.system(size: 12))
        }
    }

    func detail(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(title)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Text(value)
                .multilineTextAlignment(.trailing)
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    var watchCard: some View {
        let watch = model.watch
        if watch.showsHeartRate || !watch.readings.isEmpty {
            let readings = watchReadings
            MenuCard {
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        MetricLabel(title: "Heart rate", symbol: watch.isLive ? "heart.fill" : "heart", tint: .metricHeart)
                        Spacer()
                        HStack(spacing: 5) {
                            if watch.isLive {
                                Circle()
                                    .frame(width: 6, height: 6)
                            }
                            Text(WatchText.pace(watch))
                        }
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(watch.isLive ? Color.statusGood : Color.secondary)
                    }
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        MetricValue(watch.heartRate.map(String.init) ?? "--", unit: "bpm", size: 30)
                        if let resting = watch.readings[.restingHeartRate] {
                            Text("Resting \(resting)")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.top, -5)
                    if !readings.isEmpty {
                        Divider()
                        Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 9) {
                            ForEach(Array(stride(from: 0, to: readings.count, by: 3)), id: \.self) { start in
                                GridRow {
                                    ForEach(start..<start + 3, id: \.self) { index in
                                        if index < readings.count {
                                            readingCell(readings[index])
                                        } else {
                                            Color.clear
                                                .gridCellUnsizedAxes([.horizontal, .vertical])
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    var watchReadings: [Reading] {
        let values = model.watch.readings
        return [
            values[.stress].map { Reading(title: "Stress", value: "\($0)") },
            values[.bodyBattery].map { Reading(title: "Body Battery", value: "\($0)") },
            values[.respiration].map { Reading(title: "Respiration", value: "\($0)", unit: "br/min") },
            values[.steps].map { Reading(title: "Steps", value: $0.formatted(), note: values[.stepGoal].map { "of \($0.formatted())" }) },
            values[.calories].map { Reading(title: "Calories", value: $0.formatted(), unit: "kcal", note: values[.activeCalories].map { "\($0.formatted()) active" }) },
            values[.floorsClimbed].map { Reading(title: "Floors", value: "\($0)") },
        ].compactMap { $0 }
    }

    func readingCell(_ reading: Reading) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(reading.title)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            MetricValue(reading.value, unit: reading.unit, size: 15)
            if let note = reading.note {
                Text(note)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    var sleepCard: some View {
        let card = model.today
        if let hours = card.sleepHours {
            MenuCard {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .bottom) {
                        VStack(alignment: .leading, spacing: 4) {
                            MetricLabel(title: "Sleep", symbol: "moon.fill", tint: .metricSleep)
                            MetricValue(duration: Int((hours * 60).rounded()), size: 26)
                        }
                        Spacer(minLength: 8)
                        Text(night(card.sleepDate))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .frame(maxHeight: .infinity, alignment: card.sleepScore == nil ? .top : .center)
                        if let score = card.sleepScore {
                            ScoreRing(score: score, tint: .metricSleep)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    if !card.sleepStages.isEmpty {
                        SleepStagesView(segments: card.sleepStages)
                    }
                }
            }
        }
    }

    @ViewBuilder
    var metricTiles: some View {
        let metrics = metrics
        let wide = metrics.count % 2 == 1
        if !metrics.isEmpty {
            VStack(spacing: 8) {
                if wide {
                    wideTile(metrics[0])
                }
                ForEach(Array(stride(from: wide ? 1 : 0, to: metrics.count, by: 2)), id: \.self) { index in
                    HStack(spacing: 8) {
                        tile(metrics[index])
                        tile(metrics[index + 1])
                    }
                    .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    var metrics: [Metric] {
        let card = model.today
        var result: [Metric] = []
        if let weight = card.weightAverage {
            result.append(Metric(title: "Weight", symbol: "scalemass.fill", tint: .metricWeight, value: weight.formatted(.number.precision(.fractionLength(1))), unit: "kg", period: "7-day avg", note: card.weightChange.map(weeklyChange)))
        }
        if let kcal = card.kcalIn, kcal > 0 {
            result.append(Metric(title: "Eaten", symbol: "fork.knife", tint: .metricFood, value: Int(kcal.rounded()).formatted(), unit: "kcal", period: "Today", note: card.proteinGrams.map { "\(Int($0.rounded()).formatted()) g protein" }))
        }
        if let status = card.hrvStatus {
            result.append(Metric(title: "HRV", symbol: "waveform.path.ecg", tint: .metricHRV, value: status.replacingOccurrences(of: "_", with: " ").capitalized, note: card.hrvAverage.map { "\($0) ms overnight" }))
        }
        if let rhr = card.restingHeartRate {
            result.append(Metric(title: "Resting HR", symbol: "heart.fill", tint: .metricHeart, value: "\(rhr)", unit: "bpm", note: card.restingHeartRateAverage.map { "\($0) bpm 7-day avg" }))
        }
        return result
    }

    func tile(_ metric: Metric) -> some View {
        MenuCard {
            VStack(alignment: .leading, spacing: 3) {
                MetricLabel(title: metric.title, symbol: metric.symbol, tint: metric.tint, trailing: metric.period)
                MetricValue(metric.value, unit: metric.unit)
                if let note = metric.note {
                    Text(note)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    func wideTile(_ metric: Metric) -> some View {
        MenuCard {
            VStack(alignment: .leading, spacing: 3) {
                MetricLabel(title: metric.title, symbol: metric.symbol, tint: metric.tint, trailing: metric.period)
                HStack(alignment: .firstTextBaseline) {
                    MetricValue(metric.value, unit: metric.unit)
                    Spacer(minLength: 8)
                    if let note = metric.note {
                        Text(note)
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    var quickActions: some View {
        HStack(spacing: 4) {
            QuickAction(title: "Export", symbol: "square.and.arrow.up") {
                open(window: "export")
            }
            .disabled(model.database == nil)
            QuickAction(title: "Data folder", symbol: "folder") {
                dismiss()
                model.openDataFolder()
            }
            QuickAction(title: "AI apps", symbol: "sparkles") {
                showSettings(.aiApps)
            }
            QuickAction(title: "Settings", symbol: "gearshape") {
                showSettings(nil)
            }
            .keyboardShortcut(",")
        }
        .padding(.top, -4)
    }

    func checkForUpdates() {
        dismiss()
        updater.checkForUpdates()
    }

    func open(window: String) {
        dismiss()
        openWindow(id: window)
        NSApp.activate(ignoringOtherApps: true)
    }

    func showSettings(_ pane: SettingsPane?) {
        if let pane {
            UserDefaults.standard.set(pane.rawValue, forKey: SettingsView.paneKey)
        }
        dismiss()
        openSettings()
        NSApp.activate(ignoringOtherApps: true)
    }

    func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named))
    }

    func weeklyChange(_ change: Double) -> String {
        guard abs(change) >= 0.05 else {
            return "No change this week"
        }
        return "\(change.formatted(.number.precision(.fractionLength(1)).sign(strategy: .always()))) kg this week"
    }

    func night(_ date: String?) -> String {
        guard let date, let day = CalendarDate(date) else {
            return "Last sleep"
        }
        return day == .today() ? "Last night" : PaceText.dayName(day.startOfDay(in: .current))
    }
}
