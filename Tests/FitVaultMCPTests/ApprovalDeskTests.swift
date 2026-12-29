import FitVaultCore
import Foundation
import GarminPersonalAPI
import Testing
@testable import FitVaultMCP

private let today = CalendarDate("2026-12-16")!
private let claude = Caller(id: "claude", name: "Claude")
private let codex = Caller(id: "codex", name: "Codex")

private func nights(_ count: Int, _ kind: DataKind = .sleep) -> AccessRequest {
    .read([DataNeed(kind, .days(today.adding(days: 1 - count), today))])
}

private func meal(_ name: String) -> AccessRequest {
    change(.food, "log a meal", name)
}

private func change(_ kind: DataKind, _ title: String, _ name: String, deletes: Bool = false) -> AccessRequest {
    .change(DataChange(kind: kind, deletes: deletes, title: title, lines: [name], fingerprint: name))
}

private func details(_ id: Int, _ name: String, showsLocation: Bool = false) -> AccessRequest {
    .read([DataNeed(.activityDetails, .activity(OneActivity(id: id, name: name, date: today)), showsLocation: showsLocation)])
}

private func list(showsLocation: Bool) -> AccessRequest {
    .read([DataNeed(.activities, .days(today, today), showsLocation: showsLocation)])
}

@Suite("Answers that are remembered")
struct ApprovalBookTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func standing(_ book: ApprovalBook, _ request: AccessRequest, client: String = "claude", after seconds: TimeInterval = 0) -> ApprovalBook.Standing {
        book.standing(of: request, client: client, now: now + seconds)
    }

    @Test("Allow covers the same data and shorter periods for ten minutes, for one app")
    func allow() {
        var book = ApprovalBook()
        book.record(.allow, for: nights(7), client: "claude", name: "Claude", now: now)
        #expect(standing(book, nights(7), after: 599) == .allowed)
        #expect(standing(book, nights(1)) == .allowed)
        #expect(standing(book, nights(8)) == .unknown)
        #expect(standing(book, nights(7, .weight)) == .unknown)
        #expect(standing(book, nights(7), client: "codex") == .unknown)
        #expect(standing(book, nights(7), after: 600) == .unknown)
        #expect(standing(book, meal("Oats")) == .unknown)
    }

    @Test("Allow for one hour covers any date")
    func allowLonger() {
        var book = ApprovalBook()
        book.record(.allowLonger, for: nights(1), client: "claude", name: "Claude", now: now)
        #expect(standing(book, nights(300), after: 3599) == .allowed)
        #expect(standing(book, nights(1, .food)) == .unknown)
        #expect(standing(book, nights(1), after: 3600) == .unknown)
        #expect(standing(book, meal("Oats")) == .unknown)
    }

    @Test("Allow lasts as long as chosen, and Allow longer at least an hour", arguments: [
        (AnswerPeriod.tenMinutes, 600.0, 3600.0), (.thirtyMinutes, 1800, 3600), (.oneHour, 3600, 3600), (.fourHours, 14400, 14400), (.oneDay, 86400, 86400),
    ])
    func periods(period: AnswerPeriod, allow: TimeInterval, longer: TimeInterval) {
        func book(_ choice: ApprovalChoice, _ request: AccessRequest) -> ApprovalBook {
            var book = ApprovalBook()
            book.period = period
            book.record(choice, for: request, client: "claude", name: "Claude", now: now)
            return book
        }
        #expect(standing(book(.allow, nights(7)), nights(7), after: allow - 1) == .allowed)
        #expect(standing(book(.allow, nights(7)), nights(7), after: allow) == .unknown)
        #expect(standing(book(.allow, nights(7)), nights(8)) == .unknown)
        for (request, other) in [(nights(1), nights(300)), (meal("Oats"), meal("Rice"))] {
            #expect(standing(book(.allowLonger, request), other, after: longer - 1) == .allowed)
            #expect(standing(book(.allowLonger, request), other, after: longer) == .unknown)
        }
        #expect(standing(book(.refuse, nights(7)), nights(7), after: 599) == .refused)
        #expect(standing(book(.refuse, nights(7)), nights(7), after: 600) == .unknown)
        #expect(standing(book(.allow, meal("Oats")), meal("Rice")) == .unknown)
    }

    @Test("Always asking remembers nothing beyond the one request, and uses no saved permission")
    func everyTime() {
        var book = ApprovalBook()
        book.period = .everyTime
        book.permissions = [AIPermission(client: "claude", name: "Claude", reads: ["sleep"], changes: ["food"])]
        #expect(standing(book, nights(1)) == .unknown)
        #expect(standing(book, meal("Oats")) == .unknown)
        let saved = book.permissions
        for choice in [ApprovalChoice.allow, .allowLonger, .allowAlways, .refuse] {
            for request in [nights(7), meal("Oats")] {
                book.record(choice, for: request, client: "claude", name: "Claude", now: now)
                #expect(standing(book, request) == (choice == .refuse ? .refused : .allowed))
                #expect(standing(book, request, client: "codex") == .unknown)
                #expect(standing(book, request, after: 600) == .unknown)
                #expect(standing(book, nights(1)) == .unknown)
                #expect(standing(book, meal("Rice")) == .unknown)
                book.use(request, client: "claude")
                #expect(standing(book, request) == .unknown)
                #expect(book.isEmpty)
            }
        }
        #expect(book.permissions == saved)
        book.period = .tenMinutes
        #expect(standing(book, nights(1)) == .allowed)
    }

    @Test("Always is saved per app and adds up")
    func allowAlways() {
        var book = ApprovalBook()
        book.record(.allowAlways, for: nights(1), client: "claude", name: "Claude", now: now)
        book.record(.allowAlways, for: nights(1, .food), client: "claude", name: "Claude", now: now)
        #expect(book.permissions == [AIPermission(client: "claude", name: "Claude", reads: ["sleep", "food"])])
        #expect(standing(book, nights(300), after: 1_000_000) == .allowed)
        #expect(standing(book, meal("Oats")) == .unknown)
        book.record(.allowAlways, for: meal("Oats"), client: "claude", name: "Claude", now: now)
        #expect(standing(book, meal("Rice"), after: 1_000_000) == .allowed)
        #expect(standing(book, meal("Rice"), client: "codex") == .unknown)
        book.permissions = []
        #expect(standing(book, nights(1)) == .unknown)
    }

    @Test("Allowing changes covers one kind of data, and never deleting", arguments: [ApprovalChoice.allowLonger, .allowAlways])
    func changes(choice: ApprovalChoice) {
        var book = ApprovalBook()
        book.record(choice, for: meal("Oats"), client: "claude", name: "Claude", now: now)
        #expect(standing(book, meal("Rice"), after: 60) == .allowed)
        #expect(standing(book, change(.notes, "add a note", "Tired"), after: 60) == .unknown)
        #expect(standing(book, change(.food, "delete a meal", "Oats 2", deletes: true), after: 60) == .unknown)
        #expect(standing(book, nights(1, .food), after: 60) == .unknown)
        let saved = book.permissions
        book.record(choice, for: change(.notes, "delete a note", "Tired", deletes: true), client: "claude", name: "Claude", now: now)
        #expect(book.permissions == saved)
        #expect(standing(book, change(.notes, "delete a note", "Sore", deletes: true)) == .unknown)
        #expect(standing(book, change(.notes, "add a note", "Fine")) == .unknown)
    }

    @Test("Goals and profile have no dates, and an old period never opens them")
    func undated() {
        var book = ApprovalBook()
        let goals = AccessRequest.read([DataNeed(.goals, .undated)])
        book.record(.allow, for: nights(3000, .goals), client: "claude", name: "Claude", now: now)
        #expect(standing(book, goals) == .unknown)
        book.record(.allow, for: goals, client: "claude", name: "Claude", now: now)
        #expect(standing(book, goals) == .allowed)
    }

    @Test("A refusal covers the same and larger requests, smaller ones ask again")
    func refuse() {
        var book = ApprovalBook()
        book.record(.refuse, for: nights(7), client: "claude", name: "Claude", now: now)
        #expect(standing(book, nights(7)) == .refused)
        #expect(standing(book, nights(30)) == .refused)
        #expect(standing(book, .read([DataNeed(.everything, .any)])) == .refused)
        #expect(standing(book, nights(1)) == .unknown)
        #expect(standing(book, nights(7), client: "codex") == .unknown)
        #expect(standing(book, nights(7), after: 600) == .unknown)
        book.record(.allow, for: nights(30), client: "claude", name: "Claude", now: now)
        #expect(standing(book, nights(7)) == .allowed)
    }

    @Test("Everything covers each kind, and no kind covers everything")
    func everything() {
        var book = ApprovalBook()
        book.record(.allowLonger, for: nights(1), client: "claude", name: "Claude", now: now)
        #expect(standing(book, .read([DataNeed(.everything, .any)])) == .unknown)
        book.record(.allow, for: .read([DataNeed(.everything, .any)]), client: "claude", name: "Claude", now: now)
        #expect(standing(book, nights(30, .weight)) == .allowed)
        #expect(standing(book, meal("Oats")) == .unknown)
    }

    @Test("Forgetting clears answers but keeps what is always allowed")
    func forget() {
        var book = ApprovalBook()
        book.record(.allow, for: nights(7), client: "claude", name: "Claude", now: now)
        book.record(.refuse, for: meal("Oats"), client: "claude", name: "Claude", now: now)
        book.record(.allowAlways, for: nights(1, .food), client: "claude", name: "Claude", now: now)
        book.forget()
        #expect(book.isEmpty)
        #expect(standing(book, nights(7)) == .unknown)
        #expect(standing(book, nights(7, .food)) == .allowed)
    }
}

