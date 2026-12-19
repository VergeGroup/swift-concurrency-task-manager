/// One keyed item of work in a task graph declaration.
public struct Step<Key, Work> {
  fileprivate enum Content {
    case item(Key, Work)
    case serial([Step])
    case parallel([Step])
    case graph(TaskGraph<Key, Work>)
  }

  fileprivate let content: Content

  /// Declares work without invoking it.
  public init(key: Key, work: Work) {
    content = .item(key, work)
  }

  fileprivate init(_ content: Content) {
    self.content = content
  }
}

/// A set of branches that share their incoming dependencies.
///
/// The next serial step waits for the last node of every nonempty branch.
public struct Parallel<Key, Work> {
  fileprivate let steps: [Step<Key, Work>]

  public init(@TaskGraphBuilder<Key, Work> _ content: () -> [Step<Key, Work>]) {
    steps = content()
  }
}

/// A chain of steps, useful for declaring one branch inside a parallel group.
public struct Serial<Key, Work> {
  fileprivate let steps: [Step<Key, Work>]

  public init(@TaskGraphBuilder<Key, Work> _ content: () -> [Step<Key, Work>]) {
    steps = content()
  }
}

/// Builds a graph declaration from steps, groups and previously built graphs.
@resultBuilder
public enum TaskGraphBuilder<Key, Work> {
  public typealias Component = [Step<Key, Work>]

  public static func buildExpression(_ step: Step<Key, Work>) -> Component { [step] }

  public static func buildExpression(_ group: Serial<Key, Work>) -> Component {
    [Step(.serial(group.steps))]
  }

  public static func buildExpression(_ group: Parallel<Key, Work>) -> Component {
    [Step(.parallel(group.steps))]
  }

  public static func buildExpression(_ graph: TaskGraph<Key, Work>) -> Component {
    [Step(.graph(graph))]
  }

  public static func buildBlock(_ components: Component...) -> Component {
    components.flatMap { $0 }
  }

  public static func buildOptional(_ component: Component?) -> Component { component ?? [] }

  public static func buildEither(first component: Component) -> Component { component }

  public static func buildEither(second component: Component) -> Component { component }

  public static func buildArray(_ components: [Component]) -> Component {
    components.flatMap { $0 }
  }
}

extension TaskGraph {
  /// Builds a plan in declaration order. Parallel groups branch and rejoin.
  ///
  /// Empty groups have no effect. Each occurrence of a nested graph gets fresh
  /// node IDs so that the same plan can be used more than once.
  public init(@TaskGraphBuilder<Key, Work> _ content: () -> [Step<Key, Work>]) {
    self.init()
    _ = append(.serial(content()), after: [])
  }

  /// Returns only leaves created by this group. An empty branch must not
  /// introduce a shortcut around another branch in the same parallel group.
  private mutating func append(
    _ content: Step<Key, Work>.Content, after predecessors: Set<TaskNodeID>
  ) -> Set<TaskNodeID> {
    switch content {
    case .item(let key, let work):
      return [append(key: key, work: work, dependencies: predecessors)]

    case .serial(let steps):
      var leaves: Set<TaskNodeID> = []
      for step in steps {
        let next = append(step.content, after: leaves.isEmpty ? predecessors : leaves)
        if !next.isEmpty { leaves = next }
      }
      return leaves

    case .parallel(let steps):
      var leaves: Set<TaskNodeID> = []
      for step in steps {
        leaves.formUnion(append(step.content, after: predecessors))
      }
      return leaves

    case .graph(let graph):
      var ids: [TaskNodeID: TaskNodeID] = [:]
      var leaves: Set<TaskNodeID> = []
      for node in graph.nodes {
        // The graph invariant guarantees all predecessors appear earlier.
        let internalIDs = Set(node.dependencies.map { ids[$0]! })
        let id = append(
          key: node.key, work: node.work,
          dependencies: node.isReady ? predecessors : internalIDs
        )
        ids[node.id] = id
        leaves.subtract(internalIDs)
        leaves.insert(id)
      }
      return leaves
    }
  }
}
