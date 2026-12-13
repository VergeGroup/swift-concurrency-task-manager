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
  public static var dropCurrent: Self { .init() }
  public static func dropCurrent(query: some TaskQuery) -> Self { .init(query: query) }
}

extension TaskMode where Self == WaitInCurrent {
  public static var waitInCurrent: Self { .init() }
  public static func waitInCurrent(query: some TaskQuery) -> Self { .init(query: query) }
}

extension TaskMode where Self == DropIfBusy {
  public static var dropIfBusy: Self { .init() }
  public static func dropIfBusy(query: some TaskQuery) -> Self { .init(query: query) }
}
