import Foundation

/// Accessed only under the manager lock. Order is enforced by awaiting completion
/// signals, not by popping or activating the next operation.
struct TaskStore: Sendable {
  private struct Registrations: Sendable {
    var nodes: [UUID: TaskNode] = [:]

    // Waiting on this node covers the entire key. Parallel work can clear it.
    var barrier: TaskNode?

    mutating func insert(_ node: TaskNode, dependencies: [UUID: TaskCompletion]) {
      let coversKey = if let barrier {
        dependencies[barrier.id] != nil
      } else {
        dependencies.count >= nodes.count && nodes.keys.allSatisfy { dependencies[$0] != nil }
      }
      barrier = coversKey ? node : nil
      nodes[node.id] = node
    }

    mutating func remove(_ id: UUID) -> TaskNode? {
      if barrier?.id == id { barrier = nil }
      return nodes.removeValue(forKey: id)
    }
  }

  private var registrations: [TaskKey: Registrations] = [:]
  // Cancelled operations no longer participate in queries but may still be cleaning up.
  private var finishing: [UUID: TaskCompletion] = [:]

  var unfinished: [TaskCompletion] {
    var signals = Array(finishing.values)
    for entry in registrations.values {
      signals.append(contentsOf: entry.nodes.values.lazy.map(\.completion))
    }
    return signals
  }

  func count(_ query: some TaskQuery, excluding cancelled: [UUID: TaskNode] = [:]) -> Int {
    if let query = query as? TaskKeyQuery, cancelled.isEmpty {
      return registrations[query.key]?.nodes.count ?? 0
    }
    return lazyMatches(query, excluding: cancelled).count
  }

  func exists(_ query: some TaskQuery, excluding cancelled: [UUID: TaskNode] = [:]) -> Bool {
    if let query = query as? TaskKeyQuery, cancelled.isEmpty {
      return registrations[query.key] != nil
    }
    return !lazyMatches(query, excluding: cancelled).isEmpty
  }

  /// Keep the scan lazy so existence checks stop at the first match and counts
  /// need no array. Only cancellation and dependency selection take snapshots.
  private func lazyMatches(
    _ query: some TaskQuery, excluding cancelled: [UUID: TaskNode]
  ) -> some Collection<TaskNode> {
    var groups = registrations.values[...]
    if let query = query as? TaskKeyQuery {
      if let index = registrations.index(forKey: query.key) {
        groups = groups[index...index]
      } else {
        groups = groups.prefix(0)
      }
    }
    return groups.lazy.flatMap { $0.nodes.values }.filter {
      cancelled[$0.id] == nil && query.matches($0.metadata)
    }
  }

  func matching(_ query: some TaskQuery, excluding cancelled: [UUID: TaskNode] = [:]) -> [TaskNode] {
    Array(lazyMatches(query, excluding: cancelled))
  }

  func dependencies(
    for query: some TaskQuery, excluding cancelled: [UUID: TaskNode]
  ) -> [TaskNode] {
    if let query = query as? TaskKeyQuery, let barrier = registrations[query.key]?.barrier,
       cancelled[barrier.id] == nil {
      return [barrier]
    }
    return matching(query, excluding: cancelled)
  }

  mutating func insert(_ node: TaskNode, dependencies: [UUID: TaskCompletion]) {
    node.setDependencies(Array(dependencies.values))
    registrations[node.metadata.key, default: Registrations()].insert(node, dependencies: dependencies)
  }

  private mutating func remove(key: TaskKey, id: UUID) -> TaskNode? {
    guard let node = registrations[key]?.remove(id) else { return nil }
    if registrations[key]?.nodes.isEmpty == true {
      registrations.removeValue(forKey: key)
    }
    return node
  }

  mutating func cancel(key: TaskKey, id: UUID) -> TaskNode.Invalidation? {
    guard let node = remove(key: key, id: id), let action = node.prepareInvalidation() else {
      return nil
    }
    if action.started { finishing[id] = node.completion }
    return action
  }

  mutating func cancel(_ nodes: some Sequence<TaskNode>) -> [TaskNode.Invalidation] {
    nodes.compactMap { cancel(key: $0.metadata.key, id: $0.id) }
  }

  mutating func finish(_ node: TaskNode) {
    finishing.removeValue(forKey: node.id)
    _ = remove(key: node.metadata.key, id: node.id)
  }
}
