import FitVaultCore
import Foundation
import Observation

public struct Caller: Sendable, Hashable, Identifiable {
    public let id: String
    public let name: String
    public let application: URL?

    public init(id: String, name: String, application: URL? = nil) {
        self.id = id
        self.name = name
        self.application = application
    }
}

public struct PendingApproval: Sendable, Identifiable, Equatable {
    public let id: UUID
    public let caller: Caller
    public let request: AccessRequest
    public var callIsWaiting = true
}

@MainActor
@Observable
public final class ApprovalDesk {
    public enum Answer: Sendable, Equatable {
        case allowed(Allowance)
        case refused
        case waiting
    }

    private struct Entry {
        var approval: PendingApproval
        var waiters: [UUID: CheckedContinuation<Answer, Never>] = [:]
        var outlivesCalls = false
        var removal: Task<Void, Never>?

        func answersOnlyThisCall(_ choice: ApprovalChoice, _ period: AnswerPeriod) -> Bool {
            guard !waiters.isEmpty else {
                return false
            }
            guard period != .everyTime else {
                return true
            }
            return choice != .refuse && approval.request.isChange && (choice == .allow || approval.request.deletes)
        }
    }

    public private(set) var pending: [PendingApproval] = []
    public var period = AnswerPeriod.tenMinutes {
        didSet {
            guard period != oldValue else {
                return
            }
            book.period = period
            book.forget()
        }
    }

    @ObservationIgnored public var pendingChanged: (@MainActor () -> Void)?
    @ObservationIgnored public var permissionsChanged: (@MainActor ([AIPermission]) -> Void)?
    @ObservationIgnored private var entries: [Entry] = []
    @ObservationIgnored private var book = ApprovalBook()
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let stay: Duration
    @ObservationIgnored private let now: @MainActor () -> Date

    public init(patience: Duration = .seconds(50), stay: Duration = .seconds(300), now: @escaping @MainActor () -> Date = { Date() }) {
        self.patience = patience
        self.stay = stay
        self.now = now
    }

    public var permissions: [AIPermission] {
        get { book.permissions }
        set { book.permissions = newValue }
    }

    public func covers(_ request: AccessRequest, for caller: Caller) -> Bool {
        book.standing(of: request, client: caller.id, now: now()) == .allowed
    }

    public func forgetAnswers() {
        book.forget()
    }

    public func ask(_ request: AccessRequest, from caller: Caller, patience: Duration? = nil) async -> Answer {
        let now = now()
        let standing = book.standing(of: request, client: caller.id, now: now)
        if standing != .unknown {
            let allowance = book.allowance(of: request, client: caller.id, now: now)
            book.use(request, client: caller.id)
            return standing == .allowed ? .allowed(allowance) : .refused
        }
        let id = open(request, caller)
        let waiter = UUID()
        let patience = patience ?? self.patience
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled else {
                return
            }
            self?.giveUp(waiter, on: id)
        }
        defer { timeout.cancel() }
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                guard !Task.isCancelled, let index = entries.firstIndex(where: { $0.approval.id == id }) else {
                    continuation.resume(returning: .waiting)
                    abandon(id)
                    return
                }
                entries[index].waiters[waiter] = continuation
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.cancel(waiter, on: id)
            }
        }
    }

    public func answer(_ ids: Set<UUID>, with choice: ApprovalChoice) {
        let answered = entries.filter { ids.contains($0.approval.id) }
        guard !answered.isEmpty else {
            return
        }
        let before = book.permissions
        for entry in answered where !entry.answersOnlyThisCall(choice, period) {
            book.record(choice, for: entry.approval.request, client: entry.approval.caller.id, name: entry.approval.caller.name, now: now())
        }
        finish(ids, with: choice == .refuse ? .refused : .allowed(.clicked))
        settleCovered()
        if book.permissions != before {
            permissionsChanged?(book.permissions)
        }
    }

    private func open(_ request: AccessRequest, _ caller: Caller) -> UUID {
        if let index = entries.firstIndex(where: { $0.approval.caller.id == caller.id && $0.approval.request == request && (!request.isChange || $0.waiters.isEmpty) }) {
            entries[index].removal?.cancel()
            entries[index].removal = nil
            if !entries[index].approval.callIsWaiting {
                entries[index].approval.callIsWaiting = true
                publish()
            }
            return entries[index].approval.id
        }
        let approval = PendingApproval(id: UUID(), caller: caller, request: request)
        entries.append(Entry(approval: approval))
        publish()
        return approval.id
    }

    private func giveUp(_ waiter: UUID, on id: UUID) {
        guard let index = entries.firstIndex(where: { $0.approval.id == id }), let continuation = entries[index].waiters.removeValue(forKey: waiter) else {
            return
        }
        entries[index].outlivesCalls = true
        continuation.resume(returning: .waiting)
        abandon(id)
    }

    private func cancel(_ waiter: UUID, on id: UUID) {
        guard let index = entries.firstIndex(where: { $0.approval.id == id }), let continuation = entries[index].waiters.removeValue(forKey: waiter) else {
            return
        }
        continuation.resume(returning: .waiting)
        abandon(id)
    }

    private func abandon(_ id: UUID) {
        guard let index = entries.firstIndex(where: { $0.approval.id == id }), entries[index].waiters.isEmpty else {
            return
        }
        guard entries[index].outlivesCalls else {
            remove(id)
            return
        }
        entries[index].approval.callIsWaiting = false
        publish()
        let stay = stay
        entries[index].removal?.cancel()
        entries[index].removal = Task { [weak self] in
            try? await Task.sleep(for: stay)
            guard !Task.isCancelled else {
                return
            }
            self?.remove(id)
        }
    }

    private func settleCovered() {
        for approval in entries.map(\.approval) where covers(approval.request, for: approval.caller) {
            book.use(approval.request, client: approval.caller.id)
            finish([approval.id], with: .allowed(.clicked))
        }
    }

    private func finish(_ ids: Set<UUID>, with answer: Answer) {
        let done = entries.filter { ids.contains($0.approval.id) }
        guard !done.isEmpty else {
            return
        }
        entries.removeAll { ids.contains($0.approval.id) }
        publish()
        for entry in done {
            entry.removal?.cancel()
            for continuation in entry.waiters.values {
                continuation.resume(returning: answer)
            }
        }
    }

    private func remove(_ id: UUID) {
        entries.removeAll { $0.approval.id == id }
        publish()
    }

    private func publish() {
        pending = entries.map(\.approval)
        pendingChanged?()
    }
}
