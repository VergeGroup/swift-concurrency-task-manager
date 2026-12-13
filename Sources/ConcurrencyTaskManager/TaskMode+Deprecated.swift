@available(*, deprecated, renamed: "CancelExisting")
public typealias DropCurrent<Query: TaskSubmissionQuery> = CancelExisting<Query>

@available(*, deprecated, renamed: "WaitForExisting")
public typealias WaitInCurrent<Query: TaskSubmissionQuery> = WaitForExisting<Query>

@available(*, deprecated, renamed: "DiscardIfBusy")
public typealias DropIfBusy<Query: TaskSubmissionQuery> = DiscardIfBusy<Query>

extension TaskMode where Self == CancelExisting<SameKeyQuery> {
  @available(*, deprecated, renamed: "cancelExisting")
  public static var dropCurrent: Self { .cancelExisting }
}

extension TaskMode where Self == WaitForExisting<SameKeyQuery> {
  @available(*, deprecated, renamed: "waitForExisting")
  public static var waitInCurrent: Self { .waitForExisting }
}

extension TaskMode where Self == DiscardIfBusy<SameKeyQuery> {
  @available(*, deprecated, renamed: "discardIfBusy")
  public static var dropIfBusy: Self { .discardIfBusy }
}

extension TaskMode {
  @available(*, deprecated, renamed: "cancelExisting(query:)")
  public static func dropCurrent<Query: TaskSubmissionQuery>(query: Query) -> CancelExisting<Query>
  where Self == CancelExisting<Query> {
    .cancelExisting(query: query)
  }

  @available(*, deprecated, renamed: "waitForExisting(query:)")
  public static func waitInCurrent<Query: TaskSubmissionQuery>(query: Query) -> WaitForExisting<Query>
  where Self == WaitForExisting<Query> {
    .waitForExisting(query: query)
  }

  @available(*, deprecated, renamed: "discardIfBusy(query:)")
  public static func dropIfBusy<Query: TaskSubmissionQuery>(query: Query) -> DiscardIfBusy<Query>
  where Self == DiscardIfBusy<Query> {
    .discardIfBusy(query: query)
  }
}

extension TaskMode where Self == CancelExisting<AnyTaskQuery> {
  @available(*, deprecated, renamed: "cancelExisting(query:)")
  @_disfavoredOverload
  public static func dropCurrent(query: any TaskQuery) -> Self { .cancelExisting(query: query) }
}

extension TaskMode where Self == WaitForExisting<AnyTaskQuery> {
  @available(*, deprecated, renamed: "waitForExisting(query:)")
  @_disfavoredOverload
  public static func waitInCurrent(query: any TaskQuery) -> Self { .waitForExisting(query: query) }
}

extension TaskMode where Self == DiscardIfBusy<AnyTaskQuery> {
  @available(*, deprecated, renamed: "discardIfBusy(query:)")
  @_disfavoredOverload
  public static func dropIfBusy(query: any TaskQuery) -> Self { .discardIfBusy(query: query) }
}
