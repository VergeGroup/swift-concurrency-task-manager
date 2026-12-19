# TaskGraphBoard

This macOS 14+ SwiftUI example depends only on the package's **TaskGraph** product. The board starts with a complete [release plan](Sources/TaskGraphBoard/Models/Release.swift). Clicking a ready task advances a copy. It never uploads files, publishes an episode or sends messages.

From this directory, run `./script/build_and_run.sh` or open this example's `Package.swift` in Xcode. Use `./script/build_and_run.sh --verify` to check that the bundled app launches.

1. Complete **Edit audio**. **Upload mix** becomes ready while the artwork and notes can proceed independently.
2. Choose **Save** (⌘S) to store the plan and the remaining graph locally. Choose **Reset**, then **Restore** (⌘R) to return to that snapshot.
3. Finish both uploads and the review. **Publish episode** unlocks after the last of the three. Completing it releases both promotion tasks.

**Undo** (⌘Z) reverts the last board change. A new launch starts with a fresh plan. **Restore** retrieves the latest explicit save.
