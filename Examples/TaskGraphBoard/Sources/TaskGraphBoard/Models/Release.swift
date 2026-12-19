import TaskGraph

/// The original graph keeps the layout stable as the working copy shrinks.
struct Release: Codable {
  /// Keys group work by its role in the release.
  enum Part: String, Codable {
    case audio = "waveform"
    case cover = "photo"
    case notes = "note.text"
    case publication = "dot.radiowaves.left.and.right"
    case promotion = "paperplane"
  }

  typealias Plan = TaskGraph<Part, String>

  let plan: Plan
  var remaining: Plan

  init() {
    plan = Plan {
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
    remaining = plan
  }
}
