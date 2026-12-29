import FitVaultCore
import Foundation
import GarminPersonalAPI
import GRDB
import MCP
import Testing
@testable import FitVaultMCP

private let zone = TimeZone(identifier: "Europe/Zurich")!
private let desktop = Caller(id: "claude-ai|/Applications/Claude.app", name: "Claude", application: URL(fileURLWithPath: "/Applications/Claude.app"))
private let codex = Caller(id: "codex-mcp-client|", name: "Codex")

private func at(_ text: String) -> Date {
    Timestamp.parse(text)!
}

private func day(_ text: String) -> CalendarDate {
    CalendarDate(text)!
}

private func need(_ kind: DataKind, _ from: String, _ to: String) -> DataNeed {
    DataNeed(kind, .days(day(from), day(to)))
}

@Suite("The list of what AI apps read")
struct ReadHistoryTests {
    let now = at("2026-12-29T13:30:00Z")

    func text(_ locale: String = "en_GB") -> ReadHistoryText {
        ReadHistoryText(now: now, timeZone: zone, locale: Locale(identifier: locale))
    }

    func reads(_ entries: [(String, Caller, [DataNeed], Allowance)]) throws -> [AIRead] {
        let database = try AppDatabase.inMemory()
        return try database.writer.write { db in
            for (time, caller, needs, allowed) in entries {
                try ReadHistory.add(.read(needs), from: caller, allowed: allowed, at: at(time), to: db)
            }
            return try ReadHistory.reads(db, now: now)
        }
    }

