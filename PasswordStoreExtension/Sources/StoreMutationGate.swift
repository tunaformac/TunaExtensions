import Foundation

actor StoreMutationGate {
    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Void, any Error>
    }

    private var running = false
    private var waiters: [Waiter] = []

    func perform(_ operation: @Sendable () async throws -> Void) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if running {
                    waiters.append(Waiter(id: id, continuation: continuation))
                } else {
                    running = true
                    continuation.resume()
                }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
        defer { next() }
        try Task.checkCancellation()
        try await operation()
    }

    private func cancel(_ id: UUID) {
        if let index = waiters.firstIndex(where: { $0.id == id }) {
            waiters.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }

    private func next() {
        if waiters.isEmpty {
            running = false
        } else {
            waiters.removeFirst().continuation.resume()
        }
    }
}
