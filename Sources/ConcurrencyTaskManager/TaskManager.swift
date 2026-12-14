import Foundation
import os.lock

/**
 A class that manages tasks by specified keys.
 A mode can query existing operations, cancel them, or wait for their completion.
 */
public final class TaskManager: Sendable {

  public struct Configuration: Sendable {

    public init() {

    }
  }

  private let store = OSAllocatedUnfairLock(initialState: TaskStore())

  // MARK: Lifecycle

  public init(configuration: Configuration = .init()) {
    self.configuration = configuration
  }

  // MARK: Public

  public let configuration: Configuration

  /// Includes running and waiting work.
  public func isRunning(for key: TaskKey) -> Bool {
    exists(query: .key(key))
  }

  public func exists(query: some TaskQuery) -> Bool {
    store.withLock { $0.exists(query) }
  }

  public func count(query: some TaskQuery) -> Int {
    store.withLock { $0.count(query) }
  }

  /// Waits for the unfinished operations registered when this call takes its snapshot.
  ///
  /// This includes queued operations across all keys and operations still finishing after
  /// cancellation. Operations invalidated before invocation count as complete immediately.
  /// Later registrations are left for subsequent calls.
  ///
  /// Cancellation of the caller leaves both the wait and the managed operations running.
  /// Use the individual task handles to retrieve results and errors.
  ///
  /// Call from outside this manager's operations to avoid waiting for the calling
  /// operation itself.
  public func waitForAll() async {
    let signals = store.withLock { $0.unfinished }
    for signal in signals {
      await signal.wait()
    }
  }

  /// Registers an asynchronous operation
  ///
  /// Checks cancellation before invoking the operation. Once started, the operation
  /// must cooperate with cancellation across its own suspension points.
  /// - Parameters:
  ///   - key: Shared key for querying related tasks. The mode determines execution order.
  ///   - mode: How to handle existing work and the new submission.
  ///   - priority: Priority of the worker that waits and invokes the operation.
  ///   - operation: Work to perform after all selected dependencies finish.
  /// - Returns: A handle that cancels only this registration when cancelled.
  @discardableResult
  public func task<Return>(
    key: TaskKey,
    mode: some TaskMode,
    priority: TaskPriority = .userInitiated,
    @_inheritActorContext _ operation: @Sendable @escaping @isolated(any) () async throws -> Return
  ) -> Task<Return, Error> {

    let extendedContinuation: AutoReleaseContinuationBox<Return> = .init(nil)
    let continuationRegistration = TaskResultContinuationRegistration(box: extendedContinuation)

    let id = UUID()
    let referenceTask = Task { [weak self, continuationRegistration] in
      try await withTaskCancellationHandler {
        try await withUnsafeThrowingContinuation { continuation in
          continuationRegistration.setContinuation(continuation)
        }
      } onCancel: { [weak self] in
        self?.cancel(key: key, id: id)
      }
    }

    let newNode = TaskNode(
      id: id,
      key: key,
      onInvalidation: {
        referenceTask.cancel()
        extendedContinuation.resume(throwing: CancellationError())
      }
    ) { [weak self] node in

      await withTaskCancellationHandler {
        let result: Result<Return, Error>
        do {
          guard !referenceTask.isCancelled else { throw CancellationError() }
          result = .success(try await node.performOperation(operation, isolation: operation.isolation))
        } catch {
          result = .failure(error)
        }

        // Remove only this registration, even if its key has already been reused.
        self?.store.withLock { $0.finish(node) }

        if Task.isCancelled || node.isInvalidated || referenceTask.isCancelled {
          extendedContinuation.resume(throwing: CancellationError())
        } else {
          extendedContinuation.resume(with: result)
        }

      } onCancel: {
        referenceTask.cancel()
      }
    }

    let actions = store.withLock { store in
      let submission = TaskSubmissionContext.resolve(key: key, mode: mode, store: store)
      var actions = store.cancel(submission.cancellations.values)
      if submission.shouldEnqueue {
        store.insert(newNode, dependencies: submission.dependencies)
      } else if let discard = newNode.prepareInvalidation() {
        actions.append(discard)
      }
      return actions
    }
    // Cancellation handlers may reenter the manager. Notify them before starting
    // the replacement, which may itself have been cancelled in the meantime.
    for action in actions { action.notify() }
    newNode.activate(priority: priority)
    return referenceTask
  }

  public func taskDetached<Return>(
    key: TaskKey,
    mode: some TaskMode,
    priority: TaskPriority = .userInitiated,
    _ action: @Sendable @escaping () async throws -> Return
  ) -> Task<Return, Error> {
    task(key: key, mode: mode, priority: priority, action)
  }

  private func cancel(key: TaskKey, id: UUID) {
    let action = store.withLock { $0.cancel(key: key, id: id) }
    action?.notify()
  }

  /// Cancels the operations that match at the time of this call.
  public func cancel(query: some TaskQuery) {
    let actions = store.withLock { store in
      let matches = store.matching(query)
      return store.cancel(matches)
    }
    for action in actions { action.notify() }
  }

  /// Cancels all registered operations sharing this key, including waiting work.
  public func cancel(key: TaskKey) {
    cancel(query: .key(key))
  }

  public func cancelAll() {
    cancel(query: .all)
  }
}

/// Keeps a completion box alive only until a caller-facing task registers its continuation.
private final class TaskResultContinuationRegistration<T>: @unchecked Sendable {

  private let lock = NSLock()
  private var box: AutoReleaseContinuationBox<T>?

  init(box: AutoReleaseContinuationBox<T>) {
    self.box = box
  }

  func setContinuation(_ continuation: UnsafeContinuation<T, Error>) {
    lock.lock()
    let box = self.box
    self.box = nil
    lock.unlock()

    box?.setContinuation(continuation)
  }
}
