/// Decides how to handle a submission for one key.
public protocol TaskMode: Sendable {
  /// Called synchronously under the manager lock. Do not block or call back into the manager.
  func submit(_ context: inout TaskSubmissionContext)
}

/// Records a mode's decisions for the manager to apply once after `submit` returns.
public struct TaskSubmissionContext: ~Copyable {
  /// Number of running and queued tasks for this key, including paused work.
  public private(set) var taskCount: Int
  public var isBusy: Bool { taskCount > 0 }

  private(set) var cancelsCurrent = false
  private(set) var shouldEnqueue = false

  init(taskCount: Int) {
    self.taskCount = taskCount
  }

  /// Cancels all existing work for this key, leaving the new submission unaffected.
  public mutating func cancelCurrent() {
    cancelsCurrent = true
    taskCount = 0
  }

  /// Accepts the new operation once. The last call to `enqueue()` or `discard()` wins.
  public mutating func enqueue() {
    shouldEnqueue = true
  }

  /// Rejects the new operation with `CancellationError`. This is the default.
  public mutating func discard() {
    shouldEnqueue = false
  }
}

public struct DropCurrent: TaskMode {
  public init() {}

  public func submit(_ context: inout TaskSubmissionContext) {
    context.cancelCurrent()
    context.enqueue()
  }
}

public struct WaitInCurrent: TaskMode {
  public init() {}

  public func submit(_ context: inout TaskSubmissionContext) {
    context.enqueue()
  }
}

public struct DropIfBusy: TaskMode {
  public init() {}

  public func submit(_ context: inout TaskSubmissionContext) {
    if context.isBusy {
      context.discard()
    } else {
      context.enqueue()
    }
  }
}

extension TaskMode where Self == DropCurrent {
  /// Cancels running and queued work for the key before accepting the new task.
  public static var dropCurrent: Self { .init() }
}

extension TaskMode where Self == WaitInCurrent {
  /// Queues the new task after existing work for the key.
  public static var waitInCurrent: Self { .init() }
}

extension TaskMode where Self == DropIfBusy {
  /// Rejects the new task with `CancellationError` if the key is occupied.
  public static var dropIfBusy: Self { .init() }
}
