import Foundation
import TaskGraph
import Testing

/// Checks the invariants used by both a manual board and a scheduler.
@Suite struct TaskGraphInvariantTests {
  typealias Graph = TaskGraph<String, Int>

  @Test func anEmptyDeclarationHasNothingToRun() throws {
    let graph = Graph {
      Parallel {}
      Serial {}
      Graph()
    }
    #expect(graph.isEmpty)
    #expect(graph.nodes.isEmpty)
    #expect(graph.readyIDs.isEmpty)
    let data = try JSONEncoder().encode(graph)
    #expect(try JSONDecoder().decode(Graph.self, from: data).isEmpty)
  }

  @Test func snapshotsRejectDanglingForwardAndDuplicateIDs() throws {
    let graph = Graph {
      Step(key: "shared", work: 1)
      Step(key: "shared", work: 2)
    }
    let nodes = graph.nodes
    try #require(nodes.count == 2)
    for invalid in [[nodes[1]], [nodes[1], nodes[0]], [nodes[0], nodes[0]]] {
      let data = try JSONEncoder().encode(invalid)
      #expect(throws: DecodingError.self) {
        try JSONDecoder().decode(Graph.self, from: data)
      }
    }
  }

  @Test func aLongChainRestoresInOrderAcrossCompaction() throws {
    var graph = Graph {
      for i in 0..<4096 {
        Step(key: "same", work: i)
      }
    }
    let original = graph.nodes
    for (i, node) in original.enumerated() {
      if i == 2049 {
        let snapshot = try PropertyListEncoder().encode(graph)
        let restored = try PropertyListDecoder().decode(Graph.self, from: snapshot)
        #expect(restored == graph)
        #expect(restored.nodes.map(\.work) == Array(i..<4096))
        graph = restored
      }
      try #require(graph.readyIDs == [node.id])
      try graph.finish(node.id)
    }
    #expect(graph.isEmpty)
  }

  private func forEachFourNodeDAG(
    _ check: (Graph, [TaskNodeID], [Set<TaskNodeID>]) throws -> Void
  ) throws {
    // There are six possible forward edges between four ordered nodes.
    // Model reachability independently of the graph's reverse-edge index.
    for mask in 0..<(1 << 6) {
      var graph = Graph()
      var ancestors: [Set<TaskNodeID>] = []
      var ids: [TaskNodeID] = []
      var edge = 0
      for destination in 0..<4 {
        var direct: Set<TaskNodeID> = []
        var reachable: Set<TaskNodeID> = []
        for source in 0..<destination {
          if mask & (1 << edge) != 0 {
            direct.insert(ids[source])
            reachable.insert(ids[source])
            reachable.formUnion(ancestors[source])
          }
          edge += 1
        }
        ids.append(try graph.insert(key: "work", work: destination, dependsOn: direct))
        ancestors.append(reachable)
      }

      try check(graph, ids, ancestors)
    }
  }

  @Test func allFourNodeDAGsSupportEveryReplacementOrRejectACycle() throws {
    try forEachFourNodeDAG { graph, ids, ancestors in
      for id in ids {
        // Include the target in the candidate sets to exercise self-links.
        for mask in 0..<(1 << ids.count) {
          let sources = ids.indices.filter { mask & (1 << $0) != 0 }
          let dependencies = Set(sources.map { ids[$0] })
          var copy = graph
          if sources.contains(where: { ids[$0] == id || ancestors[$0].contains(id) }) {
            try #require(throws: TaskGraphError.cyclicDependency(id)) {
              try copy.setDependencies(dependencies, for: id)
            }
            try #require(copy == graph)
            continue
          }

          try copy.setDependencies(dependencies, for: id)
          for node in copy.nodes {
            let expected = node.id == id ? dependencies : graph[node.id]?.dependencies
            try #require(node.dependencies == expected)
            try #require(copy.readyIDs.contains(node.id))
            try copy.finish(node.id)
          }
          try #require(copy.isEmpty)
        }
      }
    }
  }

  @Test func allFourNodeDAGsPreserveOrderingWhenAStepIsSkipped() throws {
    try forEachFourNodeDAG { graph, ids, ancestors in
      for skipped in ids {
        var copy = graph
        try copy.cancel(skipped)
        var resolved: Set<TaskNodeID> = [skipped]
        while !copy.isEmpty {
          let expected = Set(ids.indices.compactMap { i in
            !resolved.contains(ids[i]) && ancestors[i].isSubset(of: resolved) ? ids[i] : nil
          })
          try #require(copy.readyIDs == expected)
          let next = try #require(ids.last { expected.contains($0) })
          try copy.finish(next)
          resolved.insert(next)
        }
      }
    }
  }
}