@MainActor
@Suite("Asking the user")
struct ApprovalDeskTests {
    static let long = Duration.ample
    static let short = Duration.milliseconds(80)

    func ask(_ desk: ApprovalDesk, _ request: AccessRequest, from caller: Caller = claude, shows count: Int) async -> Task<ApprovalDesk.Answer, Never> {
        let call = Task { await desk.ask(request, from: caller) }
        #expect(await eventually { desk.pending.count == count })
        return call
    }

    @Test("Allow answers the call and the next one doesn't ask")
    func allow() async {
        let desk = ApprovalDesk(patience: Self.long)
        let call = await ask(desk, nights(7), shows: 1)
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await call.value == .allowed(.clicked))
        #expect(desk.pending.isEmpty)
        #expect(await desk.ask(nights(3), from: claude) == .allowed(.earlier))
    }

    @Test("Don't allow answers the call and the next one doesn't ask")
    func refuse() async {
        let desk = ApprovalDesk(patience: Self.long)
        let call = await ask(desk, nights(7), shows: 1)
        desk.answer([desk.pending[0].id], with: .refuse)
        #expect(await call.value == .refused)
        #expect(await desk.ask(nights(7), from: claude) == .refused)
        #expect(desk.pending.isEmpty)
    }

    @Test("Two calls for the same data share one question")
    func sameQuestion() async {
        let desk = ApprovalDesk(patience: Self.long)
        let first = await ask(desk, nights(7), shows: 1)
        let second = Task { await desk.ask(nights(7), from: claude) }
        try? await Task.sleep(for: .milliseconds(50))
        #expect(desk.pending.count == 1)
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await first.value == .allowed(.clicked))
        #expect(await second.value == .allowed(.clicked))
    }

    @Test("Allowing a longer period also answers shorter ones, but not another app's")
    func coveredQuestions() async {
        let desk = ApprovalDesk(patience: Self.long)
        let long = await ask(desk, nights(30), shows: 1)
        let short = await ask(desk, nights(7), shows: 2)
        let other = await ask(desk, nights(7), from: codex, shows: 3)
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await long.value == .allowed(.clicked))
        #expect(await short.value == .allowed(.clicked))
        #expect(desk.pending.map(\.caller) == [codex])
        desk.answer([desk.pending[0].id], with: .refuse)
        #expect(await other.value == .refused)
    }

    @Test("One Allow is one change, even when the same change comes twice")
    func oneChange() async {
        let desk = ApprovalDesk(patience: Self.long)
        let first = await ask(desk, meal("Oats"), shows: 1)
        let second = await ask(desk, meal("Oats"), shows: 2)
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await first.value == .allowed(.clicked))
        #expect(desk.pending.count == 1)
        desk.answer([desk.pending[0].id], with: .refuse)
        #expect(await second.value == .refused)
    }

    @Test("A change allowed after the call gave up runs once")
    func lateChange() async {
        let desk = ApprovalDesk(patience: Self.short, stay: Self.long)
        #expect(await desk.ask(meal("Oats"), from: claude) == .waiting)
        #expect(desk.pending.map(\.callIsWaiting) == [false])
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await desk.ask(meal("Rice"), from: claude) == .waiting)
        #expect(await desk.ask(meal("Oats"), from: claude) == .allowed(.clicked))
        #expect(await desk.ask(meal("Oats"), from: claude) == .waiting)
    }

    @Test("Without an answer the call ends, the question stays for a while")
    func timeout() async {
        let desk = ApprovalDesk(patience: Self.short, stay: .milliseconds(400))
        #expect(await desk.ask(nights(7), from: claude) == .waiting)
        #expect(desk.pending.count == 1)
        let again = Task { await desk.ask(nights(7), from: claude) }
        #expect(await eventually { desk.pending.first?.callIsWaiting == true })
        #expect(desk.pending.count == 1)
        #expect(await again.value == .waiting)
        #expect(await eventually { desk.pending.isEmpty })
    }

    @Test("Answering late counts for the next call")
    func lateAnswer() async {
        let desk = ApprovalDesk(patience: Self.short, stay: Self.long)
        #expect(await desk.ask(nights(7), from: claude) == .waiting)
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await desk.ask(nights(7), from: claude) == .allowed(.earlier))
    }

    @Test("The same change allowed twice after the calls gave up runs twice")
    func lateChanges() async {
        let desk = ApprovalDesk(patience: .milliseconds(300), stay: Self.long)
        let calls = (1...2).map { _ in Task { await desk.ask(meal("Oats"), from: claude) } }
        for call in calls {
            #expect(await call.value == .waiting)
        }
        #expect(desk.pending.count == 2)
        desk.answer(Set(desk.pending.map(\.id)), with: .allow)
        #expect(await desk.ask(meal("Oats"), from: claude, patience: Self.short) == .allowed(.clicked))
        #expect(await desk.ask(meal("Oats"), from: claude, patience: Self.short) == .allowed(.clicked))
        #expect(await desk.ask(meal("Oats"), from: claude, patience: Self.short) == .waiting)
    }

    @Test("Always asking shows every request again, whatever the answer was", arguments: [ApprovalChoice.allow, .refuse])
    func everyTime(choice: ApprovalChoice) async {
        let desk = ApprovalDesk(patience: Self.long)
        desk.period = .everyTime
        let answer = choice == .refuse ? ApprovalDesk.Answer.refused : .allowed(.clicked)
        for _ in 1...3 {
            let call = await ask(desk, nights(7), shows: 1)
            desk.answer([desk.pending[0].id], with: choice)
            #expect(await call.value == answer)
        }
        #expect(desk.pending.isEmpty)
    }

    @Test("Always asking still lets a late answer count, once", arguments: [ApprovalChoice.allow, .refuse])
    func everyTimeLate(choice: ApprovalChoice) async {
        let desk = ApprovalDesk(patience: Self.short, stay: Self.long)
        desk.period = .everyTime
        #expect(await desk.ask(nights(7), from: claude) == .waiting)
        desk.answer([desk.pending[0].id], with: choice)
        #expect(await desk.ask(nights(7), from: claude) == (choice == .refuse ? .refused : .allowed(.clicked)))
        #expect(await desk.ask(nights(7), from: claude) == .waiting)
    }

    @Test("An allowed read knows whether you clicked, allowed it earlier or always allow it")
    func allowances() async {
        let desk = ApprovalDesk(patience: Self.long)
        desk.permissions = [AIPermission(client: "claude", name: "Claude", reads: ["weight"])]
        #expect(await desk.ask(nights(7, .weight), from: claude) == .allowed(.always))
        let call = await ask(desk, nights(7), shows: 1)
        desk.answer([desk.pending[0].id], with: .allow)
        #expect(await call.value == .allowed(.clicked))
        #expect(await desk.ask(nights(7), from: claude) == .allowed(.earlier))
        #expect(await desk.ask(.read([DataNeed(.sleep, .days(today, today)), DataNeed(.weight, .days(today, today))]), from: claude) == .allowed(.earlier))
        let always = await ask(desk, nights(7, .food), shows: 1)
        desk.answer([desk.pending[0].id], with: .allowAlways)
        #expect(await always.value == .allowed(.clicked))
        #expect(await desk.ask(nights(30, .food), from: claude) == .allowed(.always))
    }

    @Test("Choosing another period forgets the answers given so far")
    func changingPeriod() async {
        let desk = ApprovalDesk(patience: Self.short, stay: Self.long)
        desk.permissions = [AIPermission(client: "claude", name: "Claude", reads: ["weight"])]
        #expect(await desk.ask(nights(7), from: claude) == .waiting)
        desk.answer([desk.pending[0].id], with: .allow)
        desk.period = .tenMinutes
        #expect(desk.covers(nights(7), for: claude))
        desk.period = .oneHour
        #expect(!desk.covers(nights(7), for: claude))
        #expect(desk.covers(nights(7, .weight), for: claude))
        desk.period = .everyTime
        #expect(!desk.covers(nights(7, .weight), for: claude))
    }

    @Test("A cancelled call takes its question away")
    func cancelled() async {
        let desk = ApprovalDesk(patience: Self.long)
        let call = await ask(desk, nights(7), shows: 1)
        call.cancel()
        #expect(await call.value == .waiting)
        #expect(await eventually { desk.pending.isEmpty })
        let early = Task { await desk.ask(nights(7), from: claude) }
        early.cancel()
        _ = await early.value
        #expect(await eventually { desk.pending.isEmpty })
    }

    @Test("Always allowed is reported to be saved, once")
    func always() async {
        let desk = ApprovalDesk(patience: Self.long)
        var saved: [[AIPermission]] = []
        desk.permissionsChanged = { saved.append($0) }
        let first = await ask(desk, nights(7), shows: 1)
        desk.answer([desk.pending[0].id], with: .allowAlways)
        _ = await first.value
        let second = await ask(desk, nights(7, .food), shows: 1)
        desk.answer([desk.pending[0].id], with: .allow)
        _ = await second.value
        #expect(saved == [[AIPermission(client: "claude", name: "Claude", reads: ["sleep"])]])
    }

    @Test("Answering a question that is gone changes nothing")
    func staleAnswer() async {
        let desk = ApprovalDesk(patience: Self.long)
        let call = await ask(desk, nights(7), shows: 1)
        let id = desk.pending[0].id
        call.cancel()
        _ = await call.value
        #expect(await eventually { desk.pending.isEmpty })
        desk.answer([id], with: .allow)
        #expect(!desk.covers(nights(7), for: claude))
    }
}

