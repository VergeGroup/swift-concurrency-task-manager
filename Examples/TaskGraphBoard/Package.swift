// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "TaskGraphBoard",
  platforms: [.macOS(.v14)],
  dependencies: [.package(name: "TaskGraphPackage", path: "../..")],
  targets: [
    .executableTarget(
      name: "TaskGraphBoard",
      dependencies: [.product(name: "TaskGraph", package: "TaskGraphPackage")]
    ),
    .testTarget(
      name: "TaskGraphBoardTests",
      dependencies: ["TaskGraphBoard", .product(name: "TaskGraph", package: "TaskGraphPackage")]
    )
  ]
)
