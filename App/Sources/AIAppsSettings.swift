import AppKit
import FitVaultCore
import SwiftUI

struct AIAppsSettings: View {
    struct Row: Identifiable {
        let app: AIApp
        let installed: Bool
        let state: ConnectionState
        let applicationURL: URL?

        var id: String { app.id }
    }

    struct Note {
        let text: String
        let isError: Bool
    }

    static let environment = ConnectorEnvironment.live { identifier in
        NSWorkspace.shared.urlsForApplications(withBundleIdentifier: identifier)
    }

    static let iconSize: CGFloat = 32
    static let iconSpacing: CGFloat = 10
    static let buttonWidth: CGFloat = 92

    @Environment(AppModel.self) private var model
    @State private var rows: [Row] = []
    @State private var loaded = false
    @State private var working: Set<String> = []
    @State private var notes: [String: Note] = [:]
    @State private var copied: String?
    @State private var cliTarget = CommandLineTool.installedTarget()
    @State private var cliMessage: String?

    var connector: Connector? {
        model.mcpExecutablePath.map { Connector(server: $0, environment: Self.environment) }
    }

    var found: [Row] {
        rows.filter { $0.installed || $0.state != .notConnected }
    }

    var missing: [Row] {
        rows.filter { !$0.installed && $0.state == .notConnected }
    }

    var outdated: [Row] {
        found.filter {
            if case .otherCommand = $0.state {
                return !$0.app.isManual
            }
            return false
        }
    }

