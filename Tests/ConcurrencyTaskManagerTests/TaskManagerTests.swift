import ConcurrencyTaskManager
import Testing

@discardableResult
func dummyTask<V>(_ v: V, nanoseconds: UInt64) async -> V {
  try? await Task.sleep(nanoseconds: nanoseconds)
  return v
}

@Suite struct TaskManagerTests {

  @Test func runDistinctTasks() async {

    let manager = TaskManager()

    let events: UnfairLockAtomic<[String]> = .init([])

    manager.task(key: .distinct(), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 1)
      events.modify { $0.append("1") }
    }
    manager.task(key: .distinct(), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 1)
      events.modify { $0.append("2") }
    }
    manager.task(key: .distinct(), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 1)
      events.modify { $0.append("3") }
    }

    await manager.waitForAll()

    #expect(Set(events.value) == Set(["1", "2", "3"]))

  }

  @Test func cancelExistingTaskInKey() async {

    let manager = TaskManager()

    let events: UnfairLockAtomic<[String]> = .init([])

    for i in (0..<10) {
      try? await Task.sleep(nanoseconds: 100_000_000)
      manager.task(key: .init("request"), mode: .cancelExisting) {
        await dummyTask("", nanoseconds: 1_000_000_000)
        guard Task.isCancelled == false else { return }
        events.modify { $0.append("\(i)") }
      }
    }

    try? await Task.sleep(nanoseconds: 2_000_000_000)

    #expect(events.value == ["9"])
  }

  @Test func waitCurrentTaskInKey() async {

    let manager = TaskManager()

    let events: UnfairLockAtomic<[String]> = .init([])

    manager.task(key: .init("request"), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 5_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("1") }
    }

    try? await Task.sleep(nanoseconds: 1_000)

    manager.task(key: .init("request"), mode: .waitForExisting) {
      await dummyTask("", nanoseconds: 5_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("2") }
    }

    try? await Task.sleep(nanoseconds: 1_000_000_000)

    #expect(events.value == ["1", "2"])
  }

  @Test func cancelSpecificKey() async {
    let manager = TaskManager()

    let events: UnfairLockAtomic<[String]> = .init([])

    // Start tasks with different keys
    manager.task(key: .init("key1"), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 1_000_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("key1") }
    }

    manager.task(key: .init("key2"), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 1_000_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("key2") }
    }

    manager.task(key: .init("key3"), mode: .cancelExisting) {
      await dummyTask("", nanoseconds: 1_000_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("key3") }
    }

    // Give tasks time to start
    try? await Task.sleep(nanoseconds: 100_000_000)

    // Cancel only key2
    manager.cancel(key: .init("key2"))

    // Wait for remaining tasks to complete
    try? await Task.sleep(nanoseconds: 2_000_000_000)

    // key1 and key3 should complete, key2 should be cancelled
    #expect(Set(events.value) == Set(["key1", "key3"]))
  }
  
  @Test func cancelKeyWithMultipleQueuedTasks() async {
    let manager = TaskManager()

    let events: UnfairLockAtomic<[String]> = .init([])

    // Queue multiple tasks on the same key
    manager.task(key: .init("queue"), mode: .waitForExisting) {
      await dummyTask("", nanoseconds: 500_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("task1") }
    }

    manager.task(key: .init("queue"), mode: .waitForExisting) {
      await dummyTask("", nanoseconds: 500_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("task2") }
    }

    manager.task(key: .init("queue"), mode: .waitForExisting) {
      await dummyTask("", nanoseconds: 500_000_000)
      guard Task.isCancelled == false else { return }
      events.modify { $0.append("task3") }
    }

    // Give first task time to start
    try? await Task.sleep(nanoseconds: 100_000_000)

    // Cancel all tasks for this key
    manager.cancel(key: .init("queue"))

    // Wait to ensure no tasks complete
    try? await Task.sleep(nanoseconds: 2_000_000_000)

    // No tasks should have completed
    #expect(events.value == [])
  }
  
  @Test func cancelNonexistentKey() async {
    let manager = TaskManager()

    // This should not crash
    manager.cancel(key: .init("nonexistent"))

    // Verify manager still works after cancelling nonexistent key
    let completed = UnfairLockAtomic<Bool>(false)

    manager.task(key: .init("test"), mode: .cancelExisting) {
      completed.modify { $0 = true }
    }

    try? await Task.sleep(nanoseconds: 100_000_000) // 100ms

    #expect(completed.value)
  }

  @Test func discardIfBusyPreservesRunningAndQueuedWork() async throws {
    let manager = TaskManager()
    let key = TaskKey("refresh")
    let started = NonCooperativeGate()
    let finish = NonCooperativeGate()
    let didStartDiscardedTask = UnfairLockAtomic(false)

    let running = manager.task(key: key, mode: .discardIfBusy) {
      await started.open()
      await finish.wait()
      return "running"
    }
    await started.wait()

    let queued = manager.task(key: key, mode: .waitForExisting) { "queued" }
    let discarded = manager.taskDetached(key: key, mode: .discardIfBusy) {
      didStartDiscardedTask.value = true
    }
    #expect(discarded.isCancelled)

    let independent = manager.task(key: "other", mode: .discardIfBusy) { "independent" }
    let independentResult = await independent.result

    await finish.open()
    await expectCancellation(from: discarded)
    #expect(didStartDiscardedTask.value == false)
    #expect(try await running.value == "running")
    #expect(try await queued.value == "queued")
    #expect(try independentResult.get() == "independent")

    let next = manager.task(key: key, mode: .discardIfBusy) { "next" }
    #expect(try await next.value == "next")
  }

  @Test func discardIfBusyDiscardsWorkWhileWaitingForADependency() async throws {
    let manager = TaskManager()
    let key = TaskKey("refresh")
    let events = UnfairLockAtomic<[String]>([])
    let release = NonCooperativeGate()
    manager.task(key: "dependency", mode: .waitForExisting) { await release.wait() }

    let first = manager.task(key: key, mode: .waitForExisting(query: .key("dependency"))) {
      events.modify { $0.append("first") }
    }
    let discarded = manager.task(key: key, mode: .discardIfBusy) {
      events.modify { $0.append("discarded") }
    }
    #expect(discarded.isCancelled)
    #expect(events.value.isEmpty)

    let discardedCompleted = UnfairLockAtomic(false)
    Task {
      await expectCancellation(from: discarded)
      discardedCompleted.value = true
    }
    #expect(await waitUntil { discardedCompleted.value })

    await release.open()

    try await first.value
    #expect(events.value == ["first"])
  }

  @Test func staleCompletedNodeDoesNotAdvanceReplacementQueue() async {
    let manager = TaskManager()
    let key = TaskKey("stale-completion")
    let oldTaskGate = NonCooperativeGate()
    let replacementTaskGate = NonCooperativeGate()

    let oldTaskStarted = NonCooperativeGate()
    let oldOperationFinished = NonCooperativeGate()
    let replacementTaskStarted = NonCooperativeGate()
    let didStartQueuedTask = UnfairLockAtomic(false)

    let oldTask = manager.task(key: key, mode: .cancelExisting) {
      await oldTaskStarted.open()
      await oldTaskGate.wait()
      await oldOperationFinished.open()
    }

    await oldTaskStarted.wait()

    let replacementTask = manager.task(key: key, mode: .cancelExisting) {
      await replacementTaskStarted.open()
      await replacementTaskGate.wait()
    }

    await replacementTaskStarted.wait()

    let queuedTask = manager.task(key: key, mode: .waitForExisting) {
      didStartQueuedTask.value = true
    }

    await oldTaskGate.open()
    await oldOperationFinished.wait()

    await expectCancellation(from: oldTask)

    let didStartBeforeReplacementFinished = await waitUntil(timeoutMilliseconds: 250) {
      didStartQueuedTask.value
    }
    #expect(didStartBeforeReplacementFinished == false)

    await replacementTaskGate.open()

    let didStartAfterReplacementFinished = await waitUntil {
      didStartQueuedTask.value
    }
    #expect(didStartAfterReplacementFinished)

    do {
      _ = try await replacementTask.value
      _ = try await queuedTask.value
    } catch {
      Issue.record("Expected the current queue to finish, received \(error)")
    }
  }

  @Test func cancellationReleasesQueuedCapturesWhileTheHeadIsStillRunning() async {
    let manager = TaskManager()
    let key = TaskKey("release-queued-capture")
    let started = NonCooperativeGate()
    let releaseHead = NonCooperativeGate()
    let didRelease = UnfairLockAtomic(false)

    let running = manager.task(key: key, mode: .waitForExisting) {
      await started.open()
      await releaseHead.wait()
    }
    await started.wait()

    let queued: Task<Void, Error>
    do {
      let capture = DeinitProbe {
        #expect(manager.isRunning(for: key) == false)
        didRelease.value = true
      }
      queued = manager.task(key: key, mode: .waitForExisting) {
        withExtendedLifetime(capture) {
          _ = Issue.record("The queued operation must not run")
        }
      }
    }

    manager.cancel(key: key)
    await expectCancellation(from: queued)
    #expect(didRelease.value)

    await releaseHead.open()
    await expectCancellation(from: running)
  }

  @Test func concurrentKeyAndHandleCancellationReleaseWaitingWork() async throws {
    let manager = TaskManager()
    let releaseHead = NonCooperativeGate()
    let head = manager.task(key: "head", mode: .concurrent) { await releaseHead.wait() }
    let released = UnfairLockAtomic(0)

    let waiting = (0..<32).map { _ in
      let probe = DeinitProbe {
        // Reenter the manager to check that captures are released outside its lock.
        _ = manager.count(query: .all)
        released.modify { $0 += 1 }
      }
      return manager.task(key: "waiting", mode: .waitForExisting(query: .key("head"))) {
        withExtendedLifetime(probe) {
          _ = Issue.record("Cancelled operation ran")
        }
      }
    }

    await withTaskGroup(of: Void.self) { group in
      for handle in waiting {
        group.addTask { handle.cancel() }
      }
      group.addTask { manager.cancel(key: "waiting") }
    }
    for handle in waiting { await expectCancellation(from: handle) }

    #expect(await waitUntil { released.value == waiting.count })
    #expect(manager.count(query: .all) == 1)
    await releaseHead.open()
    try await head.value
    await manager.waitForAll()
    #expect(!manager.exists(query: .all))
  }

  @Test @MainActor
  func cancelAllBeforeOperationStartsSkipsOperation() async {
    let manager = TaskManager()
    let didStart = UnfairLockAtomic(false)

    let task = manager.task(key: "cancel-before-entry", mode: .cancelExisting) {
      didStart.value = true
    }
    // The inherited MainActor operation cannot enter until this test suspends.
    manager.cancelAll()

    await expectCancellation(from: task)
    #expect(didStart.value == false)
  }

  @Test @MainActor
  func cancelKeyBeforeOperationStartsSkipsOperation() async {
    let manager = TaskManager()
    let key = TaskKey("cancel-key-before-entry")
    let didStart = UnfairLockAtomic(false)

    let task = manager.task(key: key, mode: .cancelExisting) {
      didStart.value = true
    }
    manager.cancel(key: key)

    await expectCancellation(from: task)
    #expect(didStart.value == false)
  }

  @Test @MainActor
  func replacingTaskBeforeOperationStartsSkipsOldOperation() async throws {
    let manager = TaskManager()
    let key = TaskKey("replace-before-entry")
    let events = UnfairLockAtomic<[String]>([])

    let oldTask = manager.task(key: key, mode: .cancelExisting) {
      events.modify { $0.append("old") }
    }
    let replacement = manager.task(key: key, mode: .cancelExisting) {
      events.modify { $0.append("replacement") }
    }

    await expectCancellation(from: oldTask)
    try await replacement.value
    #expect(events.value == ["replacement"])
  }

  @Test func invalidatingUnstartedQueuedTaskCompletesWithCancellationError() async {
    let manager = TaskManager()
    let key = TaskKey("queued-invalidation")
    let oldTaskGate = NonCooperativeGate()
    let replacementTaskGate = NonCooperativeGate()

    let oldTaskStarted = NonCooperativeGate()
    let oldTask = manager.task(key: key, mode: .cancelExisting) {
      await oldTaskStarted.open()
      await oldTaskGate.wait()
    }

    await oldTaskStarted.wait()

    let didStartQueuedTask = UnfairLockAtomic(false)
    let queuedTask = manager.task(key: key, mode: .waitForExisting) {
      didStartQueuedTask.value = true
    }

    let queuedTaskOutcome = UnfairLockAtomic<Result<Void, Error>?>(nil)
    let queuedTaskObserver = Task {
      do {
        _ = try await queuedTask.value
        queuedTaskOutcome.value = .success(())
      } catch {
        queuedTaskOutcome.value = .failure(error)
      }
    }

    let replacementTask = manager.task(key: key, mode: .cancelExisting) {
      await replacementTaskGate.wait()
    }

    let didFinishQueuedTask = await waitUntil {
      queuedTaskOutcome.value != nil
    }
    #expect(didFinishQueuedTask)
    #expect(didStartQueuedTask.value == false)

    switch queuedTaskOutcome.value {
    case .failure(let error) where error is CancellationError:
      break
    case .failure(let error):
      Issue.record("Expected CancellationError, received \(error)")
    case .success:
      Issue.record("Expected the invalidated queued task to fail")
    case nil:
      Issue.record("Expected the invalidated queued task to finish")
    }

    await oldTaskGate.open()
    await replacementTaskGate.open()

    await expectCancellation(from: oldTask)
    _ = try? await replacementTask.value
    queuedTaskObserver.cancel()
  }
}

