// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Moco",
    platforms: [.macOS(.v14), .iOS(.v17)],
    products: [
        .library(name: "MocoKit", targets: ["MocoKit"]),
        .executable(name: "Moco", targets: ["MocoApp"]),
    ],
    targets: [
        .target(name: "MocoKit"),
        .executableTarget(
            name: "MocoApp",
            dependencies: ["MocoKit"],
            exclude: ["Info.plist"],
            resources: [.copy("Resources/AppIcon.icns")],     // Dock icon; source in Design/icons
            linkerSettings: [
                // Embeds Info.plist in the binary so camera and Bluetooth permission prompts work
                // when the app is started with `swift run`, without an .app bundle.
                .unsafeFlags(["-Xlinker", "-sectcreate", "-Xlinker", "__TEXT", "-Xlinker", "__info_plist",
                              "-Xlinker", "Sources/MocoApp/Info.plist"]),
            ]
        ),
        .testTarget(name: "MocoKitTests", dependencies: ["MocoKit"]),
    ]
)
