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
  private var waitsForSameKey = false

  private init(key: TaskKey, store: TaskStore) {
    self.key = key
    self.store = store
  }

  // End the snapshot's lifetime before mutating the store to avoid copy-on-write on every insert.
  static func resolve(key: TaskKey, mode: some TaskMode, store: TaskStore) -> Submission {
    var context = TaskSubmissionContext(key: key, store: store)
    mode.submit(&context)
    if context.submission.shouldEnqueue && !context.waitsForSameKey {
      // Reuse of a key is serial even for custom modes that only call enqueue().
      context.waitFor(query: .sameKey)
    }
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
    if let target = resolved as? TaskKeyQuery, target.key == key {
      waitsForSameKey = true
    }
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

  /// Accept the new operation. The last call to enqueue or discard wins.
  public mutating func enqueue() {
    submission.shouldEnqueue = true
  }

  /// Reject the operation with CancellationError. This is the default.
  public mutating func discard() {
    submission.shouldEnqueue = false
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
  /// For example, `.dropCurrent(query: .label("search"))` replaces searches across keys.
  /// Unmatched operations keep running or waiting. The new operation waits behind
  /// any of them that share its key. Cancelled work may still be cleaning up when it starts.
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
  /// Waits for both the operations matching `query` and earlier work under the new operation's key.
  ///
  /// For example, `.waitInCurrent(query: .label("upload"))` lets an export wait for
  /// uploads registered at submission time. Later uploads do not extend the wait.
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
  /// For example, `.dropIfBusy(query: .label("sync"))` skips a request when a sync
  /// is pending on any key. Existing work continues, and awaiting the skipped
  /// task's `value` throws `CancellationError`. If nothing matches, the new operation
  /// is accepted and waits behind any earlier work sharing its key.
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
  /// Cancels matches of a runtime-selected query. The new operation waits behind
  /// any remaining work under its own key.
  @_disfavoredOverload
  public static func dropCurrent(query: any TaskQuery) -> Self { .init(query: query) }
}

extension WaitInCurrent where Query == AnyTaskQuery {
  public init(query: any TaskQuery) { self.init(query: AnyTaskQuery(query)) }
}

extension TaskMode where Self == WaitInCurrent<AnyTaskQuery> {
  /// Waits for the current matches of a runtime-selected query and earlier
  /// operations under the same key. Later submissions do not extend the wait.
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
