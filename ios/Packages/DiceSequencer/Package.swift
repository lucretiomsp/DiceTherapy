// swift-tools-version:5.9
// The sequencer (Swift port of the web app's js/sequencer, js/theory, js/data, js/core/util.js) and
// the flat pattern the real-time kernel plays. A package so `swift test` runs on the Mac.
import PackageDescription

let package = Package(
    name: "DiceSequencer",
    platforms: [.iOS(.v16), .macOS(.v13)],
    products: [
        .library(name: "DiceSequencer", targets: ["DiceSequencer"]),
    ],
    targets: [
        // Plain C: the pattern struct shared with the C++ kernel.
        .target(name: "DTPattern"),
        .target(name: "DiceSequencer", dependencies: ["DTPattern"]),
        .testTarget(
            name: "DiceSequencerTests",
            dependencies: ["DiceSequencer"],
            resources: [.copy("Resources/golden.json")]
        ),
    ]
)
