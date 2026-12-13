// Swift can lose the @Sendable context of a trailing closure in a leading-dot
// expression passed to a generic parameter. These overloads supply that context
// for inline .matching calls. Prefer the generic overloads for typed arguments.
extension TaskManager {
  @_disfavoredOverload
  public func exists<Value>(query: MatchingTaskQuery<Value>) -> Bool { exists(query: query) }

  @_disfavoredOverload
  public func count<Value>(query: MatchingTaskQuery<Value>) -> Int { count(query: query) }

  @_disfavoredOverload
  public func cancel<Value>(query: MatchingTaskQuery<Value>) { cancel(query: query) }

  @_disfavoredOverload
  @discardableResult
  public func task<Return>(
    key: TaskKey,
    mode: any TaskMode,
    priority: TaskPriority = .userInitiated,
    @_inheritActorContext _ operation: @Sendable @escaping @isolated(any) () async throws -> Return
  ) -> Task<Return, Error> {
    task(key: key, mode: mode, priority: priority, operation)
  }

  @_disfavoredOverload
  public func taskDetached<Return>(
    key: TaskKey,
    mode: any TaskMode,
    priority: TaskPriority = .userInitiated,
    _ action: @Sendable @escaping () async throws -> Return
  ) -> Task<Return, Error> {
    task(key: key, mode: mode, priority: priority, action)
  }
}

extension TaskSubmissionContext {
  @_disfavoredOverload
  public func exists<Value>(query: MatchingTaskQuery<Value>) -> Bool { exists(query: query) }

  @_disfavoredOverload
  public func count<Value>(query: MatchingTaskQuery<Value>) -> Int { count(query: query) }

  @_disfavoredOverload
  public mutating func waitFor<Value>(query: MatchingTaskQuery<Value>) { waitFor(query: query) }

  @_disfavoredOverload
  public mutating func cancel<Value>(query: MatchingTaskQuery<Value>) { cancel(query: query) }
}
