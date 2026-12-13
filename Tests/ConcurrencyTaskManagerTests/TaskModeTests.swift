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
  @Test func customLimitCountsPausedWorkPerKey() async throws {
    let manager = TaskManager()
    manager.isRunning = false

    let first = manager.task(key: "a", mode: .limit(2)) { 1 }
    let second = manager.task(key: "a", mode: .limit(2)) { 2 }
    let rejected = manager.taskDetached(key: "a", mode: .limit(2)) {
      Issue.record("Rejected operation ran")
    }
    let independent = manager.task(key: "b", mode: .limit(2)) { 3 }

    #expect(rejected.isCancelled)
    manager.isRunning = true
    await #expect(throws: CancellationError.self) { try await rejected.value }
    #expect(try await first.value == 1)
    #expect(try await second.value == 2)
    #expect(try await independent.value == 3)
    await manager.waitForAll()
  }

  @Test(arguments: [true, false])
  func storedMode(replace: Bool) async throws {
    let manager = TaskManager()
    manager.isRunning = false
    let mode: any TaskMode = replace ? .dropCurrent : .waitInCurrent
    let first = manager.task(key: "a", mode: .waitInCurrent) { 1 }
    let second = manager.task(key: "a", mode: mode) { 2 }

    #expect(first.isCancelled == replace)
    manager.isRunning = true
    #expect(try await second.value == 2)
  }
}
