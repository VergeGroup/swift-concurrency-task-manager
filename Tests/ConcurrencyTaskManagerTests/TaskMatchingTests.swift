import ConcurrencyTaskManager
import Testing

private struct Upload: Hashable, Sendable {
  let userID: Int
  let albumID: Int
}

private extension TaskSubmissionQuery where Self == MatchingTaskQuery<Upload> {
  static func uploads(userID: Int) -> Self {
    .matching(Upload.self) { $0.userID == userID }
  }
}

@Suite struct TaskMatchingTests {
  @Test @MainActor func matchingSelectsEachRegistrationOnceAcrossCombinedKeys() async throws {
    let manager = TaskManager()
    let first = TaskKey(Upload(userID: 1, albumID: 10))
    let second = TaskKey(Upload(userID: 1, albumID: 20))
    let combined = first.combined(second).combined("photos")
    let single = manager.task(key: first, mode: .concurrent) {}
    let pair = manager.task(key: combined, mode: .concurrent) {}
    let other = manager.task(key: TaskKey(Upload(userID: 2, albumID: 20)), mode: .concurrent) { 42 }

    #expect(manager.count(query: .key(first)) == 1)
    #expect(manager.count(query: .matching(Upload.self) { $0.userID == 1 }) == 2)
    #expect(manager.count(query: .matching(Upload.self) { $0.albumID == 20 }) == 2)
    #expect(manager.count(query: .uploads(userID: 1)) == 2)
    #expect(!manager.exists(query: .matching(Upload.self) { $0.userID == 2 && $0.albumID == 10 }))

    manager.cancel(query: .matching(Upload.self) { $0.userID == 1 })
    #expect(!manager.exists(query: .uploads(userID: 1)))
    await expectCancellation(from: single)
    await expectCancellation(from: pair)
    #expect(try await other.value == 42)
  }

  @Test func matchingWorksInModesAndUserDefinedShorthand() async throws {
    let manager = TaskManager()
    let gate = NonCooperativeGate()
    let upload = manager.task(key: TaskKey(Upload(userID: 1, albumID: 10)), mode: .concurrent) {
      await gate.wait()
    }
    let skipped = manager.task(key: "refresh", mode: .discardIfBusy(query: .uploads(userID: 1))) {
      Issue.record("Refresh ran during upload")
    }
    let export = manager.task(
      key: "export", mode: .waitForExisting(query: .matching(Upload.self) { $0.albumID == 10 })
    ) {
      !manager.exists(query: .uploads(userID: 1))
    }
    #expect(skipped.isCancelled)
    await gate.open()
    try await upload.value
    await expectCancellation(from: skipped)
    #expect(try await export.value)
  }

  @Test @MainActor func customModesSeeTheRemainingMatchesAfterCancellation() async throws {
    struct ReplaceAlbum: TaskMode {
      func submit(_ context: inout TaskSubmissionContext) {
        #expect(context.count(query: .matching(Upload.self) { $0.userID == 1 }) == 2)
        context.cancel(query: .matching(Upload.self) { $0.albumID == 10 })
        let busy = context.exists(query: .matching(Upload.self) { $0.albumID == 10 })
        #expect(!busy)
        context.waitFor(query: .matching(Upload.self) { $0.userID == 1 })
        context.enqueue()
      }
    }

    let manager = TaskManager()
    let first = manager.task(key: TaskKey(Upload(userID: 1, albumID: 10)), mode: .concurrent) {
      Issue.record("Cancelled upload ran")
    }
    let second = manager.task(key: TaskKey(Upload(userID: 1, albumID: 20)), mode: .concurrent) {
      Issue.record("Replaced upload ran")
    }
    let export = manager.task(key: "export", mode: ReplaceAlbum()) { 1 }
    #expect(first.isCancelled)
    #expect(!second.isCancelled)
    let replacement = manager.taskDetached(
      key: "retry", mode: .cancelExisting(query: .matching(Upload.self) { $0.albumID == 20 })
    ) { 2 }
    #expect(second.isCancelled)
    await expectCancellation(from: first)
    await expectCancellation(from: second)
    #expect(try await export.value == 1)
    #expect(try await replacement.value == 2)
  }

  @Test
  @available(*, deprecated)
  func existingMetadataQueriesStillMatch() {
    struct LegacyQuery: TaskQuery {
      func matches(_ task: TaskMetadata) -> Bool { task.key == "upload" }
    }
    #expect(LegacyQuery().matches("upload"))
  }

  @Test func matchingCastsOnlyStoredValuesAndStopsAtFirstMatch() {
    enum Marker: TaskKeyType {}
    let key = TaskKey(Marker.self)
      .combined("photos")
      .combined(TaskKey(1))
      .combined(TaskKey(2))
      .combined(TaskKey(Int64(3)))
      .combined(TaskKey(true))

    func matches(_ query: any TaskQuery) -> Bool { query.matches(key) }
    #expect(matches(.matching(String.self) { $0 == "photos" }))
    #expect(matches(.matching(Int64.self) { $0 == 3 }))
    #expect(matches(.matching(Bool.self) { $0 }))
    #expect(!matches(.matching(ObjectIdentifier.self) { _ in true }))
    #expect(!matches(.matching(Upload.self) { _ in
      Issue.record("Called the predicate for an unrelated value")
      return true
    }))

    let visits = UnfairLockAtomic(0)
    #expect(matches(.matching(Int.self) { _ in
      visits.modify { $0 += 1 }
      return true
    }))
    #expect(visits.value == 1)
  }
}
