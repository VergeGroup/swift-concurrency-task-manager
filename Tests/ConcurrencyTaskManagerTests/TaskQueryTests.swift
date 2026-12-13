import ConcurrencyTaskManager
import Testing

private struct MatchingKeys: TaskQuery {
  let keys: Set<TaskKey>

  func matches(_ task: TaskMetadata) -> Bool {
    keys.contains(task.key)
  }
}

private struct ReplaceUploads: TaskMode {
  let keys: Set<TaskKey>

  func submit(_ context: inout TaskSubmissionContext) {
    let query = MatchingKeys(keys: keys.subtracting([context.key]))
    #expect(context.count(query: query) == 2)
    context.cancel(query: query)
    let stillMatches = context.exists(query: query)
    #expect(!stillMatches)
    #expect(context.count(query: .all) == 2)
    #expect(context.taskCount == 1)
    context.cancel(query: .sameKey)
    let busy = context.isBusy
    #expect(!busy)
    #expect(context.count(query: .all) == 1)
    context.enqueue()
  }
}

@Suite struct TaskQueryTests {

  @Test func explicitQueriesIgnoreUnmatchedWorkSharingTheKey() async throws {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let first = manager.task(key: "document", mode: .waitInCurrent) {
      await release.wait()
    }
    let completed = UnfairLockAtomic(0)
    let modes: [any TaskMode] = [
      .waitInCurrent(query: .key("upload")),
      .dropIfBusy(query: .key("upload")),
      .dropCurrent(query: .key("upload")),
    ]
    for mode in modes {
      manager.task(key: "document", mode: mode) {
        completed.modify { $0 += 1 }
      }
    }

    #expect(await waitUntil { completed.value == modes.count })
    #expect(!first.isCancelled)
    await release.open()
    try await first.value
    await manager.waitForAll()
  }

  @Test(arguments: [true, false])
  func defaultWaitJoinsAllConcurrentWorkOnTheKey(releaseLatestFirst: Bool) async throws {
    let manager = TaskManager()
    let firstGate = NonCooperativeGate()
    let secondGate = NonCooperativeGate()
    let started = UnfairLockAtomic(0)
    let finished = UnfairLockAtomic(0)
    let first = manager.task(key: "shared", mode: .concurrent) {
      started.modify { $0 += 1 }
      await firstGate.wait()
      finished.modify { $0 += 1 }
    }
    let second = manager.task(key: "shared", mode: .concurrent) {
      started.modify { $0 += 1 }
      await secondGate.wait()
      finished.modify { $0 += 1 }
    }
    let joined = UnfairLockAtomic(false)
    let last = manager.task(key: "shared", mode: .waitInCurrent) {
      joined.value = true
      return finished.value
    }
    #expect(await waitUntil { started.value == 2 })
    await (releaseLatestFirst ? secondGate : firstGate).open()
    #expect(await waitUntil { finished.value == 1 })
    let ranEarly = await waitUntil(timeoutMilliseconds: 100) { joined.value }
    #expect(!ranEarly)
    await firstGate.open()
    await secondGate.open()
    try await first.value
    try await second.value
    #expect(try await last.value == 2)
  }

  @Test func sharedKeySelectsEveryRegistrationWhileHandleCancelsOnlyOne() async {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let saves = (0..<3).map { _ in
      manager.task(key: "document", mode: .waitInCurrent) { await release.wait() }
    }
    #expect(manager.count(query: .key("document")) == 3)

    saves[1].cancel()
    await expectCancellation(from: saves[1])
    #expect(manager.count(query: .key("document")) == 2)
    #expect(!saves[0].isCancelled)
    #expect(!saves[2].isCancelled)

    manager.cancel(key: "document")
    #expect(!manager.exists(query: .key("document")))
    await release.open()
    await expectCancellation(from: saves[0])
    await expectCancellation(from: saves[2])
  }

