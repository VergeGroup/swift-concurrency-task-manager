import Foundation
import TaskGraph
@testable import TaskGraphBoard
import Testing

/// Exercises the edits sent by the canvas and the inspector.
@Suite struct BoardTests {
  @Test func buildFromEmptyAndConsumeAJoin() throws {
    var board = Board(plan: .init())
    #expect(board.selectedNode == nil)
    try board.apply(.add("  \n"))
    #expect(board.plan.isEmpty)
    try board.apply(.add(" Publish "))
    let publish = try #require(board.selection)
    try board.apply(.add("Audio"))
    let audio = try #require(board.selection)
    try board.apply(.add("Artwork"))
    let artwork = try #require(board.selection)
    try board.apply(.setDependency(audio, for: publish, required: true))
    try board.apply(.setDependency(artwork, for: publish, required: true))
    #expect(board.selectedNode?.work == "Publish")
    #expect(board.remaining.readyIDs == [audio, artwork])
    #expect(throws: TaskGraphError.unresolvedDependencies(publish)) {
      try board.apply(.finish(publish))
    }
    try board.apply(.finish(audio))
    #expect(board.remaining[publish]?.dependencies == [artwork])
    try board.apply(.finish(artwork))
    #expect(board.remaining.readyIDs == [publish])
    try board.apply(.finish(publish))
    #expect(board.remaining.isEmpty)
    #expect(board.plan.count == 3)
    try board.apply(.resetProgress)
    #expect(board.remaining == board.plan)
  }

  @Test func removingAnEdgeAndDeletingAnIntermediateTask() throws {
    var board = Board(plan: .init())
    try board.apply(.add("A"))
    let a = try #require(board.selection)
    try board.apply(.add("B"))
    let b = try #require(board.selection)
    try board.apply(.add("C"))
    let c = try #require(board.selection)
    try board.apply(.setDependency(a, for: b, required: true))
    try board.apply(.setDependency(b, for: c, required: true))
    let original = board
    #expect(throws: TaskGraphError.cyclicDependency(a)) {
      try board.apply(.setDependency(c, for: a, required: true))
    }
    #expect(board == original)
    try board.apply(.delete(b))
    #expect(board.plan[c]?.dependencies == [a])
    #expect(board.remaining.readyIDs == [a])
    try board.apply(.setDependency(a, for: c, required: false))
    #expect(board.remaining.readyIDs == [a, c])
    try board.apply(.delete(c))
    #expect(board.selectedNode?.id == a)
    try board.apply(.delete(a))
    #expect(board.selectedNode == nil)
    #expect(board.plan.isEmpty)
    #expect(board.remaining.isEmpty)
  }

  @Test func editingACompletedBranchReopensOnlyBlockedWork() throws {
    var board = Board(plan: .init())
    try board.apply(.add("First"))
    let first = try #require(board.selection)
    try board.apply(.add("Last"))
    let last = try #require(board.selection)
    try board.apply(.setDependency(first, for: last, required: true))
    try board.apply(.add("Elsewhere"))
    let elsewhere = try #require(board.selection)
    for id in [first, last, elsewhere] { try board.apply(.finish(id)) }

    try board.apply(.add("New prerequisite"))
    let added = try #require(board.selection)
    try board.apply(.setDependency(elsewhere, for: added, required: true))
    #expect(board.remaining.readyIDs == [added])
    try board.apply(.setDependency(added, for: first, required: true))
    #expect(board.remaining[elsewhere] == nil)
    #expect(board.remaining[first]?.dependencies == [added])
    #expect(board.remaining[last]?.dependencies == [first])
    try board.apply(.rename(first, "Renamed"))
    #expect(board.plan[first]?.work == "Renamed")
    #expect(board.remaining[first]?.work == "Renamed")

    let data = try JSONEncoder().encode(board)
    var restored = try JSONDecoder().decode(Board.self, from: data)
    #expect(restored == board)
    for id in [added, first, last] { try restored.apply(.finish(id)) }
    #expect(restored.remaining.isEmpty)
  }

  @Test func snapshotsFromTheOriginalExampleStillOpen() throws {
    var example = Board.podcast
    let ready = try #require(example.remaining.readyIDs.first)
    try example.apply(.finish(ready))
    // Older snapshots have just the full plan and its working copy.
    let data = try JSONEncoder().encode(["plan": example.plan, "remaining": example.remaining])
    var board = try JSONDecoder().decode(Board.self, from: data)
    #expect(board.plan.count == 9)
    #expect(board.selectedNode != nil)
    #expect(board.remaining[ready] == nil)
    while let id = board.remaining.readyIDs.first { try board.apply(.finish(id)) }
    #expect(board.remaining.isEmpty)
  }

  @Test func aWideAndDeepPlanScrollsWithoutOverlappingCards() throws {
    let size = CGSize(width: 400, height: 300)
    let plan = Board.Plan {
      Parallel {
        for index in 0..<20 { Step(key: .task, work: "Root \(index)") }
      }
      for index in 0..<10 { Step(key: .task, work: "Next \(index)") }
    }
    let layout = DependencyLayout(plan: plan, viewport: size)
    #expect(layout.size.width > size.width)
    #expect(layout.size.height > size.height)
    #expect(layout.centers.count == plan.count)
    let cards = layout.centers.values.map { center in
      CGRect(
        x: center.x - layout.card.width / 2, y: center.y - layout.card.height / 2,
        width: layout.card.width, height: layout.card.height
      )
    }
    for (index, card) in cards.enumerated() {
      #expect(CGRect(origin: .zero, size: layout.size).contains(card))
      #expect(cards.prefix(index).allSatisfy { !$0.intersects(card) })
    }
  }
}
