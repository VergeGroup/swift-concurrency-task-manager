import Foundation
import os.lock

public protocol TaskKeyType {

}

/**
 A shared key that groups tasks for queries within a manager.

 Multiple tasks can share a key and run concurrently. With `.waitForExisting`, they run in submission order.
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

  /// Tests the stored values, skipping type-only markers such as `TaskKey(UploadKey.self)`.
  func contains<Value>(_ type: Value.Type, where predicate: (Value) -> Bool) -> Bool {
    nodes.contains { node in
      let value: Value? = switch node {
      case .int(let value): value as? Value
      case .int64(let value): value as? Value
      case .string(let value): value as? Value
      case .boolean(let value): value as? Value
      case .anyHashable(let value): value.base as? Value
      case .type: nil
      }
      guard let value else { return false }
      return predicate(value)
    }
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