private final class DeinitProbe: Sendable {

  private let onDeinit: @Sendable () -> Void

  init(_ onDeinit: @escaping @Sendable () -> Void) {
    self.onDeinit = onDeinit
  }

  deinit {
    onDeinit()
  }
}

func expectCancellation<Success>(from task: Task<Success, Error>) async {
  do {
    _ = try await task.value
    Issue.record("Expected the task to throw CancellationError")
  } catch is CancellationError {
  } catch {
    Issue.record("Expected CancellationError, received \(error)")
  }
}

func waitUntil(
  timeoutMilliseconds: Int = 1_000,
  condition: @escaping @Sendable () -> Bool
) async -> Bool {
  for _ in 0..<timeoutMilliseconds / 10 {
    guard condition() == false else { return true }
    try? await Task.sleep(nanoseconds: 10_000_000)
  }

  return condition()
}

/**
 A manually opened gate that deliberately ignores cancellation while suspended.

 Tests use it to model work that keeps running after its task receives a cancellation request.
 */
actor NonCooperativeGate {

  private var isOpen = false
  private var waiters: [CheckedContinuation<Void, Never>] = []

  func wait() async {
    guard isOpen == false else { return }

    await withCheckedContinuation { continuation in
      waiters.append(continuation)
    }
  }

  func open() {
    isOpen = true

    let pendingWaiters = waiters
    waiters.removeAll()

    for waiter in pendingWaiters {
      waiter.resume()
    }
  }
}
