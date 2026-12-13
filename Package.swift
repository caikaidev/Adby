// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Adby",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "Adby", targets: ["Adby"])
    ],
    dependencies: [
        // Pin exactly: floating requirements let a routine resolve silently change
        // the terminal's behavior. Bump deliberately and re-run the test suite.
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", exact: "1.99.3")
    ],
    targets: [
        .target(name: "AdbyCore", resources: [.process("Resources")]),
        .target(name: "AdbyAgentKit"),
        .executableTarget(
            name: "Adby",
            dependencies: [
                "AdbyCore",
                "AdbyAgentKit",
                .product(name: "SwiftTerm", package: "SwiftTerm")
            ],
            resources: [.copy("Resources/Fonts"), .copy("Resources/scrcpy")]
        ),
        .testTarget(name: "AdbyCoreTests", dependencies: ["AdbyCore"]),
        .testTarget(name: "AdbyAgentKitTests", dependencies: ["AdbyAgentKit"]),
        .testTarget(name: "AdbyUITests", dependencies: ["Adby", "AdbyCore"])
    ]
)
