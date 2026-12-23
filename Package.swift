// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ActionFlow",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ActionFlowCore", targets: ["ActionFlowCore"]),
        .executable(name: "ActionFlow", targets: ["ActionFlowApp"]),
        .executable(name: "actionflow-cli", targets: ["ActionFlowCLI"])
    ],
    targets: [
        // Rules, validation, scheduling and files. Foundation only.
        .target(name: "ActionFlowCore"),
        // Everything that observes or changes the Mac. No interface and no translations.
        .target(name: "ActionFlowRuntime", dependencies: ["ActionFlowCore"]),
        .target(name: "ActionFlowUI", dependencies: ["ActionFlowCore", "ActionFlowRuntime"],
                resources: [.process("Resources")]),
        .executableTarget(name: "ActionFlowApp", dependencies: ["ActionFlowUI"], exclude: ["Resources"]),
        .executableTarget(name: "ActionFlowCLI", dependencies: ["ActionFlowCore"]),
        .testTarget(name: "ActionFlowCoreTests", dependencies: ["ActionFlowCore"]),
        .testTarget(name: "ActionFlowRuntimeTests", dependencies: ["ActionFlowRuntime"]),
        .testTarget(name: "ActionFlowUITests", dependencies: ["ActionFlowUI"])
    ],
    swiftLanguageModes: [.v6]
)
