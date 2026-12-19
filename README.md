# 🎯 TaskManager for Swift Concurrency

> Elegant task orchestration for Swift apps - Control concurrent operations with precision

[![Swift](https://img.shields.io/badge/Swift-6.0-orange.svg)](https://swift.org)
[![Platform](https://img.shields.io/badge/platform-iOS%2016%2B%20%7C%20macOS%2013%2B%20%7C%20tvOS%2016%2B%20%7C%20watchOS%2010%2B-lightgrey.svg)](https://swift.org)
[![License](https://img.shields.io/badge/license-Apache%202.0-blue.svg)](LICENSE)

## Introduction

TaskManager is a powerful Swift library that brings order to chaos in asynchronous programming. While Swift's structured concurrency is excellent, unstructured tasks created with `Task { }` run immediately and can lead to race conditions, redundant operations, and unpredictable behavior.

TaskManager solves this by providing:
- **Task isolation by key** - Group related operations together
- **Execution control** - Cancel existing work, queue new work, or skip new work when its key is busy
- **SwiftUI integration** - First-class support for UI-driven async operations
- **Thread-safe design** - Built with manual synchronization for optimal performance

## 🚀 Installation

### Swift Package Manager

Add TaskManager to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/VergeGroup/swift-concurrency-task-manager.git", from: "4.0.0")
]
```

Or add it through Xcode:
1. File → Add Package Dependencies
2. Enter the repository URL
3. Click "Add Package"

## 📋 Requirements

- Swift 6.0+
- iOS 16.0+ / macOS 13.0+ / tvOS 16.0+ / watchOS 10.0+

### Windows

The core `ConcurrencyTaskManager` target uses Swift's `Synchronization.Mutex` on Windows.
The `@LocalTask` property wrapper requires SwiftUI and is unavailable on Windows.

On Windows 11 x64, follow the [Swift installation instructions](https://www.swift.org/install/windows/)
and run these commands in PowerShell from the package root.

```powershell
swift --version
swift build -c release --target ConcurrencyTaskManager
swift test
```

## TaskGraph

Choose the **TaskGraph** library product to describe work before deciding who will perform it. The target has no dependency on `ConcurrencyTaskManager` or SwiftUI. The [macOS task board](Examples/TaskGraphBoard) uses this product alone to build, edit, save and complete a graph from scratch.

```swift
import TaskGraph

let plan = TaskGraph {
  Parallel {
    Serial {
      Step(key: "audio", work: "Edit audio")
      Step(key: "audio", work: "Upload mix")
    }
    Step(key: "art", work: "Upload cover")
  }
  Step(key: "episode", work: "Publish")
}
```

The outer block is serial. Editing and uploading the cover can begin together. Uploading the mix only depends on the edit. Publishing waits for both uploads. Reusing a key does not create an edge.

- Use `if`, `if/else` and `for` to choose steps when building the plan. Empty groups add no dependencies.
- Embed a previously built graph to reuse a workflow. Each placement creates fresh IDs. Copying or decoding a graph preserves its IDs.
- For an arbitrary DAG, start with `TaskGraph<Key, Work>()`. Use `try graph.insert(key:work:dependsOn:)` with the IDs returned by earlier insertions. Use `try graph.setDependencies([a, b], for: c)` to replace C's prerequisites, even if A or B was added later. The graph preserves node IDs and rejects cycles without applying the edit.

### Advance a copy

```swift
import Foundation

var remaining = plan
if let edit = remaining.nodes.first(where: { $0.isReady && $0.key == "audio" }) {
  let newlyReady = try remaining.finish(edit.id)
  // Only "Upload mix" was unlocked. "Upload cover" was already ready.
  print(newlyReady.compactMap { remaining[$0]?.work })
}

let data = try JSONEncoder().encode(remaining)
let restored = try JSONDecoder().decode(TaskGraph<String, String>.self, from: data)
```

A board can render `plan.nodes` in topological order or `plan.layers` by dependency depth. Use `remaining[node.id]` to inspect each item's outstanding dependencies. Nodes in the same layer can become ready at different times. The original plan retains the layout as items disappear from the copy. If the UI needs completed items after a restart, save both values together. Use value types for independent copies of mutable payloads.

| Operation | Effect |
| --- | --- |
| `readyIDs` | All nodes with no outstanding prerequisites. A consumer tracks any already in flight. |
| `setDependencies(ids, for: id)` | Replaces a node's prerequisites and reorders nodes only when necessary. Passing an empty set makes it ready. |
| `descendants(of: id)` | Returns all direct and indirect dependents, useful for excluding invalid prerequisites in an editor. |
| `finish(id)` | Removes a ready node and returns just the newly ready IDs. Rejects blocked nodes. |
| `cancel(id)` | Skips a node and passes its prerequisites to its successors. For A → B → C, skipping B leaves A → C. |
| `update(id, work:)` | Replaces the payload while preserving identity, key and edges. |

When both `Key` and `Work` are `Codable`, a snapshot contains the ordered remaining nodes. Decoding rebuilds the ready set and reverse edges and rejects duplicate IDs, missing dependencies and references to later nodes. The consumer chooses when to save and how to handle failures and repeated side effects.

## 🎓 Core Concepts

### TaskKey

A `TaskKey` holds one value and groups related tasks within a manager. Tasks sharing a key can run concurrently, or you can use `.waitForExisting` to run them in submission order.

**Upgrading from 3.x?** Version 4 removes `combined(_:)`. Use a struct or enum to represent a key with several fields. See the [4.0.0 migration guide](RELEASE_NOTES.md).

For example, if three saves share the key `"document"` and all three are still registered, `manager.count(query: .key("document"))` returns 3. Calling `manager.cancel(key: "document")` cancels all three. To cancel just one save, call `cancel()` on its returned task handle.

```swift
let refresh: TaskKey = "refresh"

struct UserFetch: Hashable, Sendable {
    let userID: Int
}
let fetch = TaskKey(UserFetch(userID: 42))

enum UserOperations: TaskKeyType {}
let allUsers = TaskKey(UserOperations.self)
let oneOff = TaskKey.distinct()
let sourceLocation = TaskKey.code()
```

A string literal and the same `String` passed through a generic helper or an existential share one key. For other values, both the type and the value determine equality. For example, `TaskKey(1)` and `TaskKey(Int64(1))` are different keys.

### Execution Modes

TaskManager provides four built-in modes.

- **`.concurrent`** - Accepts the new task without waiting for or cancelling existing work, even on the same key
- **`.cancelExisting`** - Cancels running and queued work for the key before accepting the new task
- **`.waitForExisting`** - Waits for all earlier operations still registered under the same key
- **`.discardIfBusy`** - Discards the new task if the same key already has running or queued work. The submitted operation is never invoked, and awaiting the returned task's `value` throws `CancellationError`.

### Task Queries

Use a query to select earlier operations across keys. For example, wait for the uploads that were registered when the export was submitted.

```swift
manager.task(key: "uploads", mode: .concurrent) {
    try await uploadFirstPhoto()
}
manager.task(key: "uploads", mode: .concurrent) {
    try await uploadSecondPhoto()
}
manager.task(key: "export", mode: .waitForExisting(query: .key("uploads"))) {
    try await exportAlbum()
}
```

- `.waitForExisting(query:)` waits for a snapshot of matches to finish, including failures and cancellation cleanup. Later submissions do not extend the wait. Check results separately if success is required.
- `.cancelExisting(query:)` cancels matching registrations before starting the new operation. Cancellation is cooperative, so cleanup may overlap with the replacement.
- `.discardIfBusy(query:)` rejects the new operation if anything matches. The check and registration are atomic.

`.concurrent` takes no query. The shorthand `.cancelExisting` means `.cancelExisting(query: .sameKey)`, and the same default applies to `.waitForExisting` and `.discardIfBusy`. The manager resolves `.sameKey` on each submission, so you can reuse one mode across keys. For a standalone call such as `manager.cancel(query: .key("uploads"))`, supply the key explicitly.

An explicit query replaces the default `.sameKey` condition. In the example above, the export waits for existing uploads and can run alongside earlier exports.

Swift infers the concrete query type. For explicit annotations, use `CancelExisting<SameKeyQuery>` for `CancelExisting()` or `CancelExisting<TaskKeyQuery>` for a fixed key. Use `any TaskMode` to store different kinds of modes together.

```swift
let count = manager.count(query: .key("uploads"))
let busy = manager.exists(query: .key("export"))
manager.cancel(query: .key("uploads"))
```

Queries include running and waiting registrations. When the manager cancels an operation, it leaves the query results immediately. `waitForAll()` also waits for any cancelled operations still finishing. Use `.all` to select every registration.

### Matching a typed key

Store a `Hashable & Sendable` value in a key and use `.matching` to select tasks by its properties.

```swift
struct Upload: Hashable, Sendable {
    let userID: Int
    let albumID: Int
}

let upload = Upload(userID: 1, albumID: 10)
manager.task(key: TaskKey(upload), mode: .concurrent) {
    try await uploadPhoto()
}

manager.task(key: "export", mode: .waitForExisting(query: .matching(Upload.self) {
    $0.albumID == 10
})) {
    try await exportAlbum()
}

manager.cancel(query: .matching(Upload.self) { $0.userID == 1 })
```

`.key` uses an indexed lookup by equality. `.matching` scans registrations and applies the predicate to each key value that casts to the requested type. It never searches individual fields. For example, `.matching(Int.self)` skips an `Upload` even though its IDs are integers. Type markers, `.distinct()` and `.code()` are also skipped. Predicates run under the manager lock. Keep them fast, avoid side effects and do not call back into the manager.

Define shorthand in your app by extending `TaskSubmissionQuery`. The same shorthand works in manager calls and modes.

```swift
extension TaskSubmissionQuery where Self == MatchingTaskQuery<Upload> {
    static func uploads(userID: Int) -> Self {
        .matching(Upload.self) { $0.userID == userID }
    }
}

manager.cancel(query: .uploads(userID: 1))
```

For a condition on the entire key, conform to `TaskQuery`. The predicate now receives the `TaskKey` directly. When migrating from `matches(_ task: TaskMetadata)`, replace `task.key` with `key`.

```swift
struct MatchingKeys: TaskQuery {
    let keys: Set<TaskKey>

    func matches(_ key: TaskKey) -> Bool {
        keys.contains(key)
    }
}

manager.cancel(query: MatchingKeys(keys: ["uploads", "export"]))
```

### Custom Modes

Implement `TaskMode` to decide which submissions to accept. For example, this mode admits up to `count` operations per key and lets them run concurrently.

```swift
struct Limit: TaskMode {
    let count: Int

    func submit(_ context: inout TaskSubmissionContext) {
        if context.taskCount < count {
            context.enqueue()
        } else {
            context.discard()
        }
    }
}

manager.task(key: "upload", mode: Limit(count: 3)) {
    try await upload()
}
```

The manager calls `submit` synchronously under its lock. Keep it brief and avoid calling back into the manager. The manager applies the recorded actions once when `submit` returns. The last call to `enqueue()` or `discard()` wins, with discard as the default. Calling `cancelCurrent()` independently cancels all existing work for the key and resets the context's count to zero.

`context.enqueue()` accepts the operation without adding dependencies. If your custom mode relied on automatic same-key ordering, call `context.waitFor(query: .sameKey)` before `context.enqueue()`. You can call `waitFor(query:)` more than once to wait for multiple sets of operations.

Use `context.exists(query:)`, `count(query:)`, `cancel(query:)` and `waitFor(query:)` to combine decisions. `context.sameKey` is shorthand for `.key(context.key)`. A cancellation hides matches from subsequent queries in that submission. A wait recorded before a cancellation is preserved. No action ever selects the new operation itself.

### Migrating mode names

The old shorthand, `(query:)` overloads and type aliases still compile with deprecation warnings. Swift suggests the corresponding new name.

| Previous mode | Current mode | Previous type | Current type |
| --- | --- | --- | --- |
| `.dropCurrent` | `.cancelExisting` | `DropCurrent` | `CancelExisting` |
| `.waitInCurrent` | `.waitForExisting` | `WaitInCurrent` | `WaitForExisting` |
| `.dropIfBusy` | `.discardIfBusy` | `DropIfBusy` | `DiscardIfBusy` |

The three types now take a query type. Calls such as `DropCurrent()` infer `SameKeyQuery`. If you used a non-generic type in a function signature, change it to the corresponding specialization, for example `func mode() -> CancelExisting<SameKeyQuery>`.

When migrating from the former `TaskManager.Mode` enum, replace type annotations with `any TaskMode` and explicit references like `TaskManager.Mode.dropCurrent` with `CancelExisting()`. Switches over the former enum must also account for custom modes.

### Task Isolation

Independent keys may run concurrently. Dependencies point only to earlier registrations. An operation that is waiting can be cancelled through its returned task handle without cancelling its prerequisites. If B waits for A and C waits for B, cancelling B before it starts lets B finish immediately while C still waits for A. Cancelling a running operation lets its dependents proceed once the operation exits.

## 💡 Basic Usage

### Simple Task Management

```swift
let manager = TaskManager()

// Cancel any existing user fetch and start a new one
let task = manager.task(
    key: TaskKey("user-fetch"),
    mode: .cancelExisting
) {
    let user = try await api.fetchUser()
    return user
}

// Wait for the result
let user = try await task.value
```

### Real-World Example: Search-as-you-type

```swift
class SearchViewModel {
    let taskManager = TaskManager()

    func search(query: String) {
        // Cancel previous search when user types
        taskManager.task(
            key: TaskKey("search"),
            mode: .cancelExisting
        ) {
            // Debounce
            try await Task.sleep(for: .milliseconds(300))

            let results = try await api.search(query)
            await MainActor.run {
                self.searchResults = results
            }
        }
    }
}
```

## 🎨 SwiftUI Integration

TaskManager provides a property wrapper for seamless SwiftUI integration:

```swift
struct UserProfileView: View {
    @LocalTask var taskManager
    @State private var isLoading = false
    @State private var user: User?

    var body: some View {
        VStack {
            if isLoading {
                ProgressView()
            } else if let user {
                Text(user.name)
            }

            Button("Refresh") {
                // Using the SwiftUI extension for binding support
                taskManager.taskWithBinding(
                    isRunning: $isLoading,
                    key: TaskKey("fetch-user"),
                    mode: .cancelExisting
                ) {
                    user = try await api.fetchCurrentUser()
                }
            }
        }
    }
}
```

## 🔥 Advanced Usage

### Dynamic Task Keys

Use domain types to distinguish operations that take the same argument types.

```swift
// ImageSize must also conform to Hashable and Sendable.
enum Request: Hashable, Sendable {
    case updateStatus(userID: String)
    case downloadImage(url: URL, size: ImageSize)
}

func updateUserStatus(userID: String, isFavorite: Bool) {
    let key = TaskKey(Request.updateStatus(userID: userID))

    taskManager.task(key: key, mode: .cancelExisting) {
        try await api.updateUserStatus(userID, favorite: isFavorite)
    }
}

// Isolate tasks per resource and operation
func downloadImage(url: URL, size: ImageSize) {
    let key = TaskKey(Request.downloadImage(url: url, size: size))

    taskManager.task(key: key, mode: .waitForExisting) {
        try await imageLoader.download(url, size: size)
    }
}
```

### Concurrent Operations

Use `.concurrent` to upload photos independently under one key. A later `.waitForExisting` waits for the outstanding uploads on that key, regardless of their completion order or results.

```swift
for photo in photos {
    taskManager.task(key: "uploads", mode: .concurrent) {
        try await upload(photo)
    }
}

taskManager.task(key: "uploads", mode: .waitForExisting) {
    try await refreshAlbum()
}
```

### Error Handling

TaskManager preserves Swift's native error handling:

```swift
do {
    let result = try await taskManager.task(
        key: TaskKey("risky-operation"),
        mode: .cancelExisting
    ) {
        try await riskyOperation()
    }.value
} catch is CancellationError {
    print("Task was cancelled")
} catch {
    print("Task failed: \(error)")
}
```

## 🏗️ Architecture Patterns

### Repository Pattern

```swift
class UserRepository {
    private struct Fetch: Hashable, Sendable {
        let id: String
    }

    private let taskManager = TaskManager()

    func fetchUser(id: String, forceRefresh: Bool = false) async throws -> User {
        let key = TaskKey(Fetch(id: id))
        let mode: any TaskMode = forceRefresh ? .cancelExisting : .waitForExisting

        return try await taskManager.task(key: key, mode: mode) {
            // Check cache first
            if !forceRefresh, let cached = await cache.get(id) {
                return cached
            }

            // Fetch from network
            let user = try await api.fetchUser(id)
            await cache.set(user, for: id)
            return user
        }.value
    }
}
```

### ViewModel Pattern

```swift
@Observable
class ProductListViewModel {
    private struct LoadProducts: Hashable, Sendable {
        let category: String?
    }

    private let taskManager = TaskManager()
    var products: [Product] = []
    var isLoading = false

    func loadProducts(category: String? = nil) {
        taskManager.task(
            key: TaskKey(LoadProducts(category: category)),
            mode: .cancelExisting
        ) {
            await MainActor.run { self.isLoading = true }
            defer { Task { @MainActor in self.isLoading = false } }

            let products = try await api.fetchProducts(category: category)
            await MainActor.run {
                self.products = products
            }
        }
    }
}
```

## 📚 API Reference

### TaskManager

The main class that manages task execution with thread-safe operations.

#### Methods

- `task(key:mode:priority:_:)` - Submit a task for execution
- `taskDetached(key:mode:priority:_:)` - Submit a detached task
- `isRunning(for:)` - Check for running or waiting work on a key
- `exists(query:)` / `count(query:)` - Inspect matching registrations
- `cancel(query:)` - Cancel matching registrations
- `waitForAll()` - Wait for a snapshot of unfinished operations
- `cancel(key:)` - Cancel tasks for a specific key
- `cancelAll()` - Cancel all managed tasks

### TaskKey

Groups related tasks for queries.

#### Initialization

- `init<Key: TaskKeyType>(_: Key.Type)` - Create from a marker type
- `init(_: String)` - Store a string directly
- `init<Value: Hashable & Sendable>(_: Value)` - Create from a single value

#### Methods

- `static func distinct()` - Create a unique key
- `static func code()` - Create a key from source location

### SwiftUI Components

#### @LocalTask Property Wrapper

Preserves a `TaskManager` in SwiftUI state across updates to the same view identity. When its backing storage is released, it cancels running and queued tasks. Cancellation follows the storage's lifetime rather than `onDisappear`, and running operations must cooperate with cancellation.

#### Extension Methods

TaskManager includes a SwiftUI-specific extension method `taskWithBinding` that provides `isRunning` binding support for tracking task execution state.

## 🤝 Contributing

Contributions are welcome! Please feel free to submit a Pull Request.

## 📄 License

TaskManager is available under the Apache 2.0 license. See the [LICENSE](LICENSE) file for more info.

## 🙏 Acknowledgments

Built with ❤️ using Swift's modern concurrency features and inspired by the need for better async task control in real-world applications.
