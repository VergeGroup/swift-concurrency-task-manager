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
  @Test func customLimitCountsRunningAndWaitingWorkPerKey() async throws {
    let manager = TaskManager()
    let release = NonCooperativeGate()

    let first = manager.task(key: "a", mode: .limit(2)) {
      await release.wait()
      return 1
    }
    let second = manager.task(key: "a", mode: .limit(2)) { 2 }
    let rejected = manager.taskDetached(key: "a", mode: .limit(2)) {
      Issue.record("Rejected operation ran")
    }
    let independent = manager.task(key: "b", mode: .limit(2)) { 3 }

    #expect(rejected.isCancelled)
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
