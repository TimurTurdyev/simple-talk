import ArgumentParser
import Foundation
import TalkAPI
import TalkCore
import TalkEngine

/// Bundle id приложения: команды записи поднимают его, если оно не запущено.
let appBundleID = "com.timurturdyev.SimpleTalk"

struct Rec: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Запись созвона через приложение (разрешения macOS у него).",
        subcommands: [Start.self, Stop.self, Pause.self, Resume.self, MarkCmd.self, NoteCmd.self, StatusCmd.self, Apps.self],
        defaultSubcommand: StatusCmd.self
    )

    struct Start: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Начать запись: микрофон и звук системы или одного приложения.")
        @Option(help: "Писать звук только этого приложения: часть названия или bundle id (Телемост, zoom, Telegram).")
        var app: String?

        func run() async throws {
            let client = try await appClient()
            printStatus(try await client.post(RecorderStatus.self, "/rec/start", RecStartRequest(app: app)))
        }
    }

    struct Stop: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Остановить и сохранить; запись сразу уходит на расшифровку.")
        @Flag(help: "Сохранить без расшифровки; расшифровать потом: simple-talk retry <id>.")
        var later = false

        func run() async throws {
            let res = try await APIClient().post(RecStopResponse.self, "/rec/stop", RecStopRequest(transcribe: !later))
            if let file = res.file { print("сохранено: \(file)") }
            if let id = res.record { print(later ? "сохранено без расшифровки: \(id)" : "в очереди: \(id)") }
        }
    }

    struct Pause: AsyncParsableCommand {
        func run() async throws { printStatus(try await APIClient().post(RecorderStatus.self, "/rec/pause")) }
    }

    struct Resume: AsyncParsableCommand {
        func run() async throws { printStatus(try await APIClient().post(RecorderStatus.self, "/rec/resume")) }
    }

    struct MarkCmd: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "mark", abstract: "Отметка в текущем месте записи.")
        @Argument var note: [String] = []

        func run() async throws {
            printStatus(try await APIClient().post(RecorderStatus.self, "/rec/mark", MarkRequest(note: note.joined(separator: " "))))
        }
    }

    struct NoteCmd: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "note", abstract: "Пометка в текущем месте записи: потом встанет на поля расшифровки.")
        @Argument var text: [String]

        func run() async throws {
            printStatus(try await APIClient().post(RecorderStatus.self, "/rec/note", NoteRequest(text: text.joined(separator: " "))))
        }
    }

    struct StatusCmd: AsyncParsableCommand {
        static let configuration = CommandConfiguration(commandName: "status", abstract: "Идёт ли запись, время и уровни.")

        func run() async throws {
            printStatus(try await APIClient().get(RecorderStatus.self, "/rec"))
        }
    }

    struct Apps: AsyncParsableCommand {
        static let configuration = CommandConfiguration(abstract: "Приложения, чей звук можно писать отдельно.")

        func run() async throws {
            let client = try await appClient()
            for a in try await client.get([AudioApp].self, "/rec/apps") { print("\(a.name)  (\(a.bundleID))") }
        }
    }
}

func printStatus(_ s: RecorderStatus) {
    let names: [RecorderStatus.State: String] = [.idle: "не пишем", .starting: "запускаю", .recording: "пишем",
                                                 .paused: "пауза", .saving: "сохраняю"]
    var line = "\(names[s.state] ?? s.state.rawValue)"
    if s.state != .idle {
        line += "  \(Format.clock(s.elapsed))  микрофон \(bar(s.mic))  собеседник \(bar(s.system))"
        if !s.app.isEmpty { line += "  (\(s.app))" }
    }
    if let e = s.error { line += "\nошибка: \(e)" }
    print(line)
}

func bar(_ v: Float) -> String {
    let n = Int((min(max(v, 0), 1) * 10).rounded())
    return String(repeating: "#", count: n) + String(repeating: ".", count: 10 - n)
}

/// Клиент к запущенному приложению; если его нет - запускает и ждёт сокет.
func appClient() async throws -> APIClient {
    let client = APIClient()
    if client.available { return client }
    try await Exec.run("open", ["-g", "-b", appBundleID])
    for _ in 0..<50 {
        try await Task.sleep(for: .milliseconds(200))
        if client.available { return client }
    }
    throw APIError(status: 503, message: "приложение SimpleTalk не ответило за 10 с")
}
