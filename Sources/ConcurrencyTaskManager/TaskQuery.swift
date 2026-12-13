/// Immutable properties of an operation visible to a query.
public struct TaskMetadata: Sendable {
  public let key: TaskKey
  public let label: String
}

/// A query that can use the key of the operation being submitted.
public protocol TaskSubmissionQuery: Sendable {
  associatedtype Resolved: TaskQuery

  /// Resolves the query under the manager lock. Do not reenter the manager.
  func resolve(for key: TaskKey) -> Resolved
}

/// Matches registered work, including operations waiting for dependencies.
/// Called synchronously under the manager lock. Keep predicates pure and do not reenter the manager.
public protocol TaskQuery: TaskSubmissionQuery where Resolved == Self {
  func matches(_ task: TaskMetadata) -> Bool
}

extension TaskQuery {
  /// A standalone predicate already has everything it needs to match tasks.
  public func resolve(for key: TaskKey) -> Self { self }
}

/// Selects work sharing the key of the incoming operation.
public struct SameKeyQuery: TaskSubmissionQuery {
  public func resolve(for key: TaskKey) -> TaskKeyQuery { .key(key) }
}

/// Adapts a query selected at runtime to APIs that require a concrete query type.
public struct AnyTaskQuery: TaskQuery {
  private let base: any TaskQuery

  public init(_ query: any TaskQuery) { base = query }
  public func matches(_ task: TaskMetadata) -> Bool { base.matches(task) }
}

public struct TaskKeyQuery: TaskQuery {
  let key: TaskKey
  public func matches(_ task: TaskMetadata) -> Bool { task.key == key }
}

public struct TaskLabelQuery: TaskQuery {
  let label: String
  public func matches(_ task: TaskMetadata) -> Bool { task.label == label }
}

public struct AllTasksQuery: TaskQuery {
  public func matches(_ task: TaskMetadata) -> Bool { true }
}

extension TaskSubmissionQuery where Self == SameKeyQuery {
  /// Uses the key of each submission, so a mode can be reused with different keys.
  public static var sameKey: Self { .init() }
}

extension TaskSubmissionQuery where Self == TaskKeyQuery {
  /// Matches every registered operation sharing the given key.
  public static func key(_ key: TaskKey) -> Self { .init(key: key) }
}

extension TaskSubmissionQuery where Self == TaskLabelQuery {
  public static func label(_ label: String) -> Self { .init(label: label) }
}

extension TaskSubmissionQuery where Self == AllTasksQuery {
  public static var all: Self { .init() }
}
