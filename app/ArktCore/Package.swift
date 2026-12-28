// swift-tools-version: 6.0
import PackageDescription

let package = Package(
  name: "ArktCore",
  platforms: [.macOS(.v15)],
  products: [
    .library(name: "SidebarModel", targets: ["SidebarModel"]),
    .library(name: "ArcImport", targets: ["ArcImport"]),
    .library(name: "Persistence", targets: ["Persistence"]),
    .library(name: "Archive", targets: ["Archive"]),
    .library(name: "Boosts", targets: ["Boosts"]),
    .library(name: "CoreTestSupport", targets: ["CoreTestSupport"]),
  ],
  dependencies: [
    // Exact pin: the on-disk format is user data. Upgrade only in a dedicated, reviewed commit.
    .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.11.1"),
  ],
  targets: [
    .target(name: "SidebarModel"),
    .target(name: "ArcImport", dependencies: ["SidebarModel", "Archive"]),
    .target(name: "CoreTestSupport", dependencies: ["SidebarModel", "Archive", "ArcImport"]),
    .target(
      name: "Persistence",
      dependencies: ["SidebarModel", "Archive", "ArcImport", "Boosts", .product(name: "GRDB", package: "GRDB.swift")]
    ),
    // The user's changes to sites (#645): data only.
    .target(name: "Boosts"),
    .target(name: "Archive", dependencies: ["SidebarModel"]),
    .executableTarget(name: "arkt-import-check", dependencies: ["ArcImport"]),
    // Writes a FakeChromiumProfile into a new folder for the engine import smoke (#517). Invented data only.
    .executableTarget(name: "arkt-make-import-fixture", dependencies: ["CoreTestSupport"]),
    .target(name: "ArcProbe", dependencies: ["ArcImport"]),
    .executableTarget(name: "arkt-arc-probe", dependencies: ["ArcProbe"]),
    .testTarget(
      name: "SidebarModelTests",
      dependencies: ["SidebarModel", "CoreTestSupport"],
      resources: [.copy("Fixtures")]
    ),
    .testTarget(
      name: "ArcImportTests",
      dependencies: ["ArcImport", "SidebarModel", "Archive", "CoreTestSupport"],
      resources: [.copy("Fixtures")]
    ),
    .testTarget(name: "ArcProbeTests", dependencies: ["ArcProbe"]),
    .testTarget(
      name: "PersistenceTests",
      dependencies: [
        "Persistence", "SidebarModel", "Archive", "ArcImport", "Boosts", "CoreTestSupport",
        .product(name: "GRDB", package: "GRDB.swift"),
      ]
    ),
    .testTarget(name: "BoostsTests", dependencies: ["Boosts"]),
    .testTarget(name: "ArchiveTests", dependencies: ["Archive", "SidebarModel"]),
  ]
)
