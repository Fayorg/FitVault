import AppKit
import FitVaultCore
import GarminPersonalAPI
import SwiftUI

struct OnboardingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openWindow) private var openWindow
    @State private var key = ""
    @State private var checkingKey = false
    @State private var keyMessage: String?
    @State private var keyOK = false
    @State private var choice: HistoryChoice = .everything
    @State private var setsPassword = false
    @State private var customStart = Calendar.current.date(byAdding: .year, value: -1, to: Date()) ?? Date()

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Welcome to FitVault")
                    .font(.title2.weight(.semibold))
                Text("FitVault keeps a private copy of your Garmin Connect data on this Mac.")
                    .foregroundStyle(.secondary)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Garmin Personal API key")
                        .font(.headline)
                    if model.keySource != nil, key.isEmpty {
                        Label("Key found in \(model.keySource?.rawValue ?? "")", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                    }
                    HStack {
                        SecureField(model.keySource == nil ? "Paste your key" : "Paste a different key (optional)", text: $key)
                            .textFieldStyle(.roundedBorder)
                        Button(checkingKey ? "Checking…" : "Save") {
                            Task { await saveKey() }
                        }
                        .disabled(key.trimmingCharacters(in: .whitespaces).isEmpty || checkingKey)
                    }
                    Text("The key is stored in your Keychain and only sent to Garmin.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let keyMessage {
                        Text(keyMessage)
                            .font(.caption)
                            .foregroundStyle(keyOK ? Color.green : Color.red)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox {
                VStack(alignment: .leading, spacing: 8) {
                    Text("2. How much history should FitVault download?")
                        .font(.headline)
                    Picker("History", selection: $choice) {
                        ForEach(HistoryChoice.allCases, id: \.self) { choice in
                            Text(choice.title).tag(choice)
                        }
                    }
                    .pickerStyle(.radioGroup)
                    .labelsHidden()
                    if choice == .custom {
                        DatePicker("Start date", selection: $customStart, in: ...Date(), displayedComponents: .date)
                    }
                    Text(choice == .everything
                        ? "FitVault finds where your data starts on its own. The first download runs in the background and can take about an hour. You can change this later."
                        : "The first download runs in the background and can take about an hour for several years of data. You can change this later.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Optional: 15-minute steps and sleep stage timelines through Garmin Connect web (unofficial) can be turned on later in Settings.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            GroupBox {
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("3. Lock FitVault (optional)")
                            .font(.headline)
                        if model.vault.lock.isOn {
                            Label("FitVault asks for your password or PIN when it starts", systemImage: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                        } else {
                            Text("With a password or a 4 to 6-digit PIN, other programs can't read your data or backups. You can also set it later in Settings.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 0)
                    if model.settings.backupEncryption == nil {
                        Button("Set a password…") {
                            setsPassword = true
                        }
                        .disabled(!model.canChangeLock)
                    }
                }
                .padding(6)
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            HStack {
                Button("Restore from a backup…") {
                    openWindow(id: "restore")
                }
                .help("Bring back your data on a new Mac, instead of downloading it again")
                Spacer()
                Button("Start") {
                    Task { await finish() }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(model.keySource == nil)
            }
        }
        .padding(24)
        .frame(width: 480)
        .onAppear {
            showCurrentChoice()
            NSApp.activate(ignoringOtherApps: true)
        }
        .sheet(isPresented: $setsPassword) {
            SecuritySetupSheet()
        }
        .onChange(of: model.settings.historyStart) {
            showCurrentChoice()
        }
    }

    func showCurrentChoice() {
        if let current = model.settings.historyChoice {
            choice = current
        }
        if let start = model.settings.historyStart {
            customStart = start.startOfDay(in: .current)
        }
    }

    func saveKey() async {
        checkingKey = true
        defer { checkingKey = false }
        do {
            let expiry = try await model.saveKey(key)
            key = ""
            keyOK = true
            keyMessage = "Key works. Access token valid until \(expiry.formatted(date: .abbreviated, time: .shortened))."
        } catch {
            keyOK = false
            keyMessage = error.localizedDescription
        }
    }

    func finish() async {
        if !key.trimmingCharacters(in: .whitespaces).isEmpty {
            await saveKey()
            guard keyOK else {
                return
            }
        }
        let start = choice == .custom ? CalendarDate(customStart, in: .current) : nil
        await model.chooseHistory(choice, customStart: start)
        guard !model.needsOnboarding else {
            return
        }
        dismissWindow(id: "onboarding")
        model.sync()
    }
}
