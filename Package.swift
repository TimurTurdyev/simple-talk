// swift-tools-version: 6.2
import PackageDescription

var dependencies: [Package.Dependency] = [.package(url: "https://github.com/apple/swift-argument-parser", from: "1.6.0")]
var products: [Product] = [.executable(name: "talk-win", targets: ["talk-win"])]
var core: [Target.Dependency] = []
var engine: [Target.Dependency] = ["TalkCore", "TalkModels"]
var api: [Target.Dependency] = ["TalkCore", "TalkEngine"]
var signing: [Target.Dependency] = ["TalkCore"]
var targets: [Target] = []

#if os(macOS)
// Окно, запись созвонов и команда simple-talk только на Маке: SwiftUI, AVFoundation.
products += [
    .executable(name: "SimpleTalk", targets: ["SimpleTalk"]),
    .executable(name: "simple-talk", targets: ["simple-talk"]),
]
targets += [
    .target(name: "TalkRecorder", dependencies: ["TalkCore", "TalkEngine", "TalkAPI"]),
    .executableTarget(name: "SimpleTalk", dependencies: ["TalkCore", "TalkEngine", "TalkRecorder", "TalkAPI"]),
    .executableTarget(
        name: "simple-talk",
        dependencies: ["TalkCore", "TalkEngine", "TalkAPI", .product(name: "ArgumentParser", package: "swift-argument-parser")]
    ),
    .testTarget(name: "TalkRecorderTests", dependencies: ["TalkRecorder"]),
]
#else
// Нет CryptoKit и системного SQLite с FTS5: swift-crypto (то же API) и своя сборка SQLite (scripts/sqlite.ps1).
dependencies.append(.package(url: "https://github.com/apple/swift-crypto", from: "3.0.0"))
core.append(.product(name: "Crypto", package: "swift-crypto"))
signing.append(.product(name: "Crypto", package: "swift-crypto"))
engine += [.product(name: "Crypto", package: "swift-crypto"), "CSQLite"]
targets.append(.target(name: "CSQLite", cSettings: [.define("SQLITE_ENABLE_FTS5"), .define("SQLITE_DQS", to: "0"),
                                                       .define("SQLITE_OMIT_LOAD_EXTENSION")]))
// Приём с телефона без Network.framework: SHA256 из swift-crypto и объявление в сети через DNS-SD Windows.
api += [.product(name: "Crypto", package: "swift-crypto"), "CDNSSD"]
targets.append(.target(name: "CDNSSD", linkerSettings: [.linkedLibrary("dnsapi", .when(platforms: [.windows]))]))
// Запись созвона на Windows: микрофон и петля звука системы через WASAPI; на Linux пока заглушка.
targets += [
    .target(name: "CWasapi", linkerSettings: [.linkedLibrary("ole32", .when(platforms: [.windows])),
                                              .linkedLibrary("version", .when(platforms: [.windows])),
                                              .linkedLibrary("mmdevapi", .when(platforms: [.windows]))]),
    .target(name: "TalkRecorder", dependencies: ["TalkCore", "TalkEngine", "TalkAPI",
                                                 .target(name: "CWasapi", condition: .when(platforms: [.windows]))]),
]
#endif

// Модели в движке через ONNX Runtime: библиотеку и заголовки кладёт scripts/onnxruntime.sh в vendor/onnxruntime.
let ort = Context.packageDirectory + "/vendor/onnxruntime/lib"
targets += [
    .target(name: "COnnxRuntime", linkerSettings: [
        .unsafeFlags(["-L", ort, "-Xlinker", "-rpath", "-Xlinker", ort], .when(platforms: [.macOS, .linux])),
        .unsafeFlags(["-L", ort], .when(platforms: [.windows])),
    ]),
    .target(name: "TalkModels", dependencies: ["COnnxRuntime"]),
    .executableTarget(name: "talk-models", dependencies: ["TalkModels"]),
    .testTarget(name: "TalkModelsTests", dependencies: ["TalkModels"]),
]

targets += [
    .target(name: "TalkCore", dependencies: core),
    .target(name: "TalkEngine", dependencies: engine),
    .target(name: "TalkAPI", dependencies: api),
    // Программа для Windows: движок, API на 127.0.0.1 и веб-интерфейс в окне.
    // В выпускной сборке без окна консоли; main остаётся точкой входа.
    .executableTarget(name: "talk-win", dependencies: ["TalkCore", "TalkEngine", "TalkAPI", "TalkRecorder"],
                      linkerSettings: [.unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"],
                                                    .when(platforms: [.windows], configuration: .release))]),
    // Подпись архивов обновления при выпуске (scripts/release.sh).
    .executableTarget(name: "update-sign", dependencies: signing),
    .testTarget(name: "TalkCoreTests", dependencies: signing),
    .testTarget(name: "TalkEngineTests", dependencies: ["TalkEngine"]),
    .testTarget(name: "TalkAPITests", dependencies: ["TalkAPI"]),
]

let package = Package(
    name: "simple-talk",
    platforms: [.macOS(.v15)],
    products: products,
    dependencies: dependencies,
    targets: targets
)
