#if canImport(os.lock)
import os.lock

// Keep supporting Apple deployment targets that predate Synchronization.Mutex.
typealias TaskLock<State: Sendable> = OSAllocatedUnfairLock<State>
#else
import Synchronization

typealias TaskLock<State: Sendable> = Mutex<State>

extension Mutex where Value: Sendable {
  init(initialState: Value) {
    self.init(initialState)
  }
}
#endif
