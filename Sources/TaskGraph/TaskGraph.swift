import Foundation

/// The stable identity of one occurrence of work in a graph.
///
/// Two nodes can have the same key and work while retaining distinct identities.
public struct TaskNodeID: Hashable, Codable, Sendable {
  public let rawValue: UUID

  fileprivate init() {
    rawValue = UUID()
  }
}

/// An edit that cannot be applied to the current graph.
public enum TaskGraphError: Error, Equatable {
  /// The node was removed or belongs to a different graph.
  case unknownNode(TaskNodeID)
  /// The node cannot finish while a prerequisite remains.
  case unresolvedDependencies(TaskNodeID)
}

/// A value describing the remaining work in a directed acyclic graph.
///
/// Build a plan before choosing how to consume it. For example, keep the plan
/// and let a UI or a scheduler advance a copy with ``finish(_:)``.
/// Each dependency points to an earlier node and represents completion order.
/// A key groups nodes without imposing any ordering of its own.
public struct TaskGraph<Key, Work> {

  /// A snapshot of an item and its outstanding prerequisites.
  public struct Node: Identifiable {
    public let id: TaskNodeID
    public let key: Key
    public fileprivate(set) var work: Work
    public fileprivate(set) var dependencies: Set<TaskNodeID>

    /// Whether all prerequisites have been resolved, independent of any executor.
    public var isReady: Bool { dependencies.isEmpty }
  }

  // Entries retain their insertion order for UI and serialization. Removed IDs
  // are compacted in batches so finishing a long chain doesn't shift every item.
  private var order: [TaskNodeID] = []
  private var entries: [TaskNodeID: Node] = [:]
  private var successors: [TaskNodeID: Set<TaskNodeID>] = [:]

  /// The structurally ready nodes, including any currently being processed.
  public private(set) var readyIDs: Set<TaskNodeID> = []

  /// Creates an empty graph.
  public init() {}

  /// All remaining nodes in insertion order.
  public var nodes: [Node] { order.compactMap { entries[$0] } }

  /// Groups nodes by dependency depth, preserving insertion order within each layer.
  ///
  /// The first layer contains all ready nodes. Each later node is placed one
  /// layer after its deepest prerequisite. These layers are useful for layout.
  /// They do not impose a barrier between independent branches.
  public var layers: [[Node]] {
    var depths: [TaskNodeID: Int] = [:]
    var result: [[Node]] = []
    for id in order {
      guard let node = entries[id] else { continue }
      let depth = (node.dependencies.compactMap { depths[$0] }.max() ?? -1) + 1
      if result.count == depth { result.append([]) }
      result[depth].append(node)
      depths[id] = depth
    }
    return result
  }

  public var count: Int { entries.count }

  public var isEmpty: Bool { entries.isEmpty }

  /// Looks up a node by its stable identity.
  public subscript(id: TaskNodeID) -> Node? { entries[id] }

  /// Adds work that must wait for every specified node to finish.
  ///
  /// Dependencies must already exist. This keeps the graph acyclic by construction.
  /// - Throws: ``TaskGraphError/unknownNode(_:)`` for a missing dependency.
  @discardableResult
  public mutating func insert(
    key: Key, work: Work, dependsOn dependencies: Set<TaskNodeID>
  ) throws -> TaskNodeID {
    for id in dependencies where entries[id] == nil {
      throw TaskGraphError.unknownNode(id)
    }
    return append(key: key, work: work, dependencies: dependencies)
  }

  /// Appends work whose predecessors have already been resolved by the builder.
  mutating func append(key: Key, work: Work, dependencies: Set<TaskNodeID>) -> TaskNodeID {
    let id = TaskNodeID()
    append(Node(id: id, key: key, work: work, dependencies: dependencies))
    return id
  }

  private mutating func append(_ node: Node) {
    entries[node.id] = node
    order.append(node.id)
    if node.isReady { readyIDs.insert(node.id) }
    for predecessor in node.dependencies {
      successors[predecessor, default: []].insert(node.id)
    }
  }

  /// Replaces a payload without changing its identity, key or dependencies.
  public mutating func update(_ id: TaskNodeID, work: Work) throws {
    guard entries[id] != nil else { throw TaskGraphError.unknownNode(id) }
    entries[id]?.work = work
  }

  /// Removes ready work and returns the nodes that just became ready.
  ///
  /// - Throws: ``TaskGraphError/unresolvedDependencies(_:)`` if the node is still blocked.
  @discardableResult
  public mutating func finish(_ id: TaskNodeID) throws -> Set<TaskNodeID> {
    guard let node = entries[id] else { throw TaskGraphError.unknownNode(id) }
    guard node.isReady else { throw TaskGraphError.unresolvedDependencies(id) }
    return remove(node)
  }

  /// Removes work, passing its outstanding prerequisites on to its successors.
  ///
  /// Cancelling B in A → B → C leaves A → C. The returned IDs became ready
  /// because of this change. Stopping an executing operation is the caller's job.
  @discardableResult
  public mutating func cancel(_ id: TaskNodeID) throws -> Set<TaskNodeID> {
    guard let node = entries[id] else { throw TaskGraphError.unknownNode(id) }
    return remove(node)
  }

  private mutating func remove(_ node: Node) -> Set<TaskNodeID> {
    entries.removeValue(forKey: node.id)
    readyIDs.remove(node.id)
    let next = successors.removeValue(forKey: node.id) ?? []
    for predecessor in node.dependencies {
      successors[predecessor]?.remove(node.id)
      successors[predecessor]?.formUnion(next)
    }
    var released: Set<TaskNodeID> = []
    for id in next {
      entries[id]?.dependencies.remove(node.id)
      entries[id]?.dependencies.formUnion(node.dependencies)
      if entries[id]?.isReady == true { released.insert(id) }
    }
    readyIDs.formUnion(released)
    if entries.count <= order.count / 2 {
      order.removeAll { entries[$0] == nil }
    }
    return released
  }
}

extension TaskGraph.Node: Sendable where Key: Sendable, Work: Sendable {}
extension TaskGraph: Sendable where Key: Sendable, Work: Sendable {}
extension TaskGraph.Node: Equatable where Key: Equatable, Work: Equatable {}

extension TaskGraph: Equatable where Key: Equatable, Work: Equatable {
  /// Compares the ordered nodes, including their identities, ignoring storage indexes.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.count == rhs.count && lhs.nodes == rhs.nodes
  }
}

extension TaskGraph.Node: Codable where Key: Codable, Work: Codable {}

extension TaskGraph: Codable where Key: Codable, Work: Codable {
  // Only the ordered nodes are persisted. Every index is derived from them.
  public func encode(to encoder: Encoder) throws {
    var container = encoder.unkeyedContainer()
    for id in order {
      if let node = entries[id] { try container.encode(node) }
    }
  }

  public init(from decoder: Decoder) throws {
    self.init()
    var container = try decoder.unkeyedContainer()
    while !container.isAtEnd {
      let node = try container.decode(Node.self)
      guard entries[node.id] == nil else {
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Duplicate task ID.")
      }
      guard node.dependencies.allSatisfy({ entries[$0] != nil }) else {
        throw DecodingError.dataCorruptedError(
          in: container, debugDescription: "Each dependency must refer to an earlier node."
        )
      }
      append(node)
    }
  }
}
