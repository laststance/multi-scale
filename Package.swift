// swift-tools-version: 6.0
import PackageDescription

// multi-scale: per-app zoom for native Mac apps.
//
// The package has no third-party dependency on purpose (design decision R14):
// everything that runs with Accessibility and Screen Recording is in this
// repository.
let package = Package(
  name: "multi-scale",
  defaultLocalization: "en",
  platforms: [.macOS(.v14)],
  products: [
    .executable(name: "multi-scale", targets: ["MultiScaleApp"]),
    .executable(name: "multi-scale-keeper", targets: ["Keeper"]),
    .executable(name: "multi-scale-fixture", targets: ["FixtureApp"]),
    .executable(name: "multi-scale-gates", targets: ["Gates"]),
    .library(name: "MultiScaleCore", targets: ["MultiScaleCore"]),
  ],
  targets: [
    // Declarations of Apple private API. Only the app and the keeper import it.
    .target(
      name: "CPrivateAPI",
      path: "Sources/CPrivateAPI",
      publicHeadersPath: "include"
    ),
    // Pure logic: no AppKit, no Accessibility, no ScreenCaptureKit.
    // Everything here runs in `swift test` without permissions.
    .target(
      name: "MultiScaleCore",
      path: "Sources/MultiScaleCore",
      resources: [.process("Resources/Localizable.xcstrings")],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // The menu bar agent, the command-line client and restore-only mode.
    .executableTarget(
      name: "MultiScaleApp",
      dependencies: ["MultiScaleCore", "CPrivateAPI"],
      path: "Sources/MultiScaleApp",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // The small process that holds the virtual displays and outlives the agent.
    .executableTarget(
      name: "Keeper",
      dependencies: ["MultiScaleCore", "CPrivateAPI"],
      path: "Sources/Keeper",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // A window that logs what it receives. Live gates touch only this app.
    .executableTarget(
      name: "FixtureApp",
      path: "Sources/FixtureApp",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // The live gates: they drive the product through its own command line.
    .executableTarget(
      name: "Gates",
      dependencies: ["MultiScaleCore"],
      path: "Sources/Gates",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .testTarget(
      name: "MultiScaleCoreTests",
      dependencies: ["MultiScaleCore", "MultiScaleApp"],
      path: "Tests/MultiScaleCoreTests",
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
  ]
)
