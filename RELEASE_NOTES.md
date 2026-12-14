# 4.0.0

`TaskKey` now holds a single value. You can use a string for a named group or a domain type for a key with several fields. The new `.matching` query lets you select tasks by properties of that value.

## Migrating from 3.5.0

**`TaskKey.combined(_:)` has been removed.** Replace each combination with a `Hashable & Sendable` struct or enum. Use the same type at submission, lookup and cancellation sites.

Before, a key combined a marker and two IDs.

```swift
enum UploadOperation: TaskKeyType {}
let key = TaskKey(UploadOperation.self)
    .combined(TaskKey(userID))
    .combined(TaskKey(albumID))
```

In 4.0.0, name the fields in one value.

```swift
struct Upload: Hashable, Sendable {
    let userID: Int
    let albumID: Int
}

let key = TaskKey(Upload(userID: userID, albumID: albumID))
manager.task(key: key, mode: .waitForExisting) {
    try await uploadPhotos()
}
```

The old combination ignored order and duplicates. With the synthesized equality of `Upload`, swapping the user and album IDs changes the key when the IDs differ. If your group is intentionally unordered, put a `Set` in your domain type. Review which tasks should wait for or cancel each other when migrating.

## Selecting tasks

Use `.key` to match one group by equality. Use `.matching` to select several groups by a shared property.

```swift
let pending = manager.count(query: .key(key))
manager.cancel(query: .matching(Upload.self) { $0.userID == userID })
```

The predicate receives the whole stored value at most once per registration. Values that fail the cast are skipped, even when the predicate uses `!=`. Type markers, `.distinct()` and `.code()` keys stay opaque. The predicate runs under the manager lock, so keep it short and avoid calling back into the manager.

## Other changes to check

- String literals, direct `String` arguments, generic helpers and `any Hashable & Sendable` arguments now produce the same key for the same string. Previously separate registrations may now share cancellation and ordering.
- Non-string keys include the value type in equality. For example, `Int(1)` and `Int64(1)` stay separate. Use distinct structs for IDs with different roles. Two type aliases for `Int` still refer to the same type.
- `.code()` and `.distinct()` use dedicated identities. Keep the original key when you need to reference it again. A string resembling a source location no longer selects a `.code()` key.
- Custom `TaskQuery` implementations now receive `TaskKey` directly. Change `matches(_ task: TaskMetadata)` to `matches(_ key: TaskKey)` and use `key` in place of `task.key`. The old spelling remains available with deprecation warnings.
