// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "ClipPeek",
    platforms: [.macOS(.v14)],
    dependencies: [
        // アプリ内の更新（SPEC 11.7）。更新を入れる部分なので、版を固定し、上げるときは中身を確かめる
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.9.4"),
    ],
    targets: [
        .target(
            name: "ClipPeekCore",
            swiftSettings: [.swiftLanguageMode(.v5), .enableExperimentalFeature("StrictConcurrency"),
                            .enableUpcomingFeature("GlobalActorIsolatedTypesUsability")]
        ),
        .executableTarget(
            name: "ClipPeek",
            dependencies: ["ClipPeekCore", .product(name: "Sparkle", package: "Sparkle")],
            // 状態はメインスレッドだけで触る。裏で動かすものだけに nonisolated を付け、取り違えをコンパイルで見つける
            swiftSettings: [.swiftLanguageMode(.v5), .defaultIsolation(MainActor.self),
                            .enableExperimentalFeature("StrictConcurrency"),
                            .enableUpcomingFeature("GlobalActorIsolatedTypesUsability")],
            linkerSettings: [.linkedFramework("Carbon"),
                             // .app の中の Sparkle.framework を見つけられるようにする
                             .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"])]
        ),
        // ターミナルのコマンド clippeek。大文字と小文字を区別しないディスクで本体の ClipPeek とぶつかるので、
        // 組み立ての間は別の名前にし、build-app.sh で Contents/Helpers/clippeek に置く
        .executableTarget(
            name: "ClipPeekCLI",
            dependencies: ["ClipPeekCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ClipPeekCoreTests",
            dependencies: ["ClipPeekCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        // macOS の部品を本当に呼ばないと確かめられないもの（描画、Vision、画像の変換、ファイルの読み書き）の試験。
        // 普段の履歴やクリップボードに触れない決まりは docs/DEVELOPMENT.md にある
        .testTarget(
            name: "ClipPeekAppTests",
            dependencies: ["ClipPeek", "ClipPeekCore"],
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
    ]
)
