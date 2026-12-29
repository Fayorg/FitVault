import FitVaultCore
import Foundation

public enum ApprovalChoice: Sendable, Hashable {
    case allow
    case allowLonger
    case allowAlways
    case refuse
}

struct ApprovalBook {
    enum Standing: Equatable {
        case allowed
        case refused
        case unknown
    }

    struct ReadGrant {
        let client: String
        let need: DataNeed
        let until: Date
    }

    struct ChangeGrant {
        let client: String
        let kind: DataKind
        let until: Date
    }

    struct OneTimeAnswer {
        let client: String
        let request: AccessRequest
        let isAllowed: Bool
        let until: Date
    }

    struct Refusal {
        let client: String
        let request: AccessRequest
        let until: Date
    }

    static let shortStay: TimeInterval = 600

    var period = AnswerPeriod.tenMinutes
    var permissions: [AIPermission] = []
    private(set) var reads: [ReadGrant] = []
    private(set) var changes: [ChangeGrant] = []
    private(set) var refusals: [Refusal] = []
    private(set) var oneTimeAnswers: [OneTimeAnswer] = []

    var isEmpty: Bool {
        reads.isEmpty && changes.isEmpty && refusals.isEmpty && oneTimeAnswers.isEmpty
    }

    mutating func forget() {
        reads = []
        changes = []
        refusals = []
        oneTimeAnswers = []
    }

    mutating func expire(_ now: Date) {
        reads.removeAll { $0.until <= now }
        changes.removeAll { $0.until <= now }
        refusals.removeAll { $0.until <= now }
        oneTimeAnswers.removeAll { $0.until <= now }
    }

    func standing(of request: AccessRequest, client: String, now: Date) -> Standing {
        if let answer = oneTimeAnswers.first(where: { $0.client == client && $0.request == request && $0.until > now }) {
            return answer.isAllowed ? .allowed : .refused
        }
        guard period != .everyTime else {
            return .unknown
        }
        switch request {
        case .read(let needs, _, _, _):
            if needs.allSatisfy({ covers($0, client: client, now: now) }) {
                return .allowed
            }
        case .change(let change):
            let isPermitted = permissions.contains { $0.client == client && $0.changes.contains(change.kind.rawValue) }
                || changes.contains { $0.client == client && $0.until > now && $0.kind == change.kind }
            if isPermitted, !change.deletes {
                return .allowed
            }
        }
        return refusals.contains { $0.client == client && $0.until > now && request.asksForAll(of: $0.request) } ? .refused : .unknown
    }

    func allowance(of request: AccessRequest, client: String, now: Date) -> Allowance {
        if oneTimeAnswers.contains(where: { $0.client == client && $0.request == request && $0.until > now }) {
            return .clicked
        }
        guard case .read(let needs, _, _, _) = request else {
            return .earlier
        }
        return needs.allSatisfy { isAlwaysAllowed($0.kind, client: client) } ? .always : .earlier
    }

    private func isAlwaysAllowed(_ kind: DataKind, client: String) -> Bool {
        permissions.contains { $0.client == client && $0.reads.compactMap(DataKind.init).contains { $0.covers(kind) } }
    }

    func covers(_ need: DataNeed, client: String, now: Date) -> Bool {
        if isAlwaysAllowed(need.kind, client: client) {
            return true
        }
        return reads.contains { $0.client == client && $0.until > now && $0.need.covers(need) }
    }

    mutating func use(_ request: AccessRequest, client: String) {
        if let index = oneTimeAnswers.firstIndex(where: { $0.client == client && $0.request == request }) {
            oneTimeAnswers.remove(at: index)
        }
    }

    mutating func record(_ choice: ApprovalChoice, for request: AccessRequest, client: String, name: String, now: Date) {
        expire(now)
        oneTimeAnswers.removeAll { $0.client == client && $0.request == request && $0.isAllowed == (choice == .refuse) }
        guard period != .everyTime else {
            oneTimeAnswers.append(OneTimeAnswer(client: client, request: request, isAllowed: choice != .refuse, until: now + Self.shortStay))
            return
        }
        if choice == .refuse {
            refusals.append(Refusal(client: client, request: request, until: now + Self.shortStay))
            return
        }
        refusals.removeAll { $0.client == client && request.asksForAll(of: $0.request) }
        switch (request.deletes ? .allow : choice, request) {
        case (.allow, .read(let needs, _, _, _)):
            reads += needs.map { ReadGrant(client: client, need: $0, until: now + period.seconds) }
        case (.allow, .change):
            oneTimeAnswers.append(OneTimeAnswer(client: client, request: request, isAllowed: true, until: now + Self.shortStay))
        case (.allowLonger, .read(let needs, _, _, _)):
            reads += needs.map { ReadGrant(client: client, need: DataNeed($0.kind, .any, showsLocation: $0.showsLocation), until: now + period.longer.seconds) }
        case (.allowLonger, .change(let change)):
            changes.append(ChangeGrant(client: client, kind: change.kind, until: now + period.longer.seconds))
        case (.allowAlways, _):
            remember(request, client: client, name: name)
        case (.refuse, _):
            break
        }
    }

    private mutating func remember(_ request: AccessRequest, client: String, name: String) {
        var permission = permissions.first { $0.client == client } ?? AIPermission(client: client, name: name)
        permission.name = name
        switch request {
        case .read(let needs, _, _, _):
            permission.reads = Self.adding(needs.map(\.kind), to: permission.reads)
        case .change(let change):
            permission.changes = Self.adding([change.kind], to: permission.changes)
        }
        permissions.removeAll { $0.client == client }
        permissions.append(permission)
    }

    private static func adding(_ kinds: [DataKind], to saved: [String]) -> [String] {
        let all = Set(saved).union(kinds.map(\.rawValue))
        return DataKind.allCases.map(\.rawValue).filter(all.contains)
    }
}

extension AnswerPeriod {
    var longer: AnswerPeriod {
        seconds > Self.oneHour.seconds ? self : .oneHour
    }
}

extension AccessRequest {
    func asksForAll(of other: AccessRequest) -> Bool {
        switch (self, other) {
        case (.read(let needs, _, _, _), .read(let others, _, _, _)):
            return others.allSatisfy { other in needs.contains { $0.covers(other) } }
        case (.change(let change), .change(let other)):
            return change.fingerprint == other.fingerprint
        default:
            return false
        }
    }
}
