import Foundation
import os.lock

final class TaskNode: Sendable {
  private typealias Factory = @Sendable (TaskNode) async -> Void

  private struct State: Sendable {
    var factory: Factory?
    var worker: Task<Void, Never>?
    var dependencies: [TaskCompletion] = []
    var started = false
    var invalidated = false
  }

  let metadata: TaskMetadata
  let id: UUID
  let completion = TaskCompletion()
  private let onInvalidation: @Sendable () -> Void
  private let state: OSAllocatedUnfairLock<State>

  init(
    id: UUID = UUID(),
    key: TaskKey = .distinct(),
    label: String = "",
    onInvalidation: @escaping @Sendable () -> Void = {},
    @_inheritActorContext taskFactory: @escaping @Sendable @isolated(any) (TaskNode) async -> Void
  ) {
    self.metadata = TaskMetadata(key: key, label: label)
    self.id = id
    self.onInvalidation = onInvalidation
    self.state = OSAllocatedUnfairLock(initialState: State(factory: taskFactory))
  }

  /// Publish dependencies before unlocking. Another submitter can already
  /// depend on or invalidate this registration before its worker starts.
  func setDependencies(_ dependencies: [TaskCompletion]) {
    state.withLock { $0.dependencies = dependencies }
  }

  var isInvalidated: Bool { state.withLock { $0.invalidated } }

  func activate(
    priority: TaskPriority? = nil,
    pause: @escaping @Sendable () -> TaskCompletion? = { nil }
  ) {
    state.withLock { state in
      guard state.worker == nil, !state.invalidated, state.factory != nil else { return }
      state.worker = Task(priority: priority) { [dependencies = state.dependencies] in
        do {
          try await TaskCompletion.waitForDependencies(dependencies)
          // A pause may have started while waiting for a predecessor.
          while let gate = pause() {
            try await TaskCompletion.waitForDependencies([gate])
          }
        } catch {
          // Invalidation already completed the caller and signalled our successors.
          return
        }

        // Leave the operation in the node until ready so cancellation can release
        // its captures immediately, even when a predecessor never cooperates.
        let factory = self.state.withLock { state -> Factory? in
          guard !state.invalidated else { return nil }
          defer { state.factory = nil }
          return state.factory
        }
        if let factory {
          await factory(self)
          self.completion.finish()
        }
      }
    }
  }

  /// Claims the operation on its own actor, after any executor hop.
  func performOperation<Return: Sendable>(
    _ operation: @Sendable @isolated(any) () async throws -> Return,
    isolation: isolated (any Actor)?
  ) async throws -> Return {
    try Task.checkCancellation()
    try state.withLock { state in
      guard !state.invalidated else { throw CancellationError() }
      state.started = true
      state.dependencies.removeAll()
    }
    return try await operation()
  }

  /// Mark invalid under the manager lock, but invoke cancellation handlers only after unlocking.
  struct Invalidation: Sendable {
    let started: Bool
    let notify: @Sendable () -> Void
  }

  func prepareInvalidation() -> Invalidation? {
    state.withLock { state in
      guard !state.invalidated else { return nil }
      state.invalidated = true
      defer { state.factory = nil }
      return Invalidation(started: state.started) {
        [worker = state.worker, started = state.started, dependencies = state.dependencies,
         discarded = state.factory] in
        // Release captures only after leaving both locks.
        defer { withExtendedLifetime(discarded) {} }
        worker?.cancel()
        if !started {
          self.onInvalidation()
          self.completion.finish(inheriting: dependencies)
        }
      }
    }
  }

  @discardableResult
  func invalidate() -> Bool {
    guard let invalidation = prepareInvalidation() else { return false }
    invalidation.notify()
    return !invalidation.started
  }

  func waitForCompletion() async {
    await completion.wait()
  }
}
