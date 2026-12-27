import FitVaultCore
import Foundation
import Observation

@MainActor
@Observable
public final class UnlockDesk {
    public enum Answer: Sendable, Equatable {
        case open
        case refused
        case waiting
    }

    public private(set) var isLocked: Bool
    public private(set) var isAsking = false
    public private(set) var problem: String?

    @ObservationIgnored public var opened: (@MainActor () async -> Void)?
    @ObservationIgnored private let vault: Vault
    @ObservationIgnored private let presence: any PresenceGuard
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let rest: TimeInterval
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var refusedAt: Date?

    public init(
        vault: Vault,
        presence: any PresenceGuard = SecureEnclaveGuard(),
        patience: Duration = .seconds(50),
        rest: TimeInterval = 600,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.vault = vault
        self.presence = presence
        self.patience = patience
        self.rest = rest
        self.now = now
        isLocked = vault.lock.isLocked
    }

    public func check() {
        isLocked = vault.lock.isLocked
    }

    public func unlock(for caller: Caller? = nil) async {
        guard isLocked, !isAsking else {
            return
        }
        isAsking = true
        problem = nil
        do {
            try await vault.lock.unlock(reason: Self.reason(caller), using: presence)
            await open()
        } catch {
            refusedAt = now()
            if error as? VaultLockError != .cancelled {
                problem = error.localizedDescription
            }
        }
        isAsking = false
    }

    public func unlock(with unlock: BackupUnlock) async throws {
        let vault = vault
        let presence = presence
        try await Task.detached(priority: .userInitiated) {
            try vault.lock.unlock(with: unlock, using: presence)
        }.value
        problem = nil
        await open()
    }

    public func wait(for caller: Caller, patience: Duration? = nil) async -> Answer {
        guard isLocked else {
            return .open
        }
        if !isAsking {
            if let refusedAt, now() < refusedAt + rest {
                return .refused
            }
            Task { await unlock(for: caller) }
            await Task.yield()
        }
        let deadline = ContinuousClock.now + (patience ?? self.patience)
        while isLocked, isAsking, !Task.isCancelled, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        guard isLocked else {
            return .open
        }
        return isAsking ? .waiting : .refused
    }

    private func open() async {
        await opened?()
        refusedAt = nil
        isLocked = vault.lock.isLocked
    }

    static func reason(_ caller: Caller?) -> String {
        caller.map { "unlock your vault, because \($0.name) asks for data" } ?? "unlock your vault"
    }
}
