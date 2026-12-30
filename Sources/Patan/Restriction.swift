import Foundation
import PatanBridge
import PatanCore

/// macOS に項目を隠させている間だけ持つもの。手放すと元に戻る。
final class Restriction {
    enum Failure: Error { case unavailable, timedOut }

    private var handle: Any?

    private init(handle: Any) { self.handle = handle }

    isolated deinit { end() }

    static func begin(_ plan: VisibilityPlan) async throws -> Restriction {
        let (results, continuation) = AsyncStream<(any Error)?>.makeStream()
        guard let handle = PTNRestrictionBegin(
            plan.systemItems.sorted().map { NSNumber(value: $0) }, plan.bundleIDs.sorted(), { continuation.yield($0) })
        else { throw Failure.unavailable }
        let restriction = Restriction(handle: handle)
        // 応答がないまま待ち続けないようにする
        let timeout = Task {
            try await Task.sleep(for: .seconds(3))
            continuation.yield(Failure.timedOut)
        }
        defer { timeout.cancel() }
        for await error in results {
            if let error {
                restriction.end()
                throw error
            }
            break
        }
        return restriction
    }

    func end() {
        guard let handle else { return }
        self.handle = nil
        PTNRestrictionEnd(handle)
    }
}