@Suite("One question for several calls")
struct ApprovalQuestionTests {
    let text = AccessText(today: today, locale: Locale(identifier: "en_GB"))

    func pending(_ requests: [(Caller, AccessRequest)]) -> [PendingApproval] {
        requests.map { PendingApproval(id: UUID(), caller: $0.0, request: $0.1) }
    }

    @Test("Reads of one app become one question, changes and other apps stay apart")
    func grouping() {
        let questions = ApprovalQuestion.questions(pending([
            (claude, nights(7)), (codex, nights(1)), (claude, meal("Oats")), (claude, nights(14, .weight)), (claude, meal("Rice")),
        ]))
        #expect(questions.map { "\($0.caller.name) \($0.isChange) \($0.approvals.count)" } == ["Claude false 2", "Codex false 1", "Claude true 2"])
        #expect(questions[0].headline(text) == "see 2 kinds of your data")
        #expect(questions[1].headline(text) == "see your sleep from last night")
        #expect(questions[1].items(text).isEmpty)
        #expect(questions[2].headline(text) == "make 2 changes")
        #expect(questions[2].items(text).map(\.title) == ["Log a meal", "Log a meal"])
        #expect(questions[2].items(text).map { $0.lines.map(\.text) } == [["Oats"], ["Rice"]])
    }

