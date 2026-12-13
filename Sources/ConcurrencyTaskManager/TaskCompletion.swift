import Foundation
import os.lock

/// A one-shot signal. Dependencies retain this signal, never the predecessor's operation.
final class TaskCompletion: Sendable {

  private struct State: Sendable {
    var waiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    // nil while unfinished. If a waiting operation is cancelled, its successors
    // must still respect the prerequisites it never got to wait for.
    var inherited: [TaskCompletion]?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func finish(inheriting dependencies: [TaskCompletion] = []) {
    let waiters = state.withLock { state in
      guard state.inherited == nil else { return [UUID: CheckedContinuation<Void, Never>]() }
      state.inherited = dependencies
      let waiters = state.waiters
      state.waiters.removeAll()
      return waiters
    }
    for waiter in waiters.values { waiter.resume() }
  }

  /// A waitForAll snapshot waits for this operation even when its caller is cancelled.
  func wait() async {
    await suspend(id: UUID(), cancellable: false)
  }

  private func suspend(id: UUID, cancellable: Bool) async {
    await withCheckedContinuation { continuation in
      let registered = state.withLock { state in
        // Check under the same lock as removal to cover cancellation before registration.
        guard state.inherited == nil, !(cancellable && Task.isCancelled) else { return false }
        state.waiters[id] = continuation
        return true
      }
      if !registered { continuation.resume() }
    }
  }

  private func waitUnlessCancelled() async throws -> [TaskCompletion] {
    let id = UUID()
    await withTaskCancellationHandler {
      await suspend(id: id, cancellable: true)
    } onCancel: {
      let waiter = self.state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?.resume()
    }
    try Task.checkCancellation()
    return state.withLock { $0.inherited ?? [] }
  }

  /// Walk cancelled intermediates iteratively, including shared prerequisites only once.
  static func waitForDependencies(_ dependencies: [TaskCompletion]) async throws {
    var pending = dependencies
    var seen: Set<ObjectIdentifier> = []
    while let next = pending.popLast() {
      guard seen.insert(ObjectIdentifier(next)).inserted else { continue }
      pending.append(contentsOf: try await next.waitUnlessCancelled())
    }
  }
}
