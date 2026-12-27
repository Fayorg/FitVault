import Foundation

extension Duration {
    static let ample = Duration.seconds(50)
}

@MainActor
func eventually(_ condition: () -> Bool) async -> Bool {
    let end = ContinuousClock.now + .ample
    while !condition() {
        guard ContinuousClock.now < end, (try? await Task.sleep(for: .milliseconds(10))) != nil else {
            return condition()
        }
    }
    return true
}
