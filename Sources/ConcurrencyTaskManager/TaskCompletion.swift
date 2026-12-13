import Foundation
import os.lock

/// A one-shot signal. Dependencies retain this signal, never the predecessor's operation.
final class TaskCompletion: Sendable {
  private typealias Waiter = CheckedContinuation<[TaskCompletion], Never>

  private struct State: Sendable {
    var waiters: [UUID: Waiter] = [:]
    // A cancelled predecessor passes on any prerequisites it couldn't finish waiting for.
    // nil means pending, an empty array means there is nothing left to wait for.
    var inherited: [TaskCompletion]?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func finish(inheriting dependencies: [TaskCompletion] = []) {
    let waiters = state.withLock { state -> [UUID: Waiter] in
      guard state.inherited == nil else { return [:] }
      state.inherited = dependencies
      defer { state.waiters.removeAll() }
      return state.waiters
    }
    for waiter in waiters.values { waiter.resume(returning: dependencies) }
  }

  /// A waitForAll snapshot waits for this operation even when its caller is cancelled.
  func wait() async {
    _ = await suspend(id: UUID(), cancellable: false)
  }

  private func suspend(id: UUID, cancellable: Bool) async -> [TaskCompletion] {
    await withCheckedContinuation { continuation in
      let ready = state.withLock { state -> [TaskCompletion]? in
        if let inherited = state.inherited { return inherited }
        // Cancellation can race registration, so check under the same lock as removal.
        if cancellable && Task.isCancelled { return [] }
        state.waiters[id] = continuation
        return nil
      }
      if let ready { continuation.resume(returning: ready) }
    }
  }

  private func waitUnlessCancelled() async throws -> [TaskCompletion] {
    let id = UUID()
    let inherited = await withTaskCancellationHandler {
      await suspend(id: id, cancellable: true)
    } onCancel: {
      let waiter = self.state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?.resume(returning: [])
    }
    try Task.checkCancellation()
    return inherited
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
