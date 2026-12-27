import FitVaultCore
import Foundation
import GarminPersonalAPI

public struct ApprovalQuestion: Sendable, Identifiable, Equatable {
    public struct Item: Sendable, Hashable {
        public let title: String?
        public let lines: [AccessText.Line]
    }

    public let caller: Caller
    public let approvals: [PendingApproval]

    public var id: String {
        "\(caller.id)|\(isChange)"
    }

    public var ids: Set<UUID> {
        Set(approvals.map(\.id))
    }

    public var isChange: Bool {
        approvals.contains { $0.request.isChange }
    }

    public var callIsWaiting: Bool {
        approvals.contains(where: \.callIsWaiting)
    }

    public var queries: [String] {
        approvals.compactMap(\.request.query)
    }

    public static func questions(_ pending: [PendingApproval]) -> [ApprovalQuestion] {
        var groups: [(caller: Caller, isChange: Bool, approvals: [PendingApproval])] = []
        for approval in pending {
            let isChange = approval.request.isChange
            if let index = groups.firstIndex(where: { $0.caller.id == approval.caller.id && $0.isChange == isChange }) {
                groups[index].approvals.append(approval)
            } else {
                groups.append((approval.caller, isChange, [approval]))
            }
        }
        return groups.map { ApprovalQuestion(caller: $0.caller, approvals: $0.approvals) }
    }

    public func headline(_ text: AccessText) -> String {
        isChange && approvals.count > 1 ? "make \(approvals.count) changes" : text.headline(request)
    }

    public func includes(_ text: AccessText) -> String? {
        text.includes(request)
    }

    public func items(_ text: AccessText) -> [Item] {
        if isChange {
            return approvals.map { Item(title: approvals.count > 1 ? text.headline($0.request).capitalizedFirst : nil, lines: text.lines($0.request)) }
        }
        let lines = text.lines(request)
        return lines.isEmpty ? [] : [Item(title: nil, lines: lines)]
    }

    public func longer(_ period: AnswerPeriod) -> (limited: String, always: String)? {
        guard period != .everyTime else {
            return nil
        }
        let time = period.longer.title
        guard isChange else {
            guard !needs.allSatisfy({ $0.kind == .activityDetails }) else {
                return ("Allow the details of every activity for \(time)", "Always allow \(caller.name) to see the details of every activity")
            }
            let dated = needs.contains { $0.kind.isDated }
            return ("Allow this data for \(time)\(dated ? ", any date" : "")", "Always allow \(caller.name) to see this data")
        }
        let kinds = Set(approvals.compactMap { approval -> DataKind? in
            guard case .change(let change) = approval.request, !change.deletes else {
                return nil
            }
            return change.kind
        })
        guard let kind = kinds.first else {
            return nil
        }
        guard kinds.count == 1 else {
            return ("Allow changes like these for \(time)", "Always allow \(caller.name) to make changes like these")
        }
        return ("Allow changes to \(kind.changeNoun) for \(time)", "Always allow \(caller.name) to change \(kind.changeNoun)")
    }

    private var request: AccessRequest {
        approvals.count == 1 ? approvals[0].request : .read(needs)
    }

    private var needs: [DataNeed] {
        let all = approvals.flatMap { approval -> [DataNeed] in
            if case .read(let needs, _, _, _) = approval.request {
                return needs
            }
            return []
        }
        var kept: [DataNeed] = []
        for need in all where !kept.contains(where: { $0.covers(need) }) {
            kept.removeAll { need.covers($0) }
            kept.append(need)
        }
        let order = DataKind.allCases
        return kept.enumerated()
            .sorted { (order.firstIndex(of: $0.element.kind)!, $0.offset) < (order.firstIndex(of: $1.element.kind)!, $1.offset) }
            .map(\.element)
    }
}

extension String {
    var capitalizedFirst: String {
        prefix(1).uppercased() + dropFirst()
    }
}
