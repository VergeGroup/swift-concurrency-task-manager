import ConcurrencyTaskManager
import Testing

private struct OtherUploads: TaskQuery {
  let except: TaskKey

  func matches(_ task: TaskMetadata) -> Bool {
    task.label == "upload" && task.key != except
  }
}

private struct ReplaceOtherUploads: TaskMode {
  func submit(_ context: inout TaskSubmissionContext) {
    let query = OtherUploads(except: context.key)
    #expect(context.count(query: query) == 2)
    context.cancel(query: query)
    let stillMatches = context.exists(query: query)
    #expect(!stillMatches)
    #expect(context.count(query: .all) == 2)
    #expect(context.taskCount == 1)
    context.cancel(query: .label("upload"))
    let busy = context.isBusy
    #expect(!busy)
    #expect(context.count(query: .all) == 1)
    context.enqueue()
  }
}

@Suite struct TaskQueryTests {

  @Test func sharedKeySelectsEveryRegistrationWhileHandleCancelsOnlyOne() async {
    let manager = TaskManager()
    manager.isRunning = false
    let saves = (0..<3).map { _ in
      manager.task(key: "document", mode: .waitInCurrent) {}
    }
    #expect(manager.count(query: .key("document")) == 3)

    saves[1].cancel()
    await expectCancellation(from: saves[1])
    #expect(manager.count(query: .key("document")) == 2)
    #expect(!saves[0].isCancelled)
    #expect(!saves[2].isCancelled)

    manager.cancel(key: "document")
    #expect(!manager.exists(query: .key("document")))
    await expectCancellation(from: saves[0])
    await expectCancellation(from: saves[2])
  }

  @Test func customQuerySeesEarlierCancellationsInTheSameSubmission() async throws {
    let manager = TaskManager()
    manager.isRunning = false
    let uploads = ["a", "b", "c"].map { key in
      manager.task(label: "upload", key: TaskKey(key), mode: .waitInCurrent) {
        Issue.record("Replaced upload ran")
      }
    }
    let save = manager.task(label: "save", key: "a", mode: .waitInCurrent) { 1 }
    let replacement = manager.task(key: "b", mode: ReplaceOtherUploads()) { 2 }

    #expect(manager.count(query: .all) == 2)
    #expect(manager.count(query: .key("a")) == 1)
    #expect(!manager.exists(query: .label("upload")))
    #expect(!manager.isRunning(for: "c"))
    manager.isRunning = true
    for task in uploads { await expectCancellation(from: task) }
    #expect(try await save.value == 1)
    #expect(try await replacement.value == 2)
    await manager.waitForAll()
    #expect(!manager.exists(query: .all))
  }

  @Test func queryModesSelectAcrossKeysWhilePaused() async throws {
    let manager = TaskManager()
    manager.isRunning = false
    let upload = manager.task(label: "upload", key: "a", mode: .waitInCurrent) { 1 }
    let keep = manager.task(label: "keep", key: "a", mode: .waitInCurrent) { 2 }
    let rejected = manager.taskDetached(key: "b", mode: .dropIfBusy(query: .label("upload"))) {
      Issue.record("Should have rejected this submission")
    }
    #expect(rejected.isCancelled)
    let replacement = manager.task(label: "upload", key: "b", mode: .dropCurrent(query: .label("upload"))) { 3 }
    #expect(upload.isCancelled)
    #expect(!keep.isCancelled)
    #expect(manager.count(query: .label("upload")) == 1)
    manager.isRunning = true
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

    manager.task(label: "upload", key: "a", mode: .waitInCurrent) {
      await firstGate.wait()
      completed.modify { $0 += 1 }
      throw CancellationError()
    }
    manager.task(label: "upload", key: "b", mode: .waitInCurrent) {
      await secondGate.wait()
      completed.modify { $0 += 1 }
    }
    manager.task(label: "unrelated", key: "c", mode: .waitInCurrent) { await laterGate.wait() }
    let export = manager.task(label: "upload", key: "export", mode: .waitInCurrent(query: .label("upload"))) {
      observed.value = completed.value
    }
    manager.task(label: "upload", key: "d", mode: .waitInCurrent) { await laterGate.wait() }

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
    let head = manager.task(label: "head", key: "a", mode: .waitInCurrent) {
      await headStarted.open()
      await gate.wait()
      headFinished.value = true
    }
    await headStarted.wait()

    let middleKey: TaskKey = sameKey ? "a" : "b"
    let middle = manager.task(label: "middle", key: middleKey, mode: .waitInCurrent(query: .key("a"))) {
      Issue.record("Cancelled middle operation ran")
    }
    let tail = manager.task(key: sameKey ? "a" : "c", mode: .waitInCurrent(query: .key(middleKey))) {
      #expect(headFinished.value)
      tailStarted.value = true
    }

    manager.cancel(query: .label("middle"))
    #expect(middle.isCancelled)
    #expect(!head.isCancelled)
    #expect(!tail.isCancelled)
    let overtookHead = await waitUntil(timeoutMilliseconds: 100) { tailStarted.value }
    #expect(!overtookHead)
    await gate.open()
    try await head.value
    await expectCancellation(from: middle)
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

  @Test func pauseDuringDependencyWaitIsRespected() async throws {
    let manager = TaskManager()
    let release = NonCooperativeGate()
    let firstStarted = NonCooperativeGate()
    let first = manager.task(key: "a", mode: .waitInCurrent) {
      await firstStarted.open()
      await release.wait()
    }
    await firstStarted.wait()
    let started = UnfairLockAtomic(false)
    let second = manager.task(key: "b", mode: .waitInCurrent(query: .key("a"))) {
      started.value = true
    }
    manager.isRunning = false
    await release.open()
    try await first.value
    let ranWhilePaused = await waitUntil(timeoutMilliseconds: 100) { started.value }
    #expect(!ranWhilePaused)
    manager.isRunning = true
    try await second.value
    #expect(started.value)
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

  @Test func removingLatestWhilePausedPreservesSameKeyOrdering() async throws {
    let manager = TaskManager()
    manager.isRunning = false
    let events = UnfairLockAtomic<[Int]>([])
    let first = manager.task(key: "same", mode: .waitInCurrent) {
      events.modify { $0.append(1) }
    }
    let removed = manager.task(label: "obsolete", key: "same", mode: .waitInCurrent) {
      Issue.record("Unexpected invocation")
    }
    manager.cancel(query: .label("obsolete"))
    let last = manager.task(key: "same", mode: .waitInCurrent) {
      events.modify { $0.append(2) }
    }
    manager.isRunning = true
    try await first.value
    await expectCancellation(from: removed)
    try await last.value
    #expect(events.value == [1, 2])
  }

  @Test func concurrentSubmissionsMakeOneAtomicDecision() async {
    let manager = TaskManager()
    manager.isRunning = false
    let invocations = UnfairLockAtomic(0)
    await withTaskGroup(of: Void.self) { group in
      for _ in 0..<64 {
        group.addTask {
          manager.task(label: "upload", key: .distinct(), mode: .dropIfBusy(query: .label("upload"))) {
            invocations.modify { $0 += 1 }
          }
        }
      }
    }
    #expect(manager.count(query: .all) == 1)
    manager.isRunning = true
    await manager.waitForAll()
    #expect(invocations.value == 1)
  }
}