    @Test("An entry comes back as it was saved, for every kind of period")
    func roundTrip() throws {
        let database = try AppDatabase.inMemory()
        let needs = [
            need(.sleep, "2026-12-01", "2026-12-29"),
            DataNeed(.goals, .undated),
            DataNeed(.activityDetails, .activity(OneActivity(id: 7, name: "Upper “A”", date: day("2026-12-28"))), showsLocation: true),
            DataNeed(.everything, .any, showsLocation: true),
        ]
        let read = try #require(try database.writer.write { db in
            try ReadHistory.add(.read(needs, query: "SELECT secret", savedAs: "CSV files"), from: desktop, allowed: .always, at: now, to: db)
            return try ReadHistory.reads(db, now: now).first
        })
        #expect(read.needs == needs)
        #expect(read.readAt == now)
        #expect(read.client == desktop.id)
        #expect(read.app == "Claude")
        #expect(read.application?.path == "/Applications/Claude.app")
        #expect(read.allowed == .always)
        #expect(read.usesOwnQuery)
        #expect(read.savedAs == "CSV files")
        let saved = try database.writer.read { try Row.fetchAll($0, sql: "SELECT * FROM ai_read").map(\.description).joined() }
        #expect(!saved.contains("secret"))
    }

    @Test("Entries older than 30 days are hidden, and deleted with the next one or by the app")
    func old() throws {
        let database = try AppDatabase.inMemory()
        let sleep = AccessRequest.read([need(.sleep, "2026-11-01", "2026-11-01")])
        try database.writer.write { db in
            func count() throws -> Int {
                try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM ai_read") ?? 0
            }
            try ReadHistory.add(sleep, from: codex, allowed: .clicked, at: now - 30 * 86400 - 1, to: db)
            try ReadHistory.add(sleep, from: codex, allowed: .clicked, at: now - 30 * 86400, to: db)
            #expect(try count() == 2)
            #expect(try ReadHistory.reads(db, now: now).count == 1)
            try ReadHistory.removeOld(db, now: now)
            #expect(try count() == 1)
            try ReadHistory.add(sleep, from: codex, allowed: .clicked, at: now + 1, to: db)
            #expect(try count() == 1)
            try ReadHistory.clear(db)
            #expect(try count() == 0)
        }
    }

    @Test("Reads are grouped by day and app, newest first")
    func groups() throws {
        let sleep = [need(.sleep, "2026-12-29", "2026-12-29")]
        let all = try reads([
            ("2026-12-24T17:12:00Z", codex, sleep, .questionsOff),
            ("2026-12-28T20:40:00Z", desktop, sleep, .clicked),
            ("2026-12-28T23:30:00Z", codex, sleep, .always),
            ("2026-12-29T06:30:00Z", codex, sleep, .always),
            ("2026-12-29T13:02:00Z", desktop, [need(.weight, "2026-10-07", "2026-12-29")], .clicked),
            ("2026-12-29T13:09:00Z", desktop, sleep, .earlier),
        ])
        let text = text()
        let days = text.days(all)
        #expect(days.map(text.title) == ["Today", "Yesterday", "Thursday 24 December"])
        let sessions = days.flatMap(\.sessions)
        #expect(sessions.map(\.app) == ["Claude", "Codex", "Claude", "Codex"])
        #expect(sessions.map(text.times) == ["14:02 to 14:09", "00:30 to 07:30", "21:40", "18:12"])
        #expect(sessions.map(text.lastRead) == ["Today, 14:09", "Today, 07:30", "Yesterday, 21:40", "24 Dec, 18:12"])
        #expect(sessions.map(text.summary) == ["2 reads", "2 reads, always allowed", "1 read", "1 read, authorization was off"])
        #expect(sessions.map(text.kinds) == ["Weight and body composition, Sleep", "Sleep", "Sleep", "Sleep"])
        #expect(sessions.map(\.allowance) == [nil, .always, .clicked, .questionsOff])
        #expect(text.total(all) == "6 reads by 2 apps")
        #expect(text.total([all[0]]) == "1 read by 1 app")
        #expect(text.days([]).isEmpty)
    }

    @Test("More than three kinds are shortened")
    func manyKinds() throws {
        func kinds(_ kinds: [DataKind]) throws -> String {
            let text = text()
            let all = try reads([("2026-12-29T13:02:00Z", codex, kinds.map { need($0, "2026-12-29", "2026-12-29") }, .clicked)])
            return text.kinds(try #require(text.days(all).first?.sessions.first))
        }
        #expect(try kinds([.sleep, .steps, .food]) == "Sleep, Steps and calories burned, Food and water")
        #expect(try kinds([.weight, .sleep, .activities, .activityDetails]) == "Weight and body composition, Sleep and 2 more")
    }

    @Test("Each entry says what was read, with dates that stay right later")
    func details() throws {
        func entry(_ needs: [DataNeed], query: String? = nil, savedAs: String? = nil, locale: String = "en_GB") throws -> [String] {
            let database = try AppDatabase.inMemory()
            let read = try #require(try database.writer.write { db in
                try ReadHistory.add(.read(needs, query: query, savedAs: savedAs), from: codex, allowed: .clicked, at: now, to: db)
                return try ReadHistory.reads(db, now: now).first
            })
            return [text(locale).headline(read), text(locale).detail(read)]
        }
        let upper = OneActivity(id: 7, name: "Upper A", date: day("2026-12-28"))
        #expect(try entry([need(.sleep, "2026-12-29", "2026-12-29")]) == ["Sleep", "29 Dec"])
        #expect(try entry([need(.sleep, "2026-11-04", "2026-12-29")]) == ["Sleep", "4 Nov to 29 Dec"])
        #expect(try entry([need(.sleep, "2026-12-16", "2026-12-29")]) == ["Sleep", "16 to 29 Dec"])
        #expect(try entry([need(.sleep, "2026-12-16", "2026-12-29")], locale: "en_US") == ["Sleep", "Dec 16 to Dec 29"])
        #expect(try entry([need(.trainingPlan, "2026-12-21", "2027-01-03")]) == ["Training plan", "21 Dec to 3 Jan 2027"])
        #expect(try entry([DataNeed(.goals, .undated)]) == ["Goals", "All of them"])
        #expect(try entry([DataNeed(.profile, .undated)]) == ["Profile and fitness level", "All of it"])
        #expect(try entry([DataNeed(.activityDetails, .activity(upper))]) == ["All details of “Upper A”", "28 Dec, without its name"])
        #expect(try entry([DataNeed(.activityDetails, .activity(upper), showsLocation: true)]) == ["All details of “Upper A”", "28 Dec"])
        #expect(try entry([need(.steps, "2026-11-29", "2026-12-28"), need(.food, "2026-11-29", "2026-12-28")], query: "SELECT 1")
            == ["Steps and calories burned; Food and water", "29 Nov to 28 Dec, with its own query"])
        #expect(try entry([DataNeed(.everything, .any)], savedAs: "CSV files") == ["Everything in your vault", "Any date, saved as CSV files"])
    }
}
