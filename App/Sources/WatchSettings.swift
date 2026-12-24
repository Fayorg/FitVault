import AppKit
import FitVaultLive
import SwiftUI

struct WatchSettings: View {
    static let checkChoices = [15, 30, 60, 120, 300, 900]
    static let pauseChoices = [1, 5, 10, 15, 30, 0]

    @Environment(AppModel.self) private var model

    var watch: WatchConnection {
        model.watch
    }

    var body: some View {
        Form {
            PaneHeader(
                pane: .watch,
                title: "Live watch data",
                text: "Shows your heart rate in the menu bar. Readings come over Bluetooth, stay on this Mac and aren't saved."
            ) {
                Toggle("Connect to my watch", isOn: Binding(
                    get: { model.settings.watchConnection },
                    set: { value in model.update { $0.watchConnection = value } }
                ))
                .labelsHidden()
            }
            if model.settings.watchConnection {
                watchSection
                if isPaired {
                    prioritySection
                    connectionSection
                }
                broadcastSection
            }
        }
    }

    var isPaired: Bool {
        model.settings.watchName != nil && model.settings.watchPairing
    }

    var watchSection: some View {
        Section("Your watch") {
            switch watch.status {
            case .bluetoothOff:
                problem("Bluetooth is off", "Turn it on in Control Center.")
            case .notAllowed:
                SettingsRow(title: "FitVault isn't allowed to use Bluetooth") {
                    warningTile
                } control: {
                    Button("Open Privacy Settings") {
                        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Bluetooth") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                }
            case .unsupported:
                problem("Not available on this Mac", "This Mac doesn't support Bluetooth Low Energy.")
            case .unavailable:
                problem("The Bluetooth helper is missing", "Reinstall FitVault to get it back.")
            default:
                if let name = model.settings.watchName {
                    chosenWatch(name)
                } else {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text("Start the heart rate broadcast on your watch to find it")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(watch.sensors) { sensor in
                        LabeledContent(sensor.name) {
                            Button("Use") {
                                model.useWatch(sensor)
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    func chosenWatch(_ name: String) -> some View {
        SettingsRow(
            title: name,
            detail: WatchText.status(watch),
            detailStyle: watch.hasReadings ? AnyShapeStyle(Color.statusGood) : AnyShapeStyle(.secondary)
        ) {
            IconTile(symbol: "applewatch", color: .blue, size: 28)
        } control: {
            Button("Forget") {
                model.forgetWatch()
            }
            .help("Forget this watch")
        }
        .monospacedDigit()
        if let source = watch.source, watch.hasReadings {
            sourceRow(source)
        }
        Toggle(isOn: Binding(
            get: { model.settings.watchPairing },
            set: { value in model.update { $0.watchPairing = value } }
        )) {
            Text("Pair this Mac with the watch")
            Text("For Garmin watches. Adds stress, Body Battery, respiration, steps, calories and floors, and works without the broadcast. When both are available, FitVault uses the pairing.")
        }
        if model.settings.watchPairing {
            pairingStatus
        }
    }

    func sourceRow(_ source: WatchSource) -> some View {
        LabeledContent {
            Label(WatchText.name(source), systemImage: WatchText.symbol(source))
                .foregroundStyle(.secondary)
        } label: {
            Text("Readings come from")
            if let detail = WatchText.detail(source, watch: watch, isPaired: isPaired) {
                Text(detail)
            }
        }
    }

    @ViewBuilder
    var pairingStatus: some View {
        switch watch.pairing {
        case .paired:
            EmptyView()
        case .requesting:
            Label("Check that the code on the Mac matches the watch, then accept it on both.", systemImage: "lock.open")
                .foregroundStyle(Color.statusWarning)
        case .refused:
            SettingsRow(title: "Pairing didn't finish", detail: "If the watch was reset or paired again, remove it under System Settings > Bluetooth first.") {
                Button("Try again") {
                    watch.retryPairing()
                }
            }
        case nil:
            SettingsNote("Pairs the next time FitVault reaches the watch. Start the broadcast to do it now.")
        }
    }

    var prioritySection: some View {
        Section {
            ExplanationRow(
                symbol: "arrow.left.arrow.right",
                title: "One at a time",
                text: "Your watch talks to your phone or to this Mac, not both. Whoever connects first keeps it."
            )
            ExplanationRow(
                symbol: "iphone",
                title: "While your phone is connected",
                text: "FitVault waits until your phone is out of reach or its Bluetooth is off."
            )
            ExplanationRow(
                symbol: "laptopcomputer",
                title: "While FitVault is connected",
                text: "Your phone can't connect, even right next to the watch. The watch gets no calls or messages, and Garmin Connect can't sync."
            )
            ExplanationRow(
                symbol: "dot.radiowaves.left.and.right",
                title: "While the watch broadcasts your heart rate",
                text: "Both can connect. You get live readings here and your phone keeps working."
            )
        } header: {
            Text("Who gets the watch")
        } footer: {
            SettingsNote("Below, you choose how long FitVault keeps the watch.", page: "watch")
        }
    }

    var connectionSection: some View {
        Section("When your phone isn't connected") {
            ChoiceRow(
                title: "Check in now and then",
                text: "Connects for about a second, then lets go. Choose this if your phone is usually with you.",
                isSelected: !model.settings.watchStaysConnected
            ) {
                model.update { $0.watchStaysConnected = false }
            }
            ChoiceRow(
                title: "Stay connected",
                text: "Keeps the connection, so readings are live. Choose this if your phone is often away or off. The watch uses more battery.",
                isSelected: model.settings.watchStaysConnected
            ) {
                model.update { $0.watchStaysConnected = true }
            }
            if model.settings.watchStaysConnected {
                Picker(selection: Binding(
                    get: { model.settings.watchPauseMinutes },
                    set: { value in model.update { $0.watchPauseMinutes = value } }
                )) {
                    ForEach(Self.pauseChoices, id: \.self) { minutes in
                        Text(minutes == 0 ? "Never" : WatchText.every(minutes * 60)).tag(minutes)
                    }
                } label: {
                    Text("Let your phone connect")
                    if model.settings.watchPauseMinutes == 0 {
                        Text("Your phone can't get the watch back while FitVault runs, even when you're holding it. Calls, messages and Garmin Connect syncs wait.")
                            .foregroundStyle(Color.statusWarning)
                    } else {
                        Text("Your phone can't ask for its turn, so FitVault lets go for \(WatchSchedule.pauseLength) seconds. If your phone is near, it connects and keeps the watch. If not, FitVault comes back. Shorter gets your phone back sooner, longer means fewer gaps in your readings.")
                    }
                }
            } else {
                Picker("Refresh", selection: Binding(
                    get: { model.settings.watchCheckSeconds },
                    set: { value in model.update { $0.watchCheckSeconds = value } }
                )) {
                    ForEach(Self.checkChoices, id: \.self) { seconds in
                        Text(WatchText.every(seconds)).tag(seconds)
                    }
                }
            }
        }
    }

    var broadcastSection: some View {
        Section("Heart rate broadcast") {
            VStack(alignment: .leading, spacing: 4) {
                Text(isPaired ? "For live readings while your phone is connected, start **Broadcast Heart Rate** on the watch." : "Start **Broadcast Heart Rate** on the watch each time you want live readings.")
                    .fixedSize(horizontal: false, vertical: true)
                SettingsNote("On most Garmin watches it's under Sensors & Accessories > Wrist Heart Rate. It runs until you press STOP and uses more battery.")
            }
        }
    }

    var warningTile: some View {
        IconTile(symbol: "exclamationmark.triangle.fill", color: .orange, size: 28)
    }

    func problem(_ title: String, _ detail: String) -> some View {
        SettingsRow(title: title, detail: detail) {
            warningTile
        } control: {
            EmptyView()
        }
    }
}
