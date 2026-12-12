// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "TWSBatteryBar",
    platforms: [.macOS(.v13)],
    targets: [
        .target(
            name: "TWSCore",
            path: "Sources/TWSCore"
        ),
        .target(
            name: "OppoBudsProtocol",
            dependencies: ["TWSCore"],
            path: "Sources/OppoBudsProtocol"
        ),
        .target(
            name: "XiaomiBudsProtocol",
            dependencies: ["TWSCore"],
            path: "Sources/XiaomiBudsProtocol"
        ),
        .executableTarget(
            name: "TWSBatteryBar",
            dependencies: ["TWSCore", "OppoBudsProtocol", "XiaomiBudsProtocol"],
            path: "Sources/TWSBatteryBar",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("CoreBluetooth"),
                .linkedFramework("IOBluetooth"),
                .linkedFramework("IOKit"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "TWSCoreTests",
            dependencies: ["TWSCore"],
            path: "Tests/TWSCoreTests"
        ),
        .testTarget(
            name: "OppoBudsProtocolTests",
            dependencies: ["OppoBudsProtocol", "TWSCore"],
            path: "Tests/OppoBudsProtocolTests"
        ),
        .testTarget(
            name: "XiaomiBudsProtocolTests",
            dependencies: ["XiaomiBudsProtocol", "TWSCore"],
            path: "Tests/XiaomiBudsProtocolTests"
        ),
    ]
)