  @Test @MainActor func customQuerySeesEarlierCancellationsInTheSameSubmission() async throws {
    let manager = TaskManager()
    let keys: Set<TaskKey> = ["a", "b", "c"]
    let uploads = keys.map { key in
      manager.task(key: key, mode: .waitInCurrent) { @MainActor in
        Issue.record("Replaced upload ran")
      }
    }
    let save = manager.task(key: "save", mode: .waitInCurrent) { 1 }
    let replacement = manager.task(key: "b", mode: ReplaceUploads(keys: keys)) { 2 }

    #expect(manager.count(query: .all) == 2)
    #expect(manager.count(query: .key("save")) == 1)
    #expect(manager.count(query: MatchingKeys(keys: keys)) == 1)
    #expect(!manager.isRunning(for: "a"))
    #expect(!manager.isRunning(for: "c"))
    for task in uploads { await expectCancellation(from: task) }
    #expect(try await save.value == 1)
    #expect(try await replacement.value == 2)
    await manager.waitForAll()
    #expect(!manager.exists(query: .all))
  }

  @Test @MainActor func queryModesSelectAcrossKeysBeforeOperationEntry() async throws {
    let manager = TaskManager()
    let uploads = MatchingKeys(keys: ["a", "b"])
    let upload = manager.task(key: "a", mode: .waitInCurrent) { 1 }
    let keep = manager.task(key: "keep", mode: .waitInCurrent) { 2 }
    let rejected = manager.taskDetached(key: "b", mode: .dropIfBusy(query: uploads)) {
      Issue.record("Should have rejected this submission")
    }
    #expect(rejected.isCancelled)
    let replacement = manager.task(key: "b", mode: .dropCurrent(query: uploads)) { 3 }
    #expect(upload.isCancelled)
    #expect(!keep.isCancelled)
    #expect(manager.count(query: uploads) == 1)
    await expectCancellation(from: upload)
    await expectCancellation(from: rejected)
    #expect(try await keep.value == 2)
    #expect(try await replacement.value == 3)
  }

  @Test func waitsForMatchingSnapshotAcrossKeysOnly() async throws {
    let manager = TaskManager()
    let firstGate = NonCooperativeGate()
    let secondGate = NonCooperativeGate()
    let laterGate = NonCooperativeGate()
    let completed = UnfairLockAtomic(0)
    let observed = UnfairLockAtomic<Int?>(nil)

    manager.task(key: "a", mode: .waitInCurrent) {
      await firstGate.wait()
      completed.modify { $0 += 1 }
      throw CancellationError()
    }
    manager.task(key: "b", mode: .waitInCurrent) {
      await secondGate.wait()
      completed.modify { $0 += 1 }
    }
    manager.task(key: "c", mode: .waitInCurrent) { await laterGate.wait() }
    let uploads = MatchingKeys(keys: ["a", "b", "d"])
    let export = manager.task(key: "export", mode: .waitInCurrent(query: uploads)) {
      observed.value = completed.value
    }
    manager.task(key: "d", mode: .waitInCurrent) { await laterGate.wait() }

    await firstGate.open()
    #expect(await waitUntil { completed.value == 1 })
    #expect(observed.value == nil)
    await secondGate.open()
    #expect(await waitUntil { observed.value == 2 })
    await laterGate.open()
    try await export.value
    await manager.waitForAll()
  }

  @Test(arguments: [true, false])
  func cancellationOfMiddleDoesNotLetSuccessorOvertakeHead(sameKey: Bool) async throws {
    let manager = TaskManager()
    let gate = NonCooperativeGate()
    let headStarted = NonCooperativeGate()
    let headFinished = UnfairLockAtomic(false)
    let tailStarted = UnfairLockAtomic(false)
    let head = manager.task(key: "a", mode: .waitInCurrent) {
      await headStarted.open()
      await gate.wait()
      headFinished.value = true
    }
    await headStarted.wait()

    let middleKey: TaskKey = sameKey ? "a" : "b"
    let middle = manager.task(key: middleKey, mode: .waitInCurrent(query: .key("a"))) {
      Issue.record("Cancelled middle operation ran")
    }
    let tail = manager.task(key: sameKey ? "a" : "c", mode: .waitInCurrent(query: .key(middleKey))) {
      #expect(headFinished.value)
      tailStarted.value = true
    }

    middle.cancel()
    await expectCancellation(from: middle)
    #expect(middle.isCancelled)
    #expect(!head.isCancelled)
    #expect(!tail.isCancelled)
    let overtookHead = await waitUntil(timeoutMilliseconds: 100) { tailStarted.value }
    #expect(!overtookHead)
    await gate.open()
    try await head.value
    try await tail.value
    #expect(tailStarted.value)
  }

