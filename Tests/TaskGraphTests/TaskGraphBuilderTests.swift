import TaskGraph
import Testing

@Suite struct TaskGraphBuilderTests {
  @Test func joinWaitsForTheLeafOfEachBranch() throws {
    let plan = TaskGraph {
      Step(key: "setup", work: "Prepare")
      Parallel {
        Serial {
          Step(key: "audio", work: "Mix")
          Step(key: "audio", work: "Upload audio")
        }
        Step(key: "image", work: "Upload artwork")
      }
      Step(key: "episode", work: "Publish")
    }
    let nodes = plan.nodes
    try #require(nodes.count == 5)
    #expect(nodes.map(\.work) == ["Prepare", "Mix", "Upload audio", "Upload artwork", "Publish"])
    #expect(nodes[1].dependencies == [nodes[0].id])
    #expect(nodes[2].dependencies == [nodes[1].id])
    #expect(nodes[3].dependencies == [nodes[0].id])
    #expect(nodes[4].dependencies == [nodes[2].id, nodes[3].id])

    #expect(plan.layers.map { $0.map(\.work) } == [
      ["Prepare"], ["Mix", "Upload artwork"], ["Upload audio"], ["Publish"],
    ])

    var remaining = plan
    try remaining.finish(nodes[0].id)
    #expect(remaining.readyIDs == [nodes[1].id, nodes[3].id])
    try remaining.finish(nodes[1].id)
    #expect(remaining.layers.map { $0.map(\.work) } == [
      ["Upload audio", "Upload artwork"], ["Publish"],
    ])
    try remaining.finish(nodes[3].id)
    #expect(remaining.readyIDs == [nodes[2].id])
    try remaining.finish(nodes[2].id)
    #expect(remaining.readyIDs == [nodes[4].id])
  }

  @Test(arguments: [0, 1, 4])
  func loopsAndConditionsDoNotCreatePhantomNodes(_ count: Int) throws {
    let graph = TaskGraph<String, Int> {
      Step(key: "begin", work: -1)
      Parallel {
        for number in 0..<count {
          Step(key: "item", work: number)
        }
        Serial {
          if count > 1 {
            Step(key: "extra", work: 99)
          }
        }
      }
      if count == 0 {
        Step(key: "end", work: 20)
      } else {
        Step(key: "end", work: 30)
      }
    }
    let nodes = graph.nodes
    let first = try #require(nodes.first)
    let last = try #require(nodes.last)
    let items = nodes.dropFirst().dropLast()
    #expect(items.count == count + (count > 1 ? 1 : 0))
    #expect(items.allSatisfy { $0.dependencies == [first.id] })
    #expect(last.dependencies == (items.isEmpty ? [first.id] : Set(items.map(\.id))))
    #expect(last.work == (count == 0 ? 20 : 30))
  }

  @Test func reusablePlansConnectAllRootsAndLeavesWithFreshIDs() throws {
    let fragment = TaskGraph {
      Parallel {
        Step(key: "a", work: 1)
        Step(key: "b", work: 2)
      }
      Step(key: "c", work: 3)
    }
    let graph = TaskGraph {
      fragment
      Parallel {
        fragment
        fragment
      }
      Step(key: "d", work: 4)
    }
    let nodes = graph.nodes
    try #require(nodes.count == 10)
    #expect(Set(nodes.map(\.id)).count == 10)
    #expect(Set(nodes.map(\.id)).isDisjoint(with: fragment.nodes.map(\.id)))
    #expect(graph.readyIDs == [nodes[0].id, nodes[1].id])
    for index in [3, 4, 6, 7] {
      #expect(nodes[index].dependencies == [nodes[2].id])
    }
    #expect(nodes[5].dependencies == [nodes[3].id, nodes[4].id])
    #expect(nodes[8].dependencies == [nodes[6].id, nodes[7].id])
    #expect(nodes[9].dependencies == [nodes[5].id, nodes[8].id])
  }
}
