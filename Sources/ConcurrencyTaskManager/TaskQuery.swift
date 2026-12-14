/// A query that can use the key of the operation being submitted.
public protocol TaskSubmissionQuery: Sendable {
  associatedtype Resolved: TaskQuery

  /// Resolves the query under the manager lock. Do not reenter the manager.
  func resolve(for key: TaskKey) -> Resolved
}

/// Matches registered work, including operations waiting for dependencies.
/// Called synchronously under the manager lock. Keep predicates pure and do not reenter the manager.
public protocol TaskQuery: TaskSubmissionQuery where Resolved == Self {
  func matches(_ key: TaskKey) -> Bool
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
  public func matches(_ key: TaskKey) -> Bool { base.matches(key) }
}

public struct TaskKeyQuery: TaskQuery {
  let key: TaskKey
  public func matches(_ candidate: TaskKey) -> Bool { candidate == key }
}

/// Tests a task's single key value against a typed predicate.
public struct MatchingTaskQuery<Value>: TaskQuery {
  fileprivate let predicate: @Sendable (Value) -> Bool

  public func matches(_ key: TaskKey) -> Bool {
    guard let value = key.value(as: Value.self) else { return false }
    return predicate(value)
  }
}

public struct AllTasksQuery: TaskQuery {
  public func matches(_ key: TaskKey) -> Bool { true }
}

extension TaskSubmissionQuery where Self == SameKeyQuery {
  /// Uses the key of each submission, so a mode can be reused with different keys.
  public static var sameKey: Self { .init() }
}

extension TaskSubmissionQuery where Self == TaskKeyQuery {
  /// Matches every registered operation sharing the given key.
  public static func key(_ key: TaskKey) -> Self { .init(key: key) }
}

extension TaskSubmissionQuery {
  /// Selects tasks whose key value casts to `Value` and passes `predicate`.
  ///
  /// For example, `.matching(Upload.self) { $0.userID == userID }` can select uploads
  /// across albums. The predicate is called once per tested registration of the
  /// requested type. Type markers, `.distinct()` and `.code()` are skipped.
  /// The predicate runs under the manager lock and must not reenter it.
  public static func matching<Value>(
    _ type: Value.Type, where predicate: @escaping @Sendable (Value) -> Bool
  ) -> MatchingTaskQuery<Value> where Self == MatchingTaskQuery<Value> {
    .init(predicate: predicate)
  }
}

extension TaskSubmissionQuery where Self == AllTasksQuery {
  public static var all: Self { .init() }
}

// Keep existing custom queries using matches(_ task: TaskMetadata) and task.key working.
@available(*, deprecated, renamed: "TaskKey")
public typealias TaskMetadata = TaskKey

extension TaskKey {
  @available(*, deprecated, message: "TaskQuery.matches(_:) now receives the TaskKey directly.")
  public var key: TaskKey { self }
}
