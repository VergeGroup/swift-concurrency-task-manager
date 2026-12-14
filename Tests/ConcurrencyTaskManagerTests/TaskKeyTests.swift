import ConcurrencyTaskManager
import Testing

private func makeKey<Value: Hashable & Sendable>(_ value: Value) -> TaskKey {
  TaskKey(value)
}

@Suite struct TaskKeyTests {
  @Test func stringKeysHaveOneIdentityAcrossInitializers() {
    let literal: TaskKey = "refresh"
    let value: String = "refresh"
    let erased: any Hashable & Sendable = value
    let keys = [literal, TaskKey(value), makeKey(value), TaskKey(erased)]
    #expect(Set(keys).count == 1)
    let query: any TaskQuery = .matching(String.self) { $0 == "refresh" }
    #expect(keys.allSatisfy { query.matches($0) })
  }

  @Test @MainActor func stringKeysShareOneGroupAcrossSubmissionAndCancellation() async {
    let manager = TaskManager()
    let first = manager.task(key: "refresh", mode: .concurrent) {}
    let second = manager.task(key: makeKey("refresh"), mode: .discardIfBusy) {}
    #expect(second.isCancelled)
    #expect(manager.count(query: .key(makeKey("refresh"))) == 1)
    let erased: any Hashable & Sendable = "refresh"
    manager.cancel(key: TaskKey(erased))
    #expect(first.isCancelled)
    await expectCancellation(from: first)
    await expectCancellation(from: second)
  }

  @Test func valueKeysIncludeTheirTypeInEquality() {
    struct UserID: Hashable, Sendable { let id: Int }
    struct AlbumID: Hashable, Sendable { let id: Int }
    let keys: Set<TaskKey> = [
      TaskKey(1), TaskKey(Int64(1)), TaskKey(1.0), TaskKey(true), "1",
      TaskKey(UserID(id: 1)), TaskKey(AlbumID(id: 1)),
    ]
    #expect(keys.count == 7)
    #expect(TaskKey(1) == makeKey(1))
    #expect(TaskKey(Int64(1)) == makeKey(Int64(1)))
    #expect(TaskKey(true) == makeKey(true))
    #expect(TaskKey(UserID(id: 1)) == makeKey(UserID(id: 1)))
  }

  @Test func typeAndGeneratedKeysKeepTheirOwnIdentity() {
    enum Search: TaskKeyType {}
    enum Refresh: TaskKeyType {}
    #expect(TaskKey(Search.self) == TaskKey(Search.self))
    #expect(TaskKey(Search.self) != TaskKey(Refresh.self))
    #expect(TaskKey.distinct() != TaskKey.distinct())
    #expect(TaskKey.code("App/File.swift", 4, 2) == .code("App/File.swift", 4, 2))
    #expect(TaskKey.code("App/File.swift", 4, 2) != .code("App/File.swift", 4, 3))
    #expect(TaskKey.code("App/File.swift", 4, 2) != "App/File.swift:4:2")

    let anyValue: any TaskQuery = .matching(Any.self) { _ in true }
    let string: any TaskQuery = .matching(String.self) { _ in true }
    for key: TaskKey in [TaskKey(Search.self), .distinct(), .code()] {
      #expect(!anyValue.matches(key))
      #expect(!string.matches(key))
    }
  }
}
