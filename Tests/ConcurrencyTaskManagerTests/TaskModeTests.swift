import ConcurrencyTaskManager
import Testing

private struct Limit: TaskMode {
  let count: Int

  func submit(_ context: inout TaskSubmissionContext) {
    if context.taskCount < count {
      context.enqueue()
    } else {
      context.discard()
    }
  }
}

extension TaskMode where Self == Limit {
  fileprivate static func limit(_ count: Int) -> Self { .init(count: count) }
}

@Suite struct TaskModeTests {
  @Test func concurrentOperationsCanBeCancelledAsAGroup() async {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let first = manager.task(key: "uploads", mode: .concurrent) { await release.wait() }
    let second = manager.taskDetached(key: "uploads", mode: .concurrent) { await release.wait() }
    let other = manager.task(key: "sync", mode: .concurrent) { await release.wait() }

    #expect(manager.count(query: .key("uploads")) == 2)
    manager.cancel(key: "uploads")
    #expect(!manager.exists(query: .key("uploads")))
    await release.open()
    await expectCancellation(from: first)
    await expectCancellation(from: second)
    #expect(!other.isCancelled)
    await manager.waitForAll()
  }

  @Test func concreteQueryTypesArePreserved() {
    // Infer the mode before checking its type so the expected type cannot
    // influence overload resolution.
    func infer<Mode: TaskMode>(_ mode: Mode) -> Mode { mode }
    let cancel = infer(.cancelExisting(query: .key("search")))
    let wait = infer(.waitForExisting(query: .key("save")))
    let discard = infer(.discardIfBusy(query: .all))
    let _: CancelExisting<TaskKeyQuery> = cancel
    let _: WaitForExisting<TaskKeyQuery> = wait
    let _: DiscardIfBusy<AllTasksQuery> = discard

    let modes: [any TaskMode] = [CancelExisting(), WaitForExisting(), DiscardIfBusy()]
    #expect(modes[0] is CancelExisting<SameKeyQuery>)
    #expect(modes[1] is WaitForExisting<SameKeyQuery>)
    #expect(modes[2] is DiscardIfBusy<SameKeyQuery>)
  }

  @Test
  @available(*, deprecated)
  func legacyModeNamesPreserveQueryTypes() {
    let defaults: [any TaskMode] = [.dropCurrent, .waitInCurrent, .dropIfBusy]
    #expect(defaults[0] is CancelExisting<SameKeyQuery>)
    #expect(defaults[1] is WaitForExisting<SameKeyQuery>)
    #expect(defaults[2] is DiscardIfBusy<SameKeyQuery>)

    let _: DropCurrent<SameKeyQuery> = DropCurrent()
    let _: WaitInCurrent<SameKeyQuery> = WaitInCurrent()
    let _: DropIfBusy<SameKeyQuery> = DropIfBusy()

    let query: any TaskQuery = .all
    let modes: [any TaskMode] = [
      .dropCurrent(query: .key("a")), .waitInCurrent(query: .all), .dropIfBusy(query: .sameKey),
      .dropCurrent(query: query), .waitInCurrent(query: query), .dropIfBusy(query: query),
    ]
    #expect(modes[0] is CancelExisting<TaskKeyQuery>)
    #expect(modes[1] is WaitForExisting<AllTasksQuery>)
    #expect(modes[2] is DiscardIfBusy<SameKeyQuery>)
    #expect(modes[3] is CancelExisting<AnyTaskQuery>)
    #expect(modes[4] is WaitForExisting<AnyTaskQuery>)
    #expect(modes[5] is DiscardIfBusy<AnyTaskQuery>)
  }

  @Test @MainActor func modesAcceptRuntimeSelectedQueries() async throws {
    let manager = TaskManager()
    let query: any TaskQuery = .key("a")
    let first = manager.task(key: "a", mode: .waitForExisting) {
      Issue.record("Replaced operation ran")
    }
    let rejected = manager.task(key: "b", mode: .discardIfBusy(query: query)) {}
    let waiting = manager.task(key: "c", mode: .waitForExisting(query: query)) { 1 }
    let replacement = manager.task(key: "d", mode: .cancelExisting(query: query)) { 2 }

    await expectCancellation(from: first)
    await expectCancellation(from: rejected)
    #expect(try await waiting.value == 1)
    #expect(try await replacement.value == 2)
  }

  @Test @MainActor func sameKeyIsResolvedForEachSubmission() async throws {
    let manager = TaskManager()
    let replace = CancelExisting(query: .sameKey)
    let first = manager.task(key: "a", mode: replace) {
      Issue.record("Replaced operation ran")
    }
    let other = manager.task(key: "b", mode: replace) { 1 }
    let latest = manager.task(key: "a", mode: .cancelExisting(query: .sameKey)) { 2 }
    let rejected = manager.task(key: "b", mode: .discardIfBusy(query: .sameKey)) {
      Issue.record("Rejected operation ran")
    }
    let next = manager.task(key: "a", mode: .waitForExisting(query: .sameKey)) { 3 }

    #expect(first.isCancelled)
    #expect(rejected.isCancelled)
    #expect(manager.count(query: .key("a")) == 2)
    #expect(manager.count(query: .key("b")) == 1)
    await expectCancellation(from: first)
    await expectCancellation(from: rejected)
    #expect(try await other.value == 1)
    #expect(try await latest.value == 2)
    #expect(try await next.value == 3)
  }

  @Test func customLimitAllowsConcurrentWorkUpToTheLimitPerKey() async throws {
    let manager = TaskManager()
    let release = NonCooperativeGate()

    let first = manager.task(key: "a", mode: .limit(2)) {
      await release.wait()
      return 1
    }
    let secondStarted = UnfairLockAtomic(false)
    let second = manager.task(key: "a", mode: .limit(2)) {
      secondStarted.value = true
      await release.wait()
      return 2
    }
    let rejected = manager.taskDetached(key: "a", mode: .limit(2)) {
      Issue.record("Rejected operation ran")
    }
    let independent = manager.task(key: "b", mode: .limit(2)) { 3 }

    #expect(rejected.isCancelled)
    #expect(await waitUntil { secondStarted.value })
    await release.open()
    await #expect(throws: CancellationError.self) { try await rejected.value }
    #expect(try await first.value == 1)
    #expect(try await second.value == 2)
    #expect(try await independent.value == 3)
    await manager.waitForAll()
  }

  @Test(arguments: [true, false])
  func storedMode(replace: Bool) async throws {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let mode: any TaskMode = replace ? .cancelExisting : .waitForExisting
    let first = manager.task(key: "a", mode: .waitForExisting) {
      await release.wait()
      return 1
    }
    let second = manager.task(key: "a", mode: mode) { 2 }

    #expect(first.isCancelled == replace)
    await release.open()
    if replace {
      await expectCancellation(from: first)
    } else {
      #expect(try await first.value == 1)
    }
    #expect(try await second.value == 2)
  }
}
