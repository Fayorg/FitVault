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

    static let freeTries = 5

    public private(set) var isLocked: Bool
    public private(set) var isAsking = false
    public private(set) var isTouching = false
    public private(set) var method: LockMethod?
    public private(set) var caller: Caller?
    public private(set) var problem: String?

    @ObservationIgnored public var opened: (@MainActor () async -> Void)?
    @ObservationIgnored public var askForPassword: (@MainActor () -> Void)?
    @ObservationIgnored private let vault: Vault
    @ObservationIgnored public let guards: LockGuards
    @ObservationIgnored private let patience: Duration
    @ObservationIgnored private let rest: TimeInterval
    @ObservationIgnored private let now: @MainActor () -> Date
    @ObservationIgnored private var refusedAt: Date?
    @ObservationIgnored private var wrongTries = 0
    @ObservationIgnored private var closedUntil: Date?

    public init(
        vault: Vault,
        guards: LockGuards = LockGuards(),
        patience: Duration = .seconds(50),
        rest: TimeInterval = 600,
        now: @escaping @MainActor () -> Date = { Date() }
    ) {
        self.vault = vault
        self.guards = guards
        self.patience = patience
        self.rest = rest
        self.now = now
        isLocked = vault.lock.isLocked
        method = vault.lock.method
    }

    public var canTouch: Bool {
        method?.touchID == true && guards.presence.isAvailable
    }

    public func check() {
        isLocked = vault.lock.isLocked
        method = vault.lock.method
    }

    public func unlock(for caller: Caller? = nil) async {
        guard isLocked, !isAsking else {
            return
        }
        isAsking = true
        problem = nil
        self.caller = caller
        await touch()
        guard isLocked, isAsking else {
            return
        }
        guard let askForPassword else {
            return refuse()
        }
        askForPassword()
    }

    public func touch() async {
        guard isLocked, !isTouching, canTouch else {
            return
        }
        isTouching = true
        defer { isTouching = false }
        do {
            try await vault.lock.unlock(.touchID(Self.reason(caller)), using: guards)
            await open()
        } catch VaultLockError.cancelled {
        } catch {
            problem = error.localizedDescription
        }
    }

    public func unlock(with way: VaultUnlock) async throws {
        try await counted { try await vault.lock.unlock(way, using: guards) }
        await open()
    }

    public func confirm(_ way: VaultUnlock) async throws {
        try await counted { try await vault.lock.check(way, using: guards) }
    }

    public func counted(_ attempt: () async throws -> Void) async throws {
        if let closedUntil, now() < closedUntil {
            throw VaultLockError.tooManyTries(seconds: Int(closedUntil.timeIntervalSince(now()).rounded(.up)))
        }
        do {
            try await attempt()
            wrongTries = 0
        } catch let error as VaultLockError where [.wrongPassword, .wrongPIN, .wrongWords].contains(error) {
            wrongTries += 1
            if wrongTries >= Self.freeTries {
                closedUntil = now() + Self.pause(wrongTries)
            }
            throw error
        }
    }

    public func refuse() {
        guard isLocked, isAsking, !isTouching else {
            return
        }
        isAsking = false
        caller = nil
        refusedAt = now()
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
        problem = nil
        caller = nil
        check()
        isAsking = false
    }

    static func pause(_ tries: Int) -> TimeInterval {
        switch tries - freeTries {
        case ..<1: return 30
        case 1: return 60
        case 2: return 300
        default: return 900
        }
    }

    static func reason(_ caller: Caller?) -> String {
        caller.map { "unlock FitVault, because \($0.name) asks for data" } ?? "unlock FitVault"
    }
}