    @Test("Shorter periods disappear behind longer ones")
    func merging() {
        let question = ApprovalQuestion.questions(pending([
            (claude, nights(14, .weight)), (claude, nights(3)), (claude, nights(7)), (claude, nights(1)),
        ]))[0]
        #expect(question.items(text)[0].lines.map { "\($0.text) \($0.detail ?? "")" } == ["Sleep the last 7 nights", "Weight and body composition the last 14 days"])
        let same = ApprovalQuestion.questions(pending([(claude, nights(3)), (claude, nights(7))]))[0]
        #expect(same.headline(text) == "see your sleep from the last 7 nights")
    }

    @Test("Allow longer says what it opens")
    func longer() throws {
        func longer(_ requests: [AccessRequest], _ period: AnswerPeriod = .tenMinutes) -> [String]? {
            ApprovalQuestion.questions(pending(requests.map { (claude, $0) }))[0].longer(period).map { [$0.limited, $0.always] }
        }
        #expect(longer([nights(7)], .oneDay)?.first == "Allow this data for 1 day, any date")
        #expect(longer([meal("Oats")], .fourHours)?.first == "Allow changes to your food log for 4 hours")
        #expect(longer([nights(7)], .everyTime) == nil)
        #expect(longer([meal("Oats")], .everyTime) == nil)
        #expect(longer([nights(7)]) == ["Allow this data for 1 hour, any date", "Always allow Claude to see this data"])
        #expect(longer([details(1, "Upper")]) == ["Allow the details of every activity for 1 hour", "Always allow Claude to see the details of every activity"])
        #expect(longer([.read([DataNeed(.goals, .undated)])]) == ["Allow this data for 1 hour", "Always allow Claude to see this data"])
        #expect(longer([meal("Oats"), meal("Rice")]) == ["Allow changes to your food log for 1 hour", "Always allow Claude to change your food log"])
        #expect(longer([change(.strengthSets, "log strength sets", "Squat")])?.last == "Always allow Claude to change your strength sets")
        #expect(longer([meal("Oats"), change(.notes, "add a note", "Tired")]) == ["Allow changes like these for 1 hour", "Always allow Claude to make changes like these"])
        #expect(longer([change(.food, "delete a meal", "Oats", deletes: true)]) == nil)
        #expect(longer([meal("Rice"), change(.food, "delete a meal", "Oats", deletes: true)])?.last == "Always allow Claude to change your food log")
    }

