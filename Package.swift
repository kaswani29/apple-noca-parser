// swift-tools-version: 6.0
import PackageDescription

// The standalone Command Line Tools lack FoundationModelsMacros and pass
// Testing.framework as a library search path instead of a framework path.
let standalone = Context.environment["SDKROOT"]?.contains("/CommandLineTools/") == true
let frameworks = "/Library/Developer/CommandLineTools/Library/Developer/Frameworks"

let package = Package(
    name: "apple-noca-parser",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "AppleNocaParserCore", targets: ["AppleNocaParserCore"]),
        .executable(name: "apple-noca-parser", targets: ["apple-noca-parser"]),
    ],
    targets: [
        .target(
            name: "AppleNocaParserCore",
            swiftSettings: standalone ? [.define("NO_FM_MACROS")] : []
        ),
        .executableTarget(name: "apple-noca-parser", dependencies: ["AppleNocaParserCore"]),
        .testTarget(
            name: "AppleNocaParserTests", dependencies: ["AppleNocaParserCore"],
            swiftSettings: standalone ? [.unsafeFlags(["-F", frameworks])] : [],
            linkerSettings: standalone ? [.unsafeFlags(["-F", frameworks, "-Xlinker", "-rpath", "-Xlinker", frameworks,
                "-Xlinker", "-rpath", "-Xlinker", frameworks + "/../usr/lib"])] : []
        ),
    ]
)
