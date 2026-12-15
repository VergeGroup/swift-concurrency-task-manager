@testable import ConcurrencyTaskManager
import Testing

struct TaskNodeWaitTests {

  @available(macOS 15, iOS 18, tvOS 18, watchOS 11, *)
  @Test(arguments: [true, false])
  func cancellingOneDependencyWaitLeavesOtherWaitersIntact(cancelBeforeWait: Bool) async {
    let signal = TaskCompletion()
    let executor = WaiterExecutor()
    let cancelled = UnfairLockAtomic(false)
    let completed = UnfairLockAtomic(false)
    let first = Task(executorPreference: executor) {
      if cancelBeforeWait {
        withUnsafeCurrentTask { $0?.cancel() }
      }
      do {
        try await TaskCompletion.waitForDependencies([signal])
        Issue.record("Cancelled wait returned successfully")
      } catch is CancellationError {
        cancelled.value = true
      } catch {
        Issue.record("Unexpected wait error: \(error)")
      }
    }
    let second = Task(executorPreference: executor) {
      try await TaskCompletion.waitForDependencies([signal])
      completed.value = true
    }
    await executor.flushSubmittedJobs()
    first.cancel()
    #expect(await waitUntil { cancelled.value })
    #expect(!completed.value)
    signal.finish()
    await first.value
    _ = await second.result
    #expect(completed.value)
  }

  @Test func waitCompletesAfterOperationReturns() async {
    let operationFinished = UnfairLockAtomic(false)
    let node = TaskNode { node in
      do {
        try await node.performOperation({
          operationFinished.value = true
        }, isolation: nil)
      } catch {
        Issue.record("Expected the operation to succeed, received \(error)")
      }
    }

    node.activate()
    await node.waitForCompletion()
    #expect(operationFinished.value)
  }

  @Test func waitCompletesAfterInvalidationBeforeActivation() async {
    let node = TaskNode { _ in
      Issue.record("An invalidated queued node must not run")
    }

    #expect(node.invalidate())
    node.activate()
    await node.waitForCompletion()
  }

  @Test func rejectedOperationReleasesNodeLock() async {
    let node = TaskNode { _ in Issue.record("Invalidated node ran") }
    #expect(node.invalidate())
    await #expect(throws: CancellationError.self) {
      try await node.performOperation({
        Issue.record("Invalidated operation ran")
      }, isolation: nil)
    }
    // Both calls reacquire the same lock that the throwing check just used.
    #expect(node.isInvalidated)
    #expect(!node.invalidate())
  }
}
