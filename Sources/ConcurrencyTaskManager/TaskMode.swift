import Foundation

/// Decides how to handle a submission.
public protocol TaskMode: Sendable {
  /// Called synchronously under the manager lock. Do not block or call back into the manager.
  func submit(_ context: inout TaskSubmissionContext)
}

struct Submission {
  var cancellations: [UUID: TaskNode] = [:]
  var dependencies: [UUID: TaskCompletion] = [:]
  var shouldEnqueue = false
}

/// A snapshot of earlier registrations and the actions requested for this submission.
public struct TaskSubmissionContext: ~Copyable {
  public let key: TaskKey
  public var sameKey: TaskKeyQuery { .key(key) }
  public var taskCount: Int { count(query: sameKey) }
  public var isBusy: Bool { exists(query: sameKey) }

  private let store: TaskStore
  private var submission = Submission()

  private init(key: TaskKey, store: TaskStore) {
    self.key = key
    self.store = store
  }

  // End the snapshot's lifetime before mutating the store to avoid copy-on-write on every insert.
  static func resolve(key: TaskKey, mode: some TaskMode, store: TaskStore) -> Submission {
    var context = TaskSubmissionContext(key: key, store: store)
    mode.submit(&context)
    if context.submission.shouldEnqueue {
      // Reuse of a key is serial even for custom modes that only call enqueue().
      context.waitFor(query: context.sameKey)
    }
    return context.submission
  }

  public func exists(query: some TaskQuery) -> Bool {
    store.exists(query, excluding: submission.cancellations)
  }

  public func count(query: some TaskQuery) -> Int {
    store.count(query, excluding: submission.cancellations)
  }

  /// Wait for the current matches to finish, irrespective of their results.
  /// Later registrations do not extend this wait.
  public mutating func waitFor(query: some TaskQuery) {
    for node in store.dependencies(for: query, excluding: submission.cancellations) {
      submission.dependencies[node.id] = node.completion
    }
  }

  /// Cancel the matches. Subsequent queries in this submission exclude them.
  public mutating func cancel(query: some TaskQuery) {
    for node in store.matching(query, excluding: submission.cancellations) {
      submission.cancellations[node.id] = node
    }
  }

  public mutating func cancelCurrent() {
    cancel(query: sameKey)
  }

  /// Accept the new operation. The last call to enqueue or discard wins.
  public mutating func enqueue() {
    submission.shouldEnqueue = true
  }

  /// Reject the operation with CancellationError. This is the default.
  public mutating func discard() {
    submission.shouldEnqueue = false
  }
}

public struct DropCurrent: TaskMode {
  private let query: (any TaskQuery)?
  public init() { query = nil }
  public init(query: some TaskQuery) { self.query = query }

  public func submit(_ context: inout TaskSubmissionContext) {
    let target: any TaskQuery = query ?? context.sameKey
    context.cancel(query: target)
    context.enqueue()
  }
}

public struct WaitInCurrent: TaskMode {
  private let query: (any TaskQuery)?
  public init() { query = nil }
  public init(query: some TaskQuery) { self.query = query }

  public func submit(_ context: inout TaskSubmissionContext) {
    if let query { context.waitFor(query: query) }
    context.enqueue()
  }
}

public struct DropIfBusy: TaskMode {
  private let query: (any TaskQuery)?
  public init() { query = nil }
  public init(query: some TaskQuery) { self.query = query }

  public func submit(_ context: inout TaskSubmissionContext) {
    let target: any TaskQuery = query ?? context.sameKey
    if context.exists(query: target) {
      context.discard()
    } else {
      context.enqueue()
    }
  }
}

extension TaskMode where Self == DropCurrent {
  /// Cancels all running and waiting operations with the same key and accepts the new one.
  ///
  /// Use this for search suggestions when only the latest request matters.
  /// Cancellation is cooperative, so the new operation can start while an earlier
  /// request is still cleaning up.
  public static var dropCurrent: Self { .init() }

  /// Cancels every operation matching `query` at submission time, then accepts the new one.
  ///
  /// For example, `.dropCurrent(query: .label("search"))` replaces searches across keys.
  /// Unmatched operations keep running or waiting. The new operation waits behind
  /// any of them that share its key. Cancelled work may still be cleaning up when it starts.
  public static func dropCurrent(query: some TaskQuery) -> Self { .init(query: query) }
}

extension TaskMode where Self == WaitInCurrent {
  /// Runs the new operation after earlier operations registered under the same key finish.
  ///
  /// Use this to save edits in submission order. An earlier failure does not
  /// prevent the next save from running. Cancelling a waiting save preserves
  /// the order of the remaining saves.
  public static var waitInCurrent: Self { .init() }

  /// Waits for both the operations matching `query` and earlier work under the new operation's key.
  ///
  /// For example, `.waitInCurrent(query: .label("upload"))` lets an export wait for
  /// uploads registered at submission time. Later uploads do not extend the wait.
  /// The export can run even if an upload fails. A cancelled running upload must
  /// finish its cleanup before the export can start.
  public static func waitInCurrent(query: some TaskQuery) -> Self { .init(query: query) }
}

extension TaskMode where Self == DropIfBusy {
  /// Skips the new operation if any operation with the same key is running or waiting.
  ///
  /// Use this to ignore repeated refresh requests while a refresh is pending.
  /// Existing work continues. The manager returns a cancelled task for each
  /// skipped request. Awaiting its `value` throws `CancellationError`.
  public static var dropIfBusy: Self { .init() }

  /// Skips the new operation if any running or waiting operation matches `query` at submission time.
  ///
  /// For example, `.dropIfBusy(query: .label("sync"))` skips a request when a sync
  /// is pending on any key. Existing work continues, and awaiting the skipped
  /// task's `value` throws `CancellationError`. If nothing matches, the new operation
  /// is accepted and waits behind any earlier work sharing its key.
  public static func dropIfBusy(query: some TaskQuery) -> Self { .init(query: query) }
}
