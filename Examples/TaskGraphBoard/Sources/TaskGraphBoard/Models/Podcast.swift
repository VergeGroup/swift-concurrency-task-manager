import TaskGraph

extension Board {
  /// A sample with parallel branches, a three-way join and a final split.
  static var podcast: Board {
    let plan = Plan {
      Parallel {
        Serial {
          Step(key: .audio, work: "Edit audio")
          Step(key: .audio, work: "Upload mix")
        }
        Serial {
          Step(key: .cover, work: "Design cover")
          Step(key: .cover, work: "Upload cover")
        }
        Serial {
          Step(key: .notes, work: "Draft notes")
          Step(key: .notes, work: "Review notes")
        }
      }
      Step(key: .publication, work: "Publish episode")
      Parallel {
        Step(key: .promotion, work: "Email listeners")
        Step(key: .promotion, work: "Share link")
      }
    }
    return Board(plan: plan)
  }
}
