// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

let package = Package(
  name: "swift-concurrency-task-manager",
  platforms: [
    .macOS(.v13),
    .iOS(.v16),
    .tvOS(.v16),
    .watchOS(.v10)
  ],
  products: [
    // Products define the executables and libraries a package produces, making them visible to other packages.
    .library(name: "TaskGraph", targets: ["TaskGraph"]),
    .library(
      name: "ConcurrencyTaskManager",
      targets: ["ConcurrencyTaskManager"]
    )
  ],
  targets: [
    .target(name: "TaskGraph"),
    .testTarget(name: "TaskGraphTests", dependencies: ["TaskGraph"]),
    .target(name: "ConcurrencyTaskManager"),
    .testTarget(
      name: "ConcurrencyTaskManagerTests",
      dependencies: ["ConcurrencyTaskManager"]
    ),
  ],
  swiftLanguageModes: [.v6]
)
