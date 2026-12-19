import Foundation
import TaskGraph
import Testing

/// Exercises dependency edits through the same public API as the board.
@Suite struct TaskGraphEditingTests {
  typealias Graph = TaskGraph<String, String>

  @Test func laterPrerequisitesPreserveIDsAndTopologicalOrder() throws {
    var graph = Graph()
    let a = try graph.insert(key: "work", work: "A", dependsOn: [])
    let b = try graph.insert(key: "work", work: "B", dependsOn: [a])
    let c = try graph.insert(key: "work", work: "C", dependsOn: [])
    let d = try graph.insert(key: "work", work: "D", dependsOn: [c])
    let e = try graph.insert(key: "work", work: "E", dependsOn: [b, d])

    try graph.setDependencies([d], for: a)
    #expect(graph.nodes.map(\.id) == [c, d, a, b, e])
    #expect(graph.layers.map { $0.map(\.work) } == [["C"], ["D"], ["A"], ["B"], ["E"]])
    #expect(graph.descendants(of: d) == [a, b, e])
    #expect(graph.readyIDs == [c])

    let data = try JSONEncoder().encode(graph)
    let restored = try JSONDecoder().decode(Graph.self, from: data)
    #expect(restored == graph)
    var composed = Graph {
      restored
      Step(key: "work", work: "F")
    }
    for task in ["C", "D", "A", "B", "E", "F"] {
      let ready = try #require(composed.nodes.first)
      #expect(ready.work == task)
      #expect(composed.readyIDs == [ready.id])
      try composed.finish(ready.id)
    }
    #expect(composed.isEmpty)
  }

  @Test func replacingAndClearingEdgesUpdatesBothIndexes() throws {
    var graph = Graph()
    let a = try graph.insert(key: "a", work: "A", dependsOn: [])
    let b = try graph.insert(key: "b", work: "B", dependsOn: [])
    let c = try graph.insert(key: "c", work: "C", dependsOn: [a])
    let d = try graph.insert(key: "d", work: "D", dependsOn: [c])

    try graph.setDependencies([b], for: c)
    #expect(graph.descendants(of: a).isEmpty)
    #expect(graph.descendants(of: b) == [c, d])
    try graph.cancel(c)
    #expect(graph[d]?.dependencies == [b])
    #expect(try graph.finish(a).isEmpty)
    #expect(graph.readyIDs == [b])
    try graph.setDependencies([], for: d)
    #expect(graph.readyIDs == [b, d])
    #expect(try graph.finish(b).isEmpty)
    #expect(try graph.finish(d).isEmpty)
    #expect(graph.isEmpty)
  }

  @Test func invalidReplacementsAreAtomic() throws {
    var graph = Graph()
    let a = try graph.insert(key: "a", work: "A", dependsOn: [])
    let b = try graph.insert(key: "b", work: "B", dependsOn: [a])
    let c = try graph.insert(key: "c", work: "C", dependsOn: [b])
    let d = try graph.insert(key: "d", work: "D", dependsOn: [c])
    let removed = try graph.insert(key: "e", work: "E", dependsOn: [])
    try graph.cancel(removed)
    let saved = graph

    #expect(throws: TaskGraphError.unknownNode(removed)) {
      try graph.setDependencies([], for: removed)
    }
    #expect(throws: TaskGraphError.unknownNode(removed)) {
      try graph.setDependencies([removed], for: b)
    }
    #expect(throws: TaskGraphError.cyclicDependency(b)) {
      try graph.setDependencies([b], for: b)
    }
    #expect(throws: TaskGraphError.cyclicDependency(b)) {
      try graph.setDependencies([d], for: b)
    }
    #expect(graph == saved)
    #expect(graph.readyIDs == [a])
    #expect(try graph.finish(a) == [b])
    #expect(try graph.finish(b) == [c])
    #expect(try graph.finish(c) == [d])
    #expect(try graph.finish(d).isEmpty)
  }
}
