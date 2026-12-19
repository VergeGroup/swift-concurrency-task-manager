import Foundation
import TaskGraph

/// A complete, editable plan and the part of it that the user has yet to finish.
struct Board: Codable, Equatable {
  /// Keys supply icons for the example. Repeated keys do not imply an ordering.
  enum Part: String, Codable {
    case task = "checklist"
    case audio = "waveform"
    case cover = "photo"
    case notes = "note.text"
    case publication = "dot.radiowaves.left.and.right"
    case promotion = "paperplane"
  }

  typealias Plan = TaskGraph<Part, String>

  /// One undoable change, whether initiated on a card or in the inspector.
  enum Edit {
    case add(String)
    case rename(TaskNodeID, String)
    case delete(TaskNodeID)
    case setDependency(TaskNodeID, for: TaskNodeID, required: Bool)
    case finish(TaskNodeID)
    case resetProgress
  }

  private(set) var plan: Plan
  private(set) var remaining: Plan
  var selection: TaskNodeID?

  init(plan: Plan) {
    self.plan = plan
    remaining = plan
    selection = plan.nodes.first?.id
  }

  var selectedNode: Plan.Node? {
    selection.flatMap { plan[$0] } ?? plan.nodes.first
  }

  mutating func apply(_ edit: Edit) throws {
    switch edit {
    case .add(let title):
      let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return }
      let id = try editPlan { try $0.insert(key: .task, work: name, dependsOn: []) }
      selection = id
    case .rename(let id, let title):
      let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !name.isEmpty else { return }
      try editPlan { try $0.update(id, work: name) }
    case .delete(let id):
      _ = try editPlan { try $0.cancel(id) }
      if selection == id { selection = plan.nodes.first?.id }
    case .setDependency(let prerequisite, let id, let required):
      guard var dependencies = plan[id]?.dependencies else { throw TaskGraphError.unknownNode(id) }
      if required {
        dependencies.insert(prerequisite)
      } else {
        dependencies.remove(prerequisite)
      }
      try editPlan { try $0.setDependencies(dependencies, for: id) }
      selection = id
    case .finish(let id):
      try remaining.finish(id)
    case .resetProgress:
      remaining = plan
    }
  }

  /// Apply a structural edit once, then replay valid completions in dependency order.
  ///
  /// A new prerequisite can reopen completed work and its dependents. Other
  /// branches keep their progress. New tasks keep the IDs assigned by the plan.
  private mutating func editPlan<Result>(_ edit: (inout Plan) throws -> Result) throws -> Result {
    var next = plan
    let result = try edit(&next)
    var pending = next
    for node in next.nodes where plan[node.id] != nil && remaining[node.id] == nil {
      if pending.readyIDs.contains(node.id) { try pending.finish(node.id) }
    }
    plan = next
    remaining = pending
    return result
  }
}
