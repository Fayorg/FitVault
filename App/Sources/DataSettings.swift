import FitVaultCore
import GarminPersonalAPI
import SwiftUI

struct DataSettings: View {
    enum Group: String, CaseIterable, Identifiable {
        case activity = "Activity"
        case recovery = "Sleep and recovery"
        case body = "Body and nutrition"
        case profile = "Profile"

        var id: String { rawValue }

        var datasets: [Dataset] {
            guard self == .profile else {
                return listed
            }
            let elsewhere = Group.allCases.flatMap(\.listed)
            return listed + Dataset.allCases.filter { !elsewhere.contains($0) }
        }

        private var listed: [Dataset] {
            switch self {
            case .activity: return [.activities, .dailySummaries, .steps, .stepsIntraday, .wellnessActivities, .vo2max]
            case .recovery: return [.sleep, .sleepStages, .hrv, .hrvReadings, .heartRate, .stress, .bodyBattery, .spo2]
            case .body: return [.weight, .weightGoals, .hydration, .nutrition, .womensHealth]
            case .profile: return [.profile, .fitnessAge, .heartRateZones, .activityTypes]
            }
        }
    }

    @Environment(AppModel.self) private var model
    @State private var choice: HistoryChoice = .everything
    @State private var customStart = Date()

    var customDate: CalendarDate? {
        choice == .custom ? CalendarDate(customStart, in: .current) : nil
    }

    var historyChanged: Bool {
        choice != model.settings.historyChoice || (choice == .custom && customDate != model.settings.historyStart)
    }

    var body: some View {
        Form {
            Section {
                Picker("Sync every", selection: Binding(
                    get: { model.settings.syncIntervalHours },
                    set: { value in model.update { $0.syncIntervalHours = value } }
                )) {
                    ForEach([1, 3, 6, 12, 24], id: \.self) { hours in
                        Text(hours == 1 ? "hour" : "\(hours) hours").tag(hours)
                    }
                }
                Picker(selection: $choice) {
                    ForEach(HistoryChoice.allCases, id: \.self) { choice in
                        Text(choice.title).tag(choice)
                    }
                } label: {
                    Text("History")
                    Text(model.historySummary)
                }
                if choice == .custom {
                    DatePicker("From", selection: $customStart, in: ...Date(), displayedComponents: .date)
                }
                if historyChanged {
                    HStack(spacing: 12) {
                        SettingsNote("More history downloads with the next sync. Less history keeps what you already have.")
                        Button("Apply") {
                            Task {
                                await model.chooseHistory(choice, customStart: customDate)
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
            }
            Section("What to download") {
                ForEach(Group.allCases) { group in
                    ExpandingRow(title: group.rawValue, value: summary(group)) {
                        ForEach(group.datasets, id: \.self) { dataset in
                            toggle(dataset)
                            if dataset == .activities {
                                Toggle("Original activity files (FIT)", isOn: Binding(
                                    get: { model.settings.downloadActivityFiles },
                                    set: { value in model.update { $0.downloadActivityFiles = value } }
                                ))
                            }
                        }
                    }
                }
            }
            Section {
                LabeledContent("Data folder") {
                    Button("Show in Finder") {
                        model.openDataFolder()
                    }
                }
            }
        }
        .onAppear {
            choice = model.settings.historyChoice ?? .everything
            if let start = model.settings.historyStart {
                customStart = start.startOfDay(in: .current)
            }
        }
    }

    func summary(_ group: Group) -> String {
        var states = group.datasets.map { model.settings.isEnabled($0) }
        if group == .activity {
            states.append(model.settings.downloadActivityFiles)
        }
        let on = states.filter { $0 }.count
        return on == states.count ? "All" : "\(on) of \(states.count)"
    }

    func toggle(_ dataset: Dataset) -> some View {
        Toggle(isOn: Binding(
            get: { model.settings.isEnabled(dataset) },
            set: { value in model.update { $0.datasetOverrides[dataset.rawValue] = value } }
        )) {
            Text(name(dataset))
            if dataset.source == .connectWeb {
                Text(model.settings.connectWebEnabled ? "From Connect web" : "Needs Connect web, in Account")
            }
        }
        .disabled(!model.settings.isSourceEnabled(dataset.source))
    }

    func name(_ dataset: Dataset) -> String {
        switch dataset {
        case .stepsIntraday: return "15-minute steps"
        case .sleepStages: return "Sleep stages"
        default: return dataset.title
        }
    }
}
