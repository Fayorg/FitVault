import FitVaultCore
import Foundation

public enum ApprovalChoice: Sendable, Hashable {
    case allow
    case allowForAnHour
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
        enum Scope: Equatable {
            case once(String)
            case all(DataKind)
        }

        let client: String
        let scope: Scope
        let until: Date

        func covers(_ change: DataChange) -> Bool {
            switch scope {
            case .once(let fingerprint): return fingerprint == change.fingerprint
            case .all(let kind): return kind == change.kind && !change.deletes
            }
        }
    }

    struct Refusal {
        let client: String
        let request: AccessRequest
        let until: Date
    }

    static let shortStay: TimeInterval = 600
    static let longStay: TimeInterval = 3600

    var permissions: [AIPermission] = []
    private(set) var reads: [ReadGrant] = []
    private(set) var changes: [ChangeGrant] = []
    private(set) var refusals: [Refusal] = []

    var isEmpty: Bool {
        reads.isEmpty && changes.isEmpty && refusals.isEmpty
    }

    mutating func forget() {
        reads = []
        changes = []
        refusals = []
    }

    mutating func expire(_ now: Date) {
        reads.removeAll { $0.until <= now }
        changes.removeAll { $0.until <= now }
        refusals.removeAll { $0.until <= now }
    }

    func standing(of request: AccessRequest, client: String, now: Date) -> Standing {
        switch request {
        case .read(let needs, _, _, _):
            if needs.allSatisfy({ covers($0, client: client, now: now) }) {
                return .allowed
            }
        case .change(let change):
            if !change.deletes, permissions.contains(where: { $0.client == client && $0.changes.contains(change.kind.rawValue) }) {
                return .allowed
            }
            if changes.contains(where: { $0.client == client && $0.until > now && $0.covers(change) }) {
                return .allowed
            }
        }
        return refusals.contains { $0.client == client && $0.until > now && request.asksForAll(of: $0.request) } ? .refused : .unknown
    }

    func covers(_ need: DataNeed, client: String, now: Date) -> Bool {
        if permissions.contains(where: { $0.client == client && $0.reads.compactMap(DataKind.init).contains { $0.covers(need.kind) } }) {
            return true
        }
        return reads.contains { $0.client == client && $0.until > now && $0.need.covers(need) }
    }

    mutating func use(_ request: AccessRequest, client: String) {
        guard case .change(let change) = request,
              let index = changes.firstIndex(where: { $0.client == client && $0.scope == .once(change.fingerprint) })
        else {
            return
        }
        changes.remove(at: index)
    }

    mutating func record(_ choice: ApprovalChoice, for request: AccessRequest, client: String, name: String, now: Date) {
        expire(now)
        if choice == .refuse {
            refusals.append(Refusal(client: client, request: request, until: now + Self.shortStay))
            return
        }
        refusals.removeAll { $0.client == client && request.asksForAll(of: $0.request) }
        switch (request.deletes ? .allow : choice, request) {
        case (.allow, .read(let needs, _, _, _)):
            reads += needs.map { ReadGrant(client: client, need: $0, until: now + Self.shortStay) }
        case (.allow, .change(let change)):
            changes.append(ChangeGrant(client: client, scope: .once(change.fingerprint), until: now + Self.shortStay))
        case (.allowForAnHour, .read(let needs, _, _, _)):
            reads += needs.map { ReadGrant(client: client, need: DataNeed($0.kind, .any), until: now + Self.longStay) }
        case (.allowForAnHour, .change(let change)):
            changes.append(ChangeGrant(client: client, scope: .all(change.kind), until: now + Self.longStay))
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
