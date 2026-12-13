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
    let drop = infer(.dropCurrent(query: .label("search")))
    let wait = infer(.waitInCurrent(query: .key("save")))
    let reject = infer(.dropIfBusy(query: .all))
    let _: DropCurrent<TaskLabelQuery> = drop
    let _: WaitInCurrent<TaskKeyQuery> = wait
    let _: DropIfBusy<AllTasksQuery> = reject

    let modes: [any TaskMode] = [DropCurrent(), WaitInCurrent(), DropIfBusy()]
    #expect(modes[0] is DropCurrent<SameKeyQuery>)
    #expect(modes[1] is WaitInCurrent<SameKeyQuery>)
    #expect(modes[2] is DropIfBusy<SameKeyQuery>)
  }

  @Test @MainActor func modesAcceptRuntimeSelectedQueries() async throws {
    let manager = TaskManager()
    let query: any TaskQuery = .label("upload")
    let first = manager.task(label: "upload", key: "a", mode: .waitInCurrent) {
      Issue.record("Replaced operation ran")
    }
    let rejected = manager.task(key: "b", mode: .dropIfBusy(query: query)) {}
    let waiting = manager.task(key: "c", mode: .waitInCurrent(query: query)) { 1 }
    let replacement = manager.task(key: "d", mode: .dropCurrent(query: query)) { 2 }

    await expectCancellation(from: first)
    await expectCancellation(from: rejected)
    #expect(try await waiting.value == 1)
    #expect(try await replacement.value == 2)
  }

  @Test @MainActor func sameKeyIsResolvedForEachSubmission() async throws {
    let manager = TaskManager()
    let replace = DropCurrent(query: .sameKey)
    let first = manager.task(key: "a", mode: replace) {
      Issue.record("Replaced operation ran")
    }
    let other = manager.task(key: "b", mode: replace) { 1 }
    let latest = manager.task(key: "a", mode: .dropCurrent(query: .sameKey)) { 2 }
    let rejected = manager.task(key: "b", mode: .dropIfBusy(query: .sameKey)) {
      Issue.record("Rejected operation ran")
    }
    let next = manager.task(key: "a", mode: .waitInCurrent(query: .sameKey)) { 3 }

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
    let mode: any TaskMode = replace ? .dropCurrent : .waitInCurrent
    let first = manager.task(key: "a", mode: .waitInCurrent) {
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
