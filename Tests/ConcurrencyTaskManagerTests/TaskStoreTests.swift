@testable import ConcurrencyTaskManager
import Testing

@Suite struct TaskStoreTests {
  @Test func queriesStopAtTheFirstMatchOrVisitEachRegistrationOnce() {
    struct CountingQuery: TaskQuery {
      let visits = UnfairLockAtomic(0)

      func matches(_ task: TaskMetadata) -> Bool {
        visits.modify { $0 += 1 }
        return true
      }
    }

    var store = TaskStore()
    for key: TaskKey in ["a", "a", "b"] {
      store.insert(TaskNode(key: key) { _ in }, dependencies: [:])
    }

    let query = CountingQuery()
    #expect(store.exists(query))
    #expect(query.visits.swap(0) == 1)
    #expect(store.count(query) == 3)
    #expect(query.visits.swap(0) == 3)
    #expect(store.matching(query).count == 3)
    #expect(query.visits.value == 3)
  }

  @Test func serialSubmissionsDependOnlyOnThePreviousRegistration() {
    var store = TaskStore()
    let key: TaskKey = "save"
    var previous = TaskNode(key: key) { _ in }
    store.insert(previous, dependencies: [:])

    // Keep every operation pending so an accidental full snapshot grows each time.
    for _ in 0..<256 {
      let submission = TaskSubmissionContext.resolve(key: key, mode: .waitForExisting, store: store)
      #expect(submission.dependencies.count == 1)
      #expect(submission.dependencies[previous.id] === previous.completion)
      let next = TaskNode(key: key) { _ in }
      store.insert(next, dependencies: submission.dependencies)
      previous = next
    }
  }

  @Test func joiningParallelWorkRestoresASingleDependency() {
    var store = TaskStore()
    let key: TaskKey = "upload"
    let first = TaskNode(key: key) { _ in }
    let second = TaskNode(key: key) { _ in }
    store.insert(first, dependencies: [:])
    store.insert(second, dependencies: [:])

    let join = TaskSubmissionContext.resolve(key: key, mode: .waitForExisting, store: store)
    #expect(Set(join.dependencies.keys) == [first.id, second.id])
    let joined = TaskNode(key: key) { _ in }
    store.insert(joined, dependencies: join.dependencies)

    let next = TaskSubmissionContext.resolve(key: key, mode: .waitForExisting, store: store)
    #expect(next.dependencies.count == 1)
    #expect(next.dependencies[joined.id] === joined.completion)
  }
}
