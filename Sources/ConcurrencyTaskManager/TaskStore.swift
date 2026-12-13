import Foundation

/// Accessed only under the manager lock. Order is enforced by awaiting completion
/// signals, not by popping or activating the next operation.
struct TaskStore: Sendable {
  private struct Registrations: Sendable {
    var nodes: [UUID: TaskNode] = [:]
    // The latest registration already waits for its predecessors. If it is
    // removed early, fall back to a snapshot of the remaining registrations.
    var latest: UUID?

    mutating func insert(_ node: TaskNode) {
      nodes[node.id] = node
      latest = node.id
    }

    mutating func remove(_ id: UUID) -> TaskNode? {
      if latest == id { latest = nil }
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
    return scan(query, excluding: cancelled)
  }

  func exists(_ query: some TaskQuery, excluding cancelled: [UUID: TaskNode] = [:]) -> Bool {
    if let query = query as? TaskKeyQuery, cancelled.isEmpty {
      return registrations[query.key] != nil
    }
    return scan(query, excluding: cancelled, firstOnly: true) > 0
  }

  func matching(_ query: some TaskQuery, excluding cancelled: [UUID: TaskNode] = [:]) -> [TaskNode] {
    var result: [TaskNode] = []
    scan(query, excluding: cancelled) { result.append($0) }
    return result
  }

  /// Count and existence checks don't need to allocate a collection of matches.
  @discardableResult
  private func scan(
    _ query: some TaskQuery, excluding cancelled: [UUID: TaskNode],
    firstOnly: Bool = false, onMatch: (TaskNode) -> Void = { _ in }
  ) -> Int {
    var count = 0
    func visit(_ entry: Registrations) {
      for node in entry.nodes.values where cancelled[node.id] == nil && query.matches(node.metadata) {
        onMatch(node)
        count += 1
        if firstOnly { break }
      }
    }
    if let query = query as? TaskKeyQuery {
      if let entry = registrations[query.key] { visit(entry) }
    } else {
      for entry in registrations.values {
        visit(entry)
        if firstOnly && count > 0 { break }
      }
    }
    return count
  }

  func dependencies(
    for query: some TaskQuery, excluding cancelled: [UUID: TaskNode]
  ) -> [TaskNode] {
    if let query = query as? TaskKeyQuery, let entry = registrations[query.key],
       let latest = entry.latest, cancelled[latest] == nil, let node = entry.nodes[latest] {
      return [node]
    }
    return matching(query, excluding: cancelled)
  }

  mutating func insert(_ node: TaskNode) {
    registrations[node.metadata.key, default: Registrations()].insert(node)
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
