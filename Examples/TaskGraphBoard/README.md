# TaskGraphBoard

Build a task graph from scratch and advance it by hand. This macOS 14+ SwiftUI app imports only the package's **TaskGraph** product. No background work runs when you finish a task.

Run `./script/build_and_run.sh` from this directory or open `Package.swift` in Xcode. Use `./script/build_and_run.sh --verify` to check that the app launches and `swift test` to run the board tests.

## Build and finish a graph

1. Enter **Publish** and press Return. Add **Upload audio** and **Upload cover** the same way.
2. Select **Publish**. In **Depends on**, check both uploads. The arrows point from each prerequisite to the task that needs it. You can also drag each upload onto **Publish**.
3. Click the circle on **Upload audio**. **Publish** waits for the cover. Finish **Upload cover** and **Publish** becomes ready.
4. Select **Publish** and choose **Complete Task**. All three cards remain visible. **Reset Progress** lets you run through the same plan again.

Use **New Graph** (⌘N) to start over or load the [podcast example](Sources/TaskGraphBoard/Models/Podcast.swift) to explore parallel branches and a three-way join.

## Change the plan

- Select a card and use the pencil to rename it. Check or uncheck prerequisites to add or remove links. Tasks that already depend on the selection are unavailable because they would create a cycle.
- **Delete Task** passes prerequisites on to the deleted task's dependents. Deleting B from A → B → C leaves A → C. To break the chain instead, uncheck B on C first.
- You can edit at any point. Adding an unfinished prerequisite to a completed task reopens it and any completed work that depends on it. Independent branches keep their progress.

## Save and resume

**Save** (⌘S) stores the plan, progress and selection locally. **Restore** (⌘R) retrieves the latest explicit save, even after relaunching into an empty board. **Undo** (⌘Z) rolls back one board change, including a deletion, reset or restore.

[Board](Sources/TaskGraphBoard/Models/Board.swift) renders the whole plan and calls `finish(_:)` on a working copy. After an edit it rebuilds the copy in dependency order, replaying only the completions that still satisfy the new plan.
