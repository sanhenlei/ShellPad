// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "ShellPad",
    platforms: [.macOS(.v14)],
    dependencies: [
        // 终端模拟视图（ANSI 解析/渲染/回滚/查找全内置），MIT
        .package(url: "https://github.com/migueldeicaza/SwiftTerm.git", from: "1.99.0"),
        // Markdown 渲染（笔记预览）
        .package(url: "https://github.com/gonzalezreal/swift-markdown-ui", from: "2.4.0"),
        // GFM 解析器（已随 swift-markdown-ui 锁定在 Package.resolved 中）
        .package(url: "https://github.com/swiftlang/swift-cmark", from: "0.4.0"),
    ],
    targets: [
        // 纯逻辑层：资料库兼容、插值、监控解析、本地文件后端（可单测）
        .target(
            name: "ShellPadCore",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .executableTarget(
            name: "ShellPad",
            dependencies: [
                "ShellPadCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
                .product(name: "MarkdownUI", package: "swift-markdown-ui"),
                .product(name: "cmark-gfm", package: "swift-cmark"),
                .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ShellPadCoreTests",
            dependencies: ["ShellPadCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ShellPadViewTests",
            dependencies: [
                "ShellPad",
                "ShellPadCore",
                .product(name: "SwiftTerm", package: "SwiftTerm"),
            ],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
