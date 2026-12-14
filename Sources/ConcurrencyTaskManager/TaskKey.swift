import Foundation

/// A marker type whose identity can be used as a task key.
public protocol TaskKeyType {}

/// A single value that groups tasks for queries and cancellation.
///
/// Use a string for a named group or a `Hashable & Sendable` struct or enum
/// for a key with multiple fields. Keep equality and hashing stable for the
/// lifetime of a registration.
public struct TaskKey: Hashable, Sendable, ExpressibleByStringLiteral {
  private enum Storage: Hashable, Sendable {
    case string(String)
    case value(ErasedValue)
  }

  // AnyHashable does not enforce Sendable. The only initializer requires a
  // Sendable value and preserves its type so Int(1) and Int64(1) stay distinct.
  private struct ErasedValue: Hashable, @unchecked Sendable {
    let type: ObjectIdentifier
    let value: AnyHashable

    init<Value: Hashable & Sendable>(_ value: Value) {
      type = ObjectIdentifier(Value.self)
      self.value = AnyHashable(value)
    }
  }

  // Generated keys participate in equality without exposing their implementation
  // values to predicates such as `.matching(String.self)`.
  private enum Marker: Hashable, Sendable {
    case type(ObjectIdentifier)
    case distinct(UUID)
    case code(String, UInt, UInt)
  }

  private let storage: Storage

  /// Groups tasks by the identity of a marker type.
  public init<Key: TaskKeyType>(_ key: Key.Type) {
    self.init(Marker.type(ObjectIdentifier(key)))
  }

  /// Stores a string directly, including when passed through a generic helper.
  public init(_ value: String) {
    storage = .string(value)
  }

  public init(stringLiteral value: String) {
    self.init(value)
  }

  /// Groups tasks by the type and equality of the supplied value.
  public init<Value: Hashable & Sendable>(_ value: Value) {
    if Value.self == String.self, let string = value as? String {
      storage = .string(string)
    } else {
      storage = .value(ErasedValue(value))
    }
  }

  /// Creates a fresh key for work that should start its own group.
  public static func distinct() -> Self {
    Self(Marker.distinct(UUID()))
  }

  /// Groups tasks by the source location of the call.
  public static func code(
    _ file: StaticString = #fileID,
    _ line: UInt = #line,
    _ column: UInt = #column
  ) -> Self {
    Self(Marker.code(String(describing: file), line, column))
  }

  func value<Value>(as type: Value.Type) -> Value? {
    switch storage {
    case .string(let string):
      return string as? Value
    case .value(let erased):
      guard erased.type != ObjectIdentifier(Marker.self) else { return nil }
      return erased.value.base as? Value
    }
  }
}
