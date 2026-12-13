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
    return context.submission
  }

  public func exists(query: some TaskSubmissionQuery) -> Bool {
    store.exists(query.resolve(for: key), excluding: submission.cancellations)
  }

  public func count(query: some TaskSubmissionQuery) -> Int {
    store.count(query.resolve(for: key), excluding: submission.cancellations)
  }

  /// Wait for the current matches to finish, irrespective of their results.
  /// Later registrations do not extend this wait.
  public mutating func waitFor(query: some TaskSubmissionQuery) {
    let resolved = query.resolve(for: key)
    for node in store.dependencies(for: resolved, excluding: submission.cancellations) {
      submission.dependencies[node.id] = node.completion
    }
  }

  /// Cancel the matches. Subsequent queries in this submission exclude them.
  public mutating func cancel(query: some TaskSubmissionQuery) {
    for node in store.matching(query.resolve(for: key), excluding: submission.cancellations) {
      submission.cancellations[node.id] = node
    }
  }

  public mutating func cancelCurrent() {
    cancel(query: sameKey)
  }

  /// Accept the operation with only the dependencies requested through `waitFor(query:)`.
  /// To run in submission order within a key, call `waitFor(query: .sameKey)` first.
  /// The last call to enqueue or discard wins.
  public mutating func enqueue() {
    submission.shouldEnqueue = true
  }

  /// Reject the operation with CancellationError. This is the default.
  public mutating func discard() {
    submission.shouldEnqueue = false
  }
}

/// Accepts an operation without inspecting or changing existing work.
public struct Concurrent: TaskMode {
  public init() {}

  public func submit(_ context: inout TaskSubmissionContext) {
    context.enqueue()
  }
}

public struct DropCurrent<Query: TaskSubmissionQuery>: TaskMode {
  private let query: Query

  public init(query: Query = .sameKey) { self.query = query }

  public func submit(_ context: inout TaskSubmissionContext) {
    context.cancel(query: query)
    context.enqueue()
  }
}

public struct WaitInCurrent<Query: TaskSubmissionQuery>: TaskMode {
  private let query: Query

  public init(query: Query = .sameKey) { self.query = query }

  public func submit(_ context: inout TaskSubmissionContext) {
    context.waitFor(query: query)
    context.enqueue()
  }
}

public struct DropIfBusy<Query: TaskSubmissionQuery>: TaskMode {
  private let query: Query

  public init(query: Query = .sameKey) { self.query = query }

  public func submit(_ context: inout TaskSubmissionContext) {
    if context.exists(query: query) {
      context.discard()
    } else {
      context.enqueue()
    }
  }
}

extension TaskMode where Self == Concurrent {
  /// Allows the operation to run alongside earlier work, even on the same key.
  ///
  /// Use this to group independent uploads under one key for cancellation.
  /// A later `.waitInCurrent` on that key waits for all outstanding uploads.
  /// The order in which concurrent operations start or finish is unspecified.
  public static var concurrent: Self { .init() }
}

extension TaskMode where Self == DropCurrent<SameKeyQuery> {
  /// Cancels all running and waiting operations with the same key and accepts the new one.
  ///
  /// Use this for search suggestions when only the latest request matters.
  /// Cancellation is cooperative, so the new operation can start while an earlier
  /// request is still cleaning up.
  public static var dropCurrent: Self { .init() }
}

extension TaskMode {
  /// Cancels every operation matching `query` at submission time, then accepts the new one.
  ///
  /// For example, a manual refresh can use `.dropCurrent(query: .key("prefetch"))`
  /// to cancel pending prefetches. The refresh can start while cancelled work
  /// cleans up and can run alongside unmatched work sharing its own key.
  public static func dropCurrent<Query: TaskSubmissionQuery>(query: Query) -> DropCurrent<Query>
  where Self == DropCurrent<Query> {
    .init(query: query)
  }
}

extension TaskMode where Self == WaitInCurrent<SameKeyQuery> {
  /// Runs the new operation after earlier operations registered under the same key finish.
  ///
  /// Use this to save edits in submission order. An earlier failure does not
  /// prevent the next save from running. Cancelling a waiting save preserves
  /// the order of the remaining saves.
  public static var waitInCurrent: Self { .init() }
}

extension TaskMode {
  /// Waits for the operations matching `query` at submission time.
  ///
  /// For example, `.waitInCurrent(query: .key("uploads"))` lets an export wait for
  /// existing uploads. Unmatched work sharing the export's key and later uploads
  /// do not add dependencies.
  /// The export can run even if an upload fails. A cancelled running upload must
  /// finish its cleanup before the export can start.
  public static func waitInCurrent<Query: TaskSubmissionQuery>(query: Query) -> WaitInCurrent<Query>
  where Self == WaitInCurrent<Query> {
    .init(query: query)
  }
}

extension TaskMode where Self == DropIfBusy<SameKeyQuery> {
  /// Skips the new operation if any operation with the same key is running or waiting.
  ///
  /// Use this to ignore repeated refresh requests while a refresh is pending.
  /// Existing work continues. The manager returns a cancelled task for each
  /// skipped request. Awaiting its `value` throws `CancellationError`.
  public static var dropIfBusy: Self { .init() }
}

extension TaskMode {
  /// Skips the new operation if any running or waiting operation matches `query` at submission time.
  ///
  /// For example, `.dropIfBusy(query: .key("sync"))` skips a refresh while work
  /// is pending under the "sync" key. Existing work continues, and awaiting the skipped
  /// task's `value` throws `CancellationError`. If nothing matches, the new operation
  /// can run alongside existing work sharing its key.
  public static func dropIfBusy<Query: TaskSubmissionQuery>(query: Query) -> DropIfBusy<Query>
  where Self == DropIfBusy<Query> {
    .init(query: query)
  }
}

// An existential cannot itself conform to TaskQuery. Only use these overloads
// when the caller has already erased the concrete query type.
extension DropCurrent where Query == AnyTaskQuery {
  public init(query: any TaskQuery) { self.init(query: AnyTaskQuery(query)) }
}

extension TaskMode where Self == DropCurrent<AnyTaskQuery> {
  /// Cancels matches of a runtime-selected query and accepts the new operation
  /// without waiting for other work sharing its key.
  @_disfavoredOverload
  public static func dropCurrent(query: any TaskQuery) -> Self { .init(query: query) }
}

extension WaitInCurrent where Query == AnyTaskQuery {
  public init(query: any TaskQuery) { self.init(query: AnyTaskQuery(query)) }
}

extension TaskMode where Self == WaitInCurrent<AnyTaskQuery> {
  /// Waits for the current matches of a runtime-selected query.
  /// Later submissions do not extend the wait.
  @_disfavoredOverload
  public static func waitInCurrent(query: any TaskQuery) -> Self { .init(query: query) }
}

extension DropIfBusy where Query == AnyTaskQuery {
  public init(query: any TaskQuery) { self.init(query: AnyTaskQuery(query)) }
}

extension TaskMode where Self == DropIfBusy<AnyTaskQuery> {
  /// Skips the new operation if a runtime-selected query matches existing work.
  /// Awaiting the skipped task's value throws `CancellationError`.
  @_disfavoredOverload
  public static func dropIfBusy(query: any TaskQuery) -> Self { .init(query: query) }
}
