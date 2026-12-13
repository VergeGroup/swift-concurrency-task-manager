/// Immutable properties of an operation visible to a query.
public struct TaskMetadata: Sendable {
  public let key: TaskKey
  public let label: String
}

/// Matches registered work, including operations waiting for dependencies.
/// Called synchronously under the manager lock. Keep predicates pure and do not reenter the manager.
public protocol TaskQuery: Sendable {
  func matches(_ task: TaskMetadata) -> Bool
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

extension TaskQuery where Self == TaskKeyQuery {
  /// Matches every registered operation sharing the given key.
  public static func key(_ key: TaskKey) -> Self { .init(key: key) }
}

extension TaskQuery where Self == TaskLabelQuery {
  public static func label(_ label: String) -> Self { .init(label: label) }
}

extension TaskQuery where Self == AllTasksQuery {
  public static var all: Self { .init() }
}