    @Test("A question for one kind says what is in it")
    func includes() {
        func includes(_ requests: [AccessRequest]) -> String? {
            ApprovalQuestion.questions(pending(requests.map { (claude, $0) }))[0].includes(text)
        }
        #expect(includes([nights(7)]) == DataKind.sleep.includes)
        #expect(includes([nights(7), nights(1)]) == DataKind.sleep.includes)
        #expect(includes([nights(7), nights(7, .weight)]) == nil)
        #expect(includes([meal("Oats")]) == nil)
        #expect(includes([details(1, "Upper"), details(2, "Run", showsLocation: true)])?.hasSuffix("Names are included, and GPS positions if there are any.") == true)
        #expect(includes([list(showsLocation: true)])?.contains("Names are included") == true)
        #expect(includes([list(showsLocation: false)])?.contains("Names are left out") == true)
        #expect(includes([details(1, "Upper"), nights(7)]) == nil)
    }

    @Test("Several activities are named one by one")
    func activities() {
        func question(_ requests: [AccessRequest]) -> [String] {
            let question = ApprovalQuestion.questions(pending(requests.map { (claude, $0) }))[0]
            return [question.headline(text)] + question.items(text).flatMap(\.lines).map { [$0.text, $0.detail].compactMap { $0 }.joined(separator: " | ") }
        }
        #expect(question([details(1, "Upper")]) == ["see all details of “Upper” from today"])
        #expect(question([details(1, "Upper"), details(1, "Upper", showsLocation: true)]) == ["see all details of “Upper” from today"])
        #expect(question([details(1, "Upper"), details(2, "Run")]) == ["see all details of 2 activities", "“Upper” | today", "“Run” | today"])
        #expect(question([nights(1), details(1, "Upper"), details(2, "Run", showsLocation: true)]) == [
            "see 2 kinds of your data", "Sleep | last night", "All details of “Upper” | today", "All details of “Run” with GPS positions | today",
        ])
        #expect(question([nights(1), list(showsLocation: true)]).last == "Activity list with names | today")
        #expect(question([nights(1), list(showsLocation: false)]).last == "Activity list | today")
    }
}