  @Test func cancellingWaitingHandleDoesNotCancelPredecessorOrBlockNextSubmission() async throws {
    let manager = TaskManager()
    let gate = NonCooperativeGate()
    let first = manager.task(key: "a", mode: .waitInCurrent) { await gate.wait() }
    let second = manager.task(key: "b", mode: .waitInCurrent(query: .key("a"))) {
      Issue.record("Cancelled waiting operation ran")
    }
    second.cancel()
    let done = UnfairLockAtomic(false)
    let observer = Task {
      await expectCancellation(from: second)
      done.value = true
    }
    #expect(await waitUntil { done.value })
    #expect(!first.isCancelled)
    #expect(!manager.isRunning(for: "b"))
    let next = manager.task(key: "b", mode: .dropIfBusy) { 42 }
    await gate.open()
    await observer.value
    try await first.value
    #expect(try await next.value == 42)
  }

  @Test func cancelledRunningPredecessorFinishesCleanupBeforeSuccessorStarts() async throws {
    let manager = TaskManager()
    let started = NonCooperativeGate()
    let release = NonCooperativeGate()
    let finished = UnfairLockAtomic(false)
    let secondStarted = UnfairLockAtomic(false)
    let first = manager.task(key: "a", mode: .waitInCurrent) {
      await started.open()
      await release.wait()
      finished.value = true
    }
    await started.wait()
    let second = manager.task(key: "b", mode: .waitInCurrent(query: .key("a"))) {
      #expect(finished.value)
      secondStarted.value = true
    }
    manager.cancel(query: .key("a"))
    #expect(!manager.exists(query: .key("a")))
    #expect(!secondStarted.value)
    await release.open()
    await expectCancellation(from: first)
    try await second.value
    #expect(secondStarted.value)
  }

  @Test func cancellationHandlersCanQueryManager() async {
    let manager = TaskManager()
    let started = NonCooperativeGate()
    let task = manager.task(key: "reentrant", mode: .waitInCurrent) {
      try await withTaskCancellationHandler {
        await started.open()
        try await Task.sleep(for: .seconds(10))
      } onCancel: {
        #expect(!manager.exists(query: .key("reentrant")))
      }
    }
    await started.wait()
    manager.cancelAll()
    await expectCancellation(from: task)
  }

  @Test func replacementWaitsForCancellationNotificationAndSurvivesReentry() async throws {
    let manager = TaskManager()
    let started = NonCooperativeGate()
    let handlerReturned = UnfairLockAtomic(false)
    let initial = manager.task(key: "a", mode: .waitInCurrent) {
      try await withTaskCancellationHandler {
        await started.open()
        try await Task.sleep(for: .seconds(10))
      } onCancel: {
        // The replacement has been registered but must not enter before this notification.
        #expect(manager.count(query: .key("a")) == 1)
        manager.task(key: "a", mode: .waitInCurrent) { #expect(handlerReturned.value) }
        handlerReturned.value = true
      }
    }
    await started.wait()
    let replacement = manager.task(key: "a", mode: .dropCurrent) { handlerReturned.value }
    await expectCancellation(from: initial)
    #expect(try await replacement.value)
    await manager.waitForAll()
  }

  @Test func removingLatestPreservesSameKeyOrdering() async throws {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let events = UnfairLockAtomic<[Int]>([])
    let first = manager.task(key: "same", mode: .waitInCurrent) {
      await release.wait()
      events.modify { $0.append(1) }
    }
    let removed = manager.task(key: "same", mode: .waitInCurrent) {
      Issue.record("Unexpected invocation")
    }
    removed.cancel()
    await expectCancellation(from: removed)
    let last = manager.task(key: "same", mode: .waitInCurrent) {
      events.modify { $0.append(2) }
    }
    await release.open()
    try await first.value
    try await last.value
    #expect(events.value == [1, 2])
  }

  @Test func concurrentSubmissionsMakeOneAtomicDecision() async {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let invocations = UnfairLockAtomic(0)
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<64 {
        group.addTask {
          manager.task(key: .distinct(), mode: .dropIfBusy(query: .all)) {
            await release.wait()
            invocations.modify { $0 += 1 }
          }
        }
      }
    }
    #expect(manager.count(query: .all) == 1)
    await release.open()
    await manager.waitForAll()
    #expect(invocations.value == 1)
  }
}