    var body: some View {
        Form {
            if let connector {
                if outdated.count > 1 {
                    Section {
                        HStack {
                            Text("\(outdated.count) apps use another copy of FitVault.")
                            Spacer()
                            Button("Update all") {
                                for row in outdated {
                                    perform(row.app, connect: true, with: connector)
                                }
                            }
                        }
                    }
                }
                Section {
                    if !loaded {
                        ProgressView()
                            .controlSize(.small)
                            .frame(maxWidth: .infinity)
                    } else if found.isEmpty {
                        Text("No supported AI apps were found on this Mac.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(found) { row in
                        appRow(row, connector)
                    }
                } header: {
                    Text("On this Mac")
                } footer: {
                    Text("FitVault runs on your Mac and nothing is exposed to the internet. When an AI app uses a FitVault tool, the result becomes part of your conversation and goes to that app's provider, like anything else you type. Chats that run in the cloud, such as regular ChatGPT chats, can't reach FitVault.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !missing.isEmpty {
                    Section {
                        ForEach(missing) { row in
                            missingRow(row, connector)
                        }
                    } header: {
                        Text("Not found on this Mac")
                    } footer: {
                        Text("Installed somewhere FitVault can't see? Copy the config and add it in the app.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Other apps") {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Any app that can run a local MCP server can use FitVault. Most accept this config:")
                            .fixedSize(horizontal: false, vertical: true)
                        snippet(connector.snippet(for: .other), id: "other")
                    }
                    .padding(.vertical, 2)
                }
            } else {
                Section {
                    Text("This build doesn't include fitvault-mcp, so AI apps can't be connected from here. Use 'fitvault ai' in a terminal instead.")
                        .foregroundStyle(.secondary)
                }
            }
            AIPrivacySection()
            Section {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("fitvault")
                            .font(.body.monospaced())
                        Text(cliTarget == model.cliExecutablePath ? "Installed in ~/.local/bin" : "Not installed")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Button {
                        guard let path = model.cliExecutablePath else { return }
                        do {
                            try CommandLineTool.install(pointingTo: path)
                            cliTarget = CommandLineTool.installedTarget()
                            cliMessage = nil
                        } catch {
                            cliMessage = error.localizedDescription
                        }
                    } label: {
                        Text("Install").frame(minWidth: Self.buttonWidth - 24)
                    }
                    .disabled(model.cliExecutablePath == nil || cliTarget == model.cliExecutablePath)
                }
                .padding(.vertical, 2)
            } header: {
                Text("Command-line tool")
            } footer: {
                Text(cliMessage ?? "Lets you run 'fitvault ai' and the other commands in a terminal.")
                    .font(.caption)
                    .foregroundStyle(cliMessage == nil ? Color.secondary : Color.red)
            }
        }
        .formStyle(.grouped)
        .frame(minHeight: 560)
        .task {
            await reload()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await reload() }
        }
    }

    func appRow(_ row: Row, _ connector: Connector) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: Self.iconSpacing) {
                icon(row)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.app.name)
                    status(row)
                }
                Spacer(minLength: 12)
                ZStack {
                    if working.contains(row.app.id) {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        action(row, connector)
                    }
                }
                .frame(minWidth: Self.buttonWidth, alignment: .trailing)
            }
            if let note = notes[row.app.id] {
                Text(note.text)
                    .font(.caption)
                    .foregroundStyle(note.isError ? Color.red : Color.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, Self.iconSize + Self.iconSpacing)
                    .padding(.trailing, Self.buttonWidth + 12)
            }
        }
        .padding(.vertical, 2)
        .help(row.app.summary)
        .contextMenu {
            Button("Copy config") {
                copy(connector.snippet(for: row.app), id: row.app.id)
            }
            if let file = connector.configFile(for: row.app), FileManager.default.fileExists(atPath: file.path) {
                Button("Show config file in Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([file])
                }
            }
            if row.state != .notConnected, !row.app.isManual {
                Button("Disconnect") {
                    perform(row.app, connect: false, with: connector)
                }
            }
        }
    }

    @ViewBuilder
    func action(_ row: Row, _ connector: Connector) -> some View {
        if row.app.isManual {
            rowButton(copied == row.app.id ? "Copied" : "Copy config") {
                copy(connector.snippet(for: row.app), id: row.app.id)
                notes[row.app.id] = Note(text: connector.instructions(for: row.app), isError: false)
            }
        } else {
            switch row.state {
            case .connected:
                rowButton("Disconnect") {
                    perform(row.app, connect: false, with: connector)
                }
            case .otherCommand:
                rowButton("Update", prominent: true) {
                    perform(row.app, connect: true, with: connector)
                }
            case .notConnected:
                rowButton("Connect", prominent: true) {
                    perform(row.app, connect: true, with: connector)
                }
            case .unreadable:
                rowButton(copied == row.app.id ? "Copied" : "Copy config") {
                    copy(connector.snippet(for: row.app), id: row.app.id)
                    notes[row.app.id] = Note(text: connector.instructions(for: row.app), isError: false)
                }
            }
        }
    }

    @ViewBuilder
    func rowButton(_ title: String, prominent: Bool = false, action: @escaping () -> Void) -> some View {
        let button = Button(action: action) {
            Text(title)
                .frame(minWidth: Self.buttonWidth - 24)
        }
        if prominent {
            button.buttonStyle(.borderedProminent)
        } else {
            button.buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    func status(_ row: Row) -> some View {
        switch row.state {
        case .connected:
            statusLine("Connected", symbol: "checkmark.circle.fill", tint: .green)
        case .otherCommand(let command):
            statusLine("Uses another copy of FitVault", symbol: "exclamationmark.triangle.fill", tint: .orange)
                .help(command)
        case .notConnected:
            Text("Not connected")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .unreadable(let message):
            statusLine(message, symbol: "xmark.octagon.fill", tint: .red)
        }
    }

    func statusLine(_ text: String, symbol: String, tint: Color) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .imageScale(.small)
            Text(text)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
        .font(.caption)
    }

    func missingRow(_ row: Row, _ connector: Connector) -> some View {
        HStack(spacing: Self.iconSpacing) {
            placeholderIcon
                .opacity(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.app.name)
                Text(row.app.summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 12)
            rowButton(copied == row.app.id ? "Copied" : "Copy config") {
                copy(connector.snippet(for: row.app), id: row.app.id)
            }
            .frame(minWidth: Self.buttonWidth, alignment: .trailing)
            .help(connector.instructions(for: row.app))
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    func icon(_ row: Row) -> some View {
        if let url = row.applicationURL {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                .resizable()
                .interpolation(.high)
                .frame(width: Self.iconSize, height: Self.iconSize)
        } else {
            placeholderIcon
        }
    }

    var placeholderIcon: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.secondary.opacity(0.14))
            .frame(width: Self.iconSize - 6, height: Self.iconSize - 6)
            .overlay {
                Image(systemName: "apple.terminal")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
            }
            .frame(width: Self.iconSize, height: Self.iconSize)
    }

    func snippet(_ text: String, id: String) -> some View {
        ZStack(alignment: .topTrailing) {
            Text(text)
                .font(.system(.caption, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Button(copied == id ? "Copied" : "Copy") {
                copy(text, id: id)
            }
            .controlSize(.small)
            .padding(6)
        }
    }

    func copy(_ text: String, id: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        copied = id
    }

    func perform(_ app: AIApp, connect: Bool, with connector: Connector) {
        working.insert(app.id)
        notes[app.id] = nil
        Task {
            do {
                let outcome = connect ? try await connector.connect(app) : try await connector.disconnect(app)
                notes[app.id] = message(outcome, app: app, connecting: connect).map { Note(text: $0, isError: false) }
            } catch {
                notes[app.id] = Note(text: error.localizedDescription, isError: true)
            }
            working.remove(app.id)
            await reload()
        }
    }

    func message(_ outcome: ConnectOutcome, app: AIApp, connecting: Bool) -> String? {
        switch (outcome, connecting) {
        case (.openedApp, _):
            return app.reloadHint ?? "Finish adding FitVault in \(app.name)."
        case (.changed(let backup), true):
            let parts = [app.reloadHint, backup == nil ? nil : "Your previous config was backed up."].compactMap { $0 }
            return parts.isEmpty ? nil : parts.joined(separator: " ")
        case (.changed(let backup), false):
            return backup == nil ? nil : "Your previous config was backed up."
        case (.unchanged, _):
            return nil
        }
    }

    func reload() async {
        guard let connector else {
            loaded = true
            return
        }
        var result: [Row] = []
        for app in AIApp.all where app != .other {
            let installed = await connector.isInstalled(app)
            let state = await connector.state(of: app)
            result.append(Row(app: app, installed: installed, state: state, applicationURL: connector.applicationURL(for: app)))
        }
        rows = result
        loaded = true
    }
}
