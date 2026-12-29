import FitVaultCore
import FitVaultMCP
import Foundation

extension AppModel {
    func aiReads() async throws -> [AIRead] {
        guard let database else {
            return []
        }
        return try await database.writer.read { try ReadHistory.reads($0) }
    }

    func clearAIReads() async throws {
        try await database?.writer.write { try ReadHistory.clear($0) }
    }

    func removeOldAIReads() async {
        try? await database?.writer.write { try ReadHistory.removeOld($0) }
    }
}
