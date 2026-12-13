import Foundation
import os.lock

public protocol TaskKeyType {

}

/**
 A shared key that groups tasks for queries and execution ordering within a manager.

 Multiple tasks can share a key. With `.waitInCurrent`, they run in submission order.
 Use the returned task handle to cancel one operation or `cancel(key:)` to cancel the group.

 ```swift
 enum MyRequestTask: TaskKeyType {}
 let key = TaskKey(MyRequestTask.self)
 ```
 
 */
public struct TaskKey: Hashable, Sendable, ExpressibleByStringLiteral {
  
  public typealias StringLiteralType = String

  private enum Node: Hashable, @unchecked Sendable {
    case int(Int)
    case int64(Int64)
    case string(String)
    case boolean(Bool)
    case type(ObjectIdentifier)
    case anyHashable(AnyHashable)
  }

  private var nodes: Set<Node>

  public init<Key: TaskKeyType>(_ key: Key.Type) {
    self.nodes = .init(arrayLiteral: .type(.init(Key.self)))
  }

  public init(_ hashableItem: some Hashable & Sendable) {
    self.nodes = .init(arrayLiteral: .anyHashable(hashableItem))
  }

  public init(_ value: Int64) {
    self.nodes = .init(arrayLiteral: .int64(value))
  }

  public init(_ value: Bool) {
    self.nodes = .init(arrayLiteral: .boolean(value))
  }

  public init(_ value: Int) {
    self.nodes = .init(arrayLiteral: .int(value))
  }

  public init(_ customString: String) {
    self.nodes = .init(arrayLiteral: .string(customString))
  }

  public init(stringLiteral customString: String) {
    self.nodes = .init(arrayLiteral: .string(customString))
  }

  /**
   Make new distinct key with others.
   Note that ignores the given key if it's already included in the current.
   */
  public func combined(_ other: TaskKey) -> Self {
    var new = self
    new.nodes.formUnion(other.nodes)
    return new
  }

  /// Creates a fresh key for work that should start its own group.
  public static func distinct() -> Self {
    .init(UUID().uuidString)
  }
  
  /// Makes a key with the file, line, and column number.
  public static func code(
    _ file: StaticString =  #fileID,
    _ line: UInt = #line,
    _ column: UInt = #column    
  ) -> Self {
    .init(stringLiteral: "\(file):\(line):\(column)")
  }

}

/**
 A class that manages tasks by specified keys.
 A mode can query existing operations, cancel them, or wait for their completion.
 */
public final class TaskManager: Sendable {

  public struct Configuration: Sendable {

    public init() {

    }
  }

  private struct State: Sendable {
    var store = TaskStore()
    var pause: TaskCompletion?
  }

  private let state: OSAllocatedUnfairLock<State>

  private var pause: TaskCompletion? { state.withLock { $0.pause } }

  /// Pausing prevents new operations from starting. Running operations continue.
  public var isRunning: Bool {
    get { pause == nil }
    set {
      let resumed = state.withLock { state -> TaskCompletion? in
        if newValue {
          defer { state.pause = nil }
          return state.pause
        }
        if state.pause == nil { state.pause = TaskCompletion() }
        return nil
      }
      resumed?.finish()
    }
  }

  /**
   Set the task manager is running or not.
   If false, new task will not run until the isRunning is true.
   */
  public func setIsRunning(_ isRunning: Bool) {
    self.isRunning = isRunning
  }

  // MARK: Lifecycle

  public init(configuration: Configuration = .init()) {
    self.configuration = configuration
    self.state = OSAllocatedUnfairLock(initialState: State())
  }

  deinit {
    // No one can open a paused manager's gate once it has been released.
    if !isRunning { cancelAll() }
  }

  // MARK: Public

  public let configuration: Configuration

  /// Includes running, waiting, and paused work.
  public func isRunning(for key: TaskKey) -> Bool {
    exists(query: .key(key))
  }

  public func exists(query: some TaskQuery) -> Bool {
    state.withLock { $0.store.exists(query) }
  }

  public func count(query: some TaskQuery) -> Int {
    state.withLock { $0.store.count(query) }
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
  /// operation itself. The caller controls admission and resumption of paused work.
  public func waitForAll() async {
    let signals = state.withLock { $0.store.unfinished }
    for signal in signals {
      await signal.wait()
    }
  }

  /// Registers an asynchronous operation
  ///
  /// Checks cancellation before invoking the operation. Once started, the operation
  /// must cooperate with cancellation across its own suspension points.
  /// - Parameters:
  ///   - label: Label for queries and debugging
  ///   - key: Shared key for ordering and querying related tasks.
  ///   - mode: How to handle existing work and the new submission.
  ///   - priority: Priority of the worker that waits and invokes the operation.
  ///   - operation: Work to perform after all selected dependencies finish.
  /// - Returns: A handle that cancels only this registration when cancelled.
  @discardableResult
  public func task<Return>(
    label: String = "",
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
      label: label,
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
        self?.state.withLock { $0.store.finish(node) }

        if Task.isCancelled || node.isInvalidated || referenceTask.isCancelled {
          extendedContinuation.resume(throwing: CancellationError())
        } else {
          extendedContinuation.resume(with: result)
        }

      } onCancel: {
        referenceTask.cancel()
      }
    }

    let actions = state.withLock { state in
      let submission = TaskSubmissionContext.resolve(key: key, mode: mode, store: state.store)
      var actions = state.store.cancel(submission.cancellations.values)
      if submission.shouldEnqueue {
        newNode.setDependencies(Array(submission.dependencies.values))
        state.store.insert(newNode)
      } else if let discard = newNode.prepareInvalidation() {
        actions.append(discard)
      }
      return actions
    }
    // Cancellation handlers may reenter the manager. Notify them before starting
    // the replacement, which may itself have been cancelled in the meantime.
    for action in actions { action.notify() }
    newNode.activate(priority: priority) { [weak self] in self?.pause }
    return referenceTask
  }

  public func taskDetached<Return>(
    label: String = "",
    key: TaskKey,
    mode: some TaskMode,
    priority: TaskPriority = .userInitiated,
    _ action: @Sendable @escaping () async throws -> Return
  ) -> Task<Return, Error> {
    task(label: label, key: key, mode: mode, priority: priority, action)
  }

  private func cancel(key: TaskKey, id: UUID) {
    let action = state.withLock { $0.store.cancel(key: key, id: id) }
    action?.notify()
  }

  /// Cancels the operations that match at the time of this call.
  public func cancel(query: some TaskQuery) {
    let actions = state.withLock { state in
      let matches = state.store.matching(query)
      return state.store.cancel(matches)
    }
    for action in actions { action.notify() }
  }

  /// Cancels all registered operations sharing this key, including waiting and paused work.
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
