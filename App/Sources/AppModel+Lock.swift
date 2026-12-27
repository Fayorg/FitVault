import FitVaultCore
import FitVaultMCP
import Foundation
import LocalAuthentication

extension AppModel {
    var canChangeLock: Bool {
        database != nil && !syncing && !backingUp && !restoringBackup && !connectWebSigningIn && lockStep == nil
    }

    func unlock() async {
        await door.unlock()
        await tick()
    }

    func turnLockOn() async throws {
        try await changeLock { lock, database, onStep in
            try await lock.turnOn(database: database, onStep: onStep)
        }
    }

    func turnLockOff() async throws {
        try await changeLock { lock, database, onStep in
            try await lock.turnOff(database: database, onStep: onStep)
        }
    }

    private func changeLock(_ change: (LockSwitch, AppDatabase, @escaping @Sendable (LockSwitch.Step) -> Void) async throws -> Void) async throws {
        guard canChangeLock, let database else {
            throw VaultLockError.busy
        }
        lockStep = .confirming
        self.database = nil
        defer { lockStep = nil }
        do {
            try await change(LockSwitch(vault: vault), database) { step in
                Task { @MainActor in
                    if self.lockStep != nil {
                        self.lockStep = step
                    }
                }
            }
        } catch {
            if LockSwitch.isPending(vault.paths) {
                lastError = "Quit FitVault and open it again to finish changing the lock."
            } else {
                self.database = database
            }
            throw error
        }
        door.check()
        await openVault()
        await ai.findAppsToRestart(settings)
    }

    func readableBackupPlaces() async -> (readable: [BackupPlace], unchecked: [BackupPlace]) {
        guard let database else {
            return ([], [])
        }
        let runner = BackupRunner(vault: vault, database: database)
        var readable: [BackupPlace] = []
        var unchecked: [BackupPlace] = []
        for place in settings.backupPlaces {
            do {
                if try await runner.hasReadableBackups(in: place) {
                    readable.append(place)
                }
            } catch {
                unchecked.append(place)
            }
        }
        return (readable, unchecked)
    }

    func confirmAllow(_ question: ApprovalQuestion) async -> Bool {
        guard vault.lock.isOn, settings.confirmsAllow else {
            return true
        }
        return await Presence.confirm("allow \(question.caller.name) to \(question.headline(AccessText(today: .today())))")
    }
}

enum Presence {
    static func confirm(_ reason: String) async -> Bool {
        (try? await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) ?? false
    }
}
