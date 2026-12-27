import AppKit
import FitVaultCore
import GarminPersonalAPI
import SwiftUI
import UniformTypeIdentifiers

struct ExportView: View {
    @Environment(AppModel.self) private var model
    @State private var format: ExportFormat = .csv
    @State private var limitDates = false
    @State private var from = Calendar.current.date(byAdding: .month, value: -3, to: Date()) ?? Date()
    @State private var to = Date()
    @State private var running = false
    @State private var message: String?

    var body: some View {
        if model.isLocked {
            LockedView()
                .frame(width: 440)
                .bringToFront()
        } else {
            form
        }
    }

    var form: some View {
        Form {
            Picker("Format", selection: $format) {
                ForEach(ExportFormat.allCases, id: \.self) { format in
                    Text(format.title).tag(format)
                }
            }
            if format.supportsDateRange && format != .summary {
                Toggle("Only some dates", isOn: $limitDates)
                if limitDates {
                    DatePicker("From", selection: $from, in: ...to, displayedComponents: .date)
                    DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
                }
            }
            if format == .summary {
                Text("A short Markdown report of the last 12 weeks and 14 days, ready to paste into any chatbot.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                if let message {
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Spacer()
                Button(running ? "Exporting…" : "Export…") {
                    chooseDestination()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(running || model.database == nil)
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .bringToFront()
    }

    var range: (CalendarDate?, CalendarDate?) {
        guard limitDates, format.supportsDateRange, format != .summary else {
            return (nil, nil)
        }
        return (CalendarDate(from, in: .current), CalendarDate(to, in: .current))
    }

    func chooseDestination() {
        guard let database = model.database else {
            return
        }
        let exporter = model.vault.exporter(database)
        let (start, end) = range
        let panel = NSSavePanel()
        panel.nameFieldStringValue = exporter.defaultDestination(for: format, from: start, to: end).lastPathComponent
        if let type = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        let format = format
        running = true
        message = nil
        Task {
            defer { running = false }
            do {
                let result = try await exporter.export(format, from: start, to: end, destination: url)
                message = "Saved \(ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file))."
                NSWorkspace.shared.activateFileViewerSelecting([result.url])
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
