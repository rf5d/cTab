// swift-tools-version:5.9
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "cTab",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "cTab", path: "Sources/cTab")
    ]
)
