import Foundation
import Testing
@testable import FitVaultCore

@Suite("Settings for asking before AI apps")
struct AIPermissionTests {
    let permission = AIPermission(client: "claude-code|/Applications/A.app", name: "Claude Code in A", reads: ["sleep"], changes: ["food"])

    @Test("Asking is on for new and older settings, and off stays off")
    func saving() throws {
        let old = try JSONDecoder().decode(Settings.self, from: Data(#"{"syncIntervalHours":3}"#.utf8))
        #expect(old.askBeforeAI)
        #expect(Settings().askBeforeAI)
        #expect(old.aiPermissions.isEmpty)
        #expect(old.aiAskingSince == nil)
        let settings = Settings(askBeforeAI: false, aiPermissions: [permission], aiAskingSince: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings)) == settings)
    }

    @Test("A list that can't be read allows nothing, a switch that can't be read is an error")
    func broken() throws {
        let list = try JSONDecoder().decode(Settings.self, from: Data(#"{"askBeforeAI":true,"aiPermissions":[{"client":1}]}"#.utf8))
        #expect(list.askBeforeAI)
        #expect(list.aiPermissions.isEmpty)
        let earlier = try JSONDecoder().decode(Settings.self, from: Data(#"{"aiPermissions":[{"client":"a","name":"A","kinds":["health"],"changes":true}]}"#.utf8))
        #expect(earlier.aiPermissions.isEmpty)
        #expect(throws: DecodingError.self) {
            _ = try JSONDecoder().decode(Settings.self, from: Data(#"{"askBeforeAI":"yes"}"#.utf8))
        }
    }

    @Test("A backup carries no permissions and restoring one changes nothing here")
    func backups() {
        let here = Settings(askBeforeAI: true, aiPermissions: [permission], aiAskingSince: Date(timeIntervalSince1970: 1_800_000_000))
        #expect(here.withoutThisMac().aiPermissions.isEmpty)
        #expect(here.withoutThisMac().aiAskingSince == nil)
        let restored = here.restoring(Settings(askBeforeAI: false, aiPermissions: [AIPermission(client: "other", name: "Other", changes: ["food"])]))
        #expect(restored.askBeforeAI)
        #expect(restored.aiPermissions == [permission])
        #expect(restored.aiAskingSince == here.aiAskingSince)
    }

    @Test("Touch ID for each Allow is off at first, and a backup can't change it")
    func confirming() throws {
        #expect(!Settings().confirmsAllow)
        let here = Settings(confirmsAllow: true)
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(here)).confirmsAllow)
        #expect(here.restoring(Settings()).confirmsAllow)
        #expect(!Settings().restoring(here).confirmsAllow)
    }

    @Test("Allow lasts ten minutes at first, a period that can't be read means always asking, and a backup can't change it", arguments: AnswerPeriod.allCases)
    func answerPeriod(period: AnswerPeriod) throws {
        #expect(try JSONDecoder().decode(Settings.self, from: Data("{}".utf8)).aiAnswerPeriod == .tenMinutes)
        for broken in [#""2y""#, "10", "null"] {
            #expect(try JSONDecoder().decode(Settings.self, from: Data("{\"aiAnswerPeriod\":\(broken)}".utf8)).aiAnswerPeriod == .everyTime)
        }
        let here = Settings(aiAnswerPeriod: period)
        #expect(try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(here)).aiAnswerPeriod == period)
        #expect(here.restoring(Settings(aiAnswerPeriod: .oneDay)).aiAnswerPeriod == period)
    }

    @Test("The socket sits in the data folder, or in a private folder when the path is too long")
    func socket() {
        let short = Paths(root: URL(fileURLWithPath: "/Users/a/FitVault", isDirectory: true))
        #expect(short.aiSocket.path == "/Users/a/FitVault/ai.sock")
        let long = Paths(root: URL(fileURLWithPath: "/Users/a/" + String(repeating: "b", count: 120), isDirectory: true))
        #expect(long.aiSocket.path.utf8.count <= Paths.socketPathLimit)
        #expect(long.aiSocket == Paths(root: long.root).aiSocket)
        #expect(long.aiSocket != Paths(root: long.root.appendingPathComponent("c")).aiSocket)
    }
}
