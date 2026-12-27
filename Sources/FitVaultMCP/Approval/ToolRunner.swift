import FitVaultCore
import Foundation
import GarminPersonalAPI
import MCP

public actor ToolRunner {
    public typealias Launcher = @Sendable () throws -> Void

    private let vault: Vault
    private let launch: Launcher?
    private let launchTimeout: Duration
    private var tools: VaultTools?

    public init(vault: Vault, launchTimeout: Duration = .seconds(20), launch: Launcher? = nil) {
        self.vault = vault
        self.launchTimeout = launchTimeout
        self.launch = launch
    }

    public nonisolated var asks: Bool {
        vault.asksBeforeAI
    }

    public nonisolated var today: CalendarDate {
        CalendarDate(Date(), in: .current)
    }

    public func call(_ name: String, arguments: [String: Value]?, client: ClientInfo) async throws -> ToolAnswer {
        try await answer(AppRequest(client: client, tool: name, arguments: arguments)) { tools in
            await tools.answer(name, arguments: arguments)
        }
    }

    public func resource(_ uri: String, client: ClientInfo) async throws -> String {
        let answer = try await answer(AppRequest(client: client, resource: uri)) { tools in
            ToolAnswer(text: try await tools.resource(uri), isError: false)
        }
        guard !answer.isError else {
            throw MCPError.internalError(answer.text)
        }
        return answer.text
    }

    private func answer(_ request: AppRequest, directly: (VaultTools) async throws -> ToolAnswer) async throws -> ToolAnswer {
        guard asks else {
            let tools: VaultTools
            do {
                tools = try openTools()
            } catch {
                return .failure("FitVault couldn't open the vault: \(error.localizedDescription)")
            }
            return try await directly(tools)
        }
        do {
            return try await askApp(request)
        } catch AppSocketError.disconnected {
            try Task.checkCancellation()
            return .failure("FitVault closed before it answered. Try again.")
        } catch let error as AppSocketError {
            return .failure(error == .notListening ? ApprovalReply.unreachable : "FitVault couldn't ask the user: \(error.localizedDescription)")
        }
    }

    private func openTools() throws -> VaultTools {
        if let tools {
            return tools
        }
        let opened = try VaultTools.open(vault: vault)
        tools = opened
        return opened
    }

    private func askApp(_ request: AppRequest) async throws -> ToolAnswer {
        let socket = vault.paths.aiSocket
        do {
            return try await AppClient.send(request, to: socket)
        } catch AppSocketError.notListening {
            guard let launch, (try? launch()) != nil else {
                throw AppSocketError.notListening
            }
        }
        let deadline = ContinuousClock.now + launchTimeout
        while ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(250))
            do {
                return try await AppClient.send(request, to: socket)
            } catch AppSocketError.notListening {
                continue
            }
        }
        throw AppSocketError.notListening
    }
}

public enum FitVaultApp {
    public static func bundle(containing executable: URL?) -> URL? {
        guard let executable = executable?.resolvingSymlinksInPath() else {
            return nil
        }
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let bundle = contents.deletingLastPathComponent()
        guard bundle.pathExtension == "app", contents.lastPathComponent == "Contents" else {
            return nil
        }
        return bundle
    }

    public static func launcher(for bundle: URL?, paths: Paths) -> ToolRunner.Launcher? {
        guard let bundle else {
            return nil
        }
        let home = paths == .standard ? [] : ["--env", "FITVAULT_HOME=\(paths.root.path)"]
        return {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = ["-g"] + home + [bundle.path]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }
    }
}
