import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB

public enum Allowance: String, Sendable, Hashable, CaseIterable {
    case clicked
    case earlier
    case always
    case questionsOff = "questions_off"
}

public struct AIRead: Sendable, Hashable, Identifiable {
    public let id: Int64
    public let readAt: Date
    public let client: String
    public let app: String
    public let application: URL?
    public let needs: [DataNeed]
    public let allowed: Allowance
    public let usesOwnQuery: Bool
    public let savedAs: String?
}

public enum ReadHistory {
    public static let days = 30

    private struct StoredNeed: Codable {
        struct Activity: Codable {
            let id: Int
            let name: String
            let date: CalendarDate
        }

        let kind: DataKind
        var from: CalendarDate?
        var to: CalendarDate?
        var activity: Activity?
        var anyDate: Bool?
        var showsLocation: Bool?

        init(_ need: DataNeed) {
            kind = need.kind
            showsLocation = need.showsLocation ? true : nil
            switch need.period {
            case .days(let from, let to): (self.from, self.to) = (from, to)
            case .activity(let activity): self.activity = Activity(id: activity.id, name: activity.name, date: activity.date)
            case .any: anyDate = true
            case .undated: break
            }
        }

        var need: DataNeed {
            let period: DataPeriod = if let from, let to {
                .days(from, to)
            } else if let activity {
                .activity(OneActivity(id: activity.id, name: activity.name, date: activity.date))
            } else {
                anyDate == true ? .any : .undated
            }
            return DataNeed(kind, period, showsLocation: showsLocation ?? false)
        }
    }

    static func add(_ request: AccessRequest, from caller: Caller, allowed: Allowance, at now: Date, to db: Database) throws {
        guard case .read(let needs, _, let query, let savedAs) = request else {
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try db.execute(
            sql: "INSERT INTO ai_read (read_at, client, app, app_path, data, allowed, own_query, saved_as) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
            arguments: [
                Timestamp.iso(now), caller.id, caller.name, caller.application?.path,
                String(decoding: try encoder.encode(needs.map(StoredNeed.init)), as: UTF8.self),
                allowed.rawValue, query != nil, savedAs,
            ]
        )
        try removeOld(db, now: now)
    }

    public static func reads(_ db: Database, now: Date = Date()) throws -> [AIRead] {
        try Row.fetchAll(db, sql: "SELECT * FROM ai_read WHERE read_at >= ? ORDER BY read_at DESC, id DESC", arguments: [start(now)]).map { row in
            guard let readAt = Timestamp.parse(row["read_at"]), let allowed = Allowance(rawValue: row["allowed"]) else {
                throw DatabaseError(message: "An entry can't be read.")
            }
            return AIRead(
                id: row["id"],
                readAt: readAt,
                client: row["client"],
                app: row["app"],
                application: (row["app_path"] as String?).map { URL(fileURLWithPath: $0, isDirectory: true) },
                needs: try JSONDecoder().decode([StoredNeed].self, from: Data((row["data"] as String).utf8)).map(\.need),
                allowed: allowed,
                usesOwnQuery: row["own_query"],
                savedAs: row["saved_as"]
            )
        }
    }

    public static func removeOld(_ db: Database, now: Date = Date()) throws {
        try db.execute(sql: "DELETE FROM ai_read WHERE read_at < ?", arguments: [start(now)])
    }

    public static func clear(_ db: Database) throws {
        try db.execute(sql: "DELETE FROM ai_read")
    }

    private static func start(_ now: Date) -> String {
        Timestamp.iso(now - TimeInterval(days) * 86400)
    }
}

extension VaultTools {
    static let unrecorded = ToolError("FitVault couldn't add this to the list of what AI apps read, so it didn't share the data. Try again.")

    func access(to request: AppRequest) async throws -> AccessRequest? {
        guard let tool = request.tool else {
            return nil
        }
        return try await access(to: tool, arguments: request.arguments)
    }

    func answer(_ request: AppRequest) async -> ToolAnswer {
        if let tool = request.tool {
            return await answer(tool, arguments: request.arguments)
        }
        return await ToolAnswer.catching {
            try await resource(request.resource ?? "")
        }
    }

    func answer(_ request: AppRequest, reading access: AccessRequest?, from caller: Caller, allowed: Allowance) async -> ToolAnswer {
        let answer = await answer(request)
        guard let access, !answer.isError, request.tool != "request_access" else {
            return answer
        }
        do {
            try await record(access, from: caller, allowed: allowed)
            return answer
        } catch {
            return await ToolAnswer.catching { throw error }
        }
    }

    func answerWithoutAsking(_ request: AppRequest, from caller: Caller) async -> ToolAnswer {
        do {
            return await answer(request, reading: try await access(to: request), from: caller, allowed: .questionsOff)
        } catch {
            return await ToolAnswer.catching { throw error }
        }
    }

    func record(_ access: AccessRequest, from caller: Caller, allowed: Allowance) async throws {
        guard !access.isChange else {
            return
        }
        let now = clock()
        do {
            try await writer.write { try ReadHistory.add(access, from: caller, allowed: allowed, at: now, to: $0) }
        } catch is DatabaseError {
            throw Self.unrecorded
        }
    }
}
