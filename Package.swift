// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "DriveCloner",
    platforms: [.macOS(.v13)],
    products: [
        .executable(name: "DriveCloner", targets: ["DriveCloner"]),
        .executable(name: "clonehelper", targets: ["clonehelper"]),
    ],
    targets: [
        .executableTarget(name: "DriveCloner", path: "Sources/DriveCloner"),
        .executableTarget(name: "clonehelper", path: "Sources/clonehelper"),
        .executableTarget(name: "qemulaunch", path: "Sources/qemulaunch"),
    ]
)
