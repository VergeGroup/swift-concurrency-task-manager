import Foundation
import TaskGraph
import Testing

/// Exercises the public API as a client that has no task manager.
@Suite struct TaskGraphTests {
  typealias Graph = TaskGraph<String, String>

  @Test func aPlanIsIndependentOfItsConsumers() throws {
    var plan = Graph()
    let a = try plan.insert(key: "uploads", work: "A", dependsOn: [])
    let b = try plan.insert(key: "uploads", work: "B", dependsOn: [])
    let publish = try plan.insert(key: "publish", work: "Publish", dependsOn: [a, b])
    let notify = try plan.insert(key: "notify", work: "Notify", dependsOn: [publish])

    #expect(plan.nodes.map(\.id) == [a, b, publish, notify])
    #expect(plan.readyIDs == [a, b])
    #expect(plan[publish]?.dependencies == [a, b])
    #expect(plan[publish]?.isReady == false)

    var remaining = plan
    try remaining.update(b, work: "B at 75%")
    #expect(try remaining.finish(a).isEmpty)
    #expect(remaining[publish]?.dependencies == [b])
    #expect(remaining.readyIDs == [b])
    #expect(try remaining.finish(b) == [publish])
    #expect(try remaining.finish(publish) == [notify])
    try remaining.finish(notify)
    #expect(remaining.isEmpty)
    #expect(plan[b]?.work == "B")
    #expect(plan[publish]?.dependencies == [a, b])
    #expect(plan.count == 4)
  }

  @Test func rejectingInvalidEditsLeavesTheGraphIntact() throws {
    var graph = Graph()
    let a = try graph.insert(key: "a", work: "A", dependsOn: [])
    let b = try graph.insert(key: "b", work: "B", dependsOn: [a])
    #expect(throws: TaskGraphError.unresolvedDependencies(b)) { try graph.finish(b) }

    try graph.finish(a)
    #expect(throws: TaskGraphError.unknownNode(a)) {
      try graph.insert(key: "c", work: "C", dependsOn: [a, b])
    }
    #expect(throws: TaskGraphError.unknownNode(a)) { try graph.update(a, work: "stale") }
    #expect(throws: TaskGraphError.unknownNode(a)) { try graph.finish(a) }
    #expect(throws: TaskGraphError.unknownNode(a)) { try graph.cancel(a) }
    #expect(graph.readyIDs == [b])
    #expect(graph.nodes.map(\.work) == ["B"])
  }

  @Test func cancellationPreservesSharedPrerequisitesAcrossBranches() throws {
    var graph = Graph()
    let a = try graph.insert(key: "a", work: "A", dependsOn: [])
    let b = try graph.insert(key: "b", work: "B", dependsOn: [])
    let c = try graph.insert(key: "c", work: "C", dependsOn: [a, b])
    let d = try graph.insert(key: "d", work: "D", dependsOn: [c, a])
    let e = try graph.insert(key: "e", work: "E", dependsOn: [c])
    let f = try graph.insert(key: "f", work: "F", dependsOn: [d, e])

    #expect(try graph.cancel(c).isEmpty)
    #expect(graph[d]?.dependencies == [a, b])
    #expect(graph[e]?.dependencies == [a, b])
    try graph.cancel(d)
    #expect(graph[f]?.dependencies == [a, b, e])
    try graph.finish(a)
    #expect(try graph.cancel(b) == [e])
    #expect(graph.readyIDs == [e])
    #expect(try graph.finish(e) == [f])
    try graph.cancel(f)
    #expect(graph.isEmpty)
  }

  @Test func aManualBoardCanResumeFromSavedWork() throws {
    var graph = Graph()
    let a = try graph.insert(key: "items", work: "A", dependsOn: [])
    let b = try graph.insert(key: "items", work: "B", dependsOn: [])
    let c = try graph.insert(key: "summary", work: "C", dependsOn: [a, b])
    try graph.finish(a)
    try graph.update(b, work: "B at 75%")

    let data = try JSONEncoder().encode(graph)
    var restored = try JSONDecoder().decode(Graph.self, from: data)
    #expect(restored.nodes.map(\.id) == [b, c])
    #expect(restored.nodes.map(\.work) == ["B at 75%", "C"])
    #expect(restored[c]?.dependencies == [b])
    #expect(restored.readyIDs == [b])
    let d = try restored.insert(key: "other", work: "D", dependsOn: [b])
    #expect(try restored.finish(b) == [c, d])
    #expect(graph[c]?.dependencies == [b])
  }
}
