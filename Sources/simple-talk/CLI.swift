import ArgumentParser
import Foundation
import TalkAPI
import TalkCore
import TalkEngine

@main
struct CLI: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "simple-talk",
        abstract: "Расшифровка разговоров на своём компьютере.",
        discussion: "Если приложение SimpleTalk запущено, команды идут через него; расшифровка файла работает и без него.",
        version: TalkAPI.version,
        subcommands: [Transcribe.self, Add.self, List.self, Show.self, Rename.self, Retry.self, Cancel.self, Remove.self,
                      Ask.self, Promises.self, Extract.self, Rec.self, Watch.self, Status.self, Setup.self] + debugOnly,
        defaultSubcommand: Transcribe.self
    )

    static var debugOnly: [ParsableCommand.Type] {
        #if DEBUG
        [Guards.self]
        #else
        []
        #endif
    }
}

#if DEBUG
/// Сверка стражей потока с воркером: по сохранённым выжимкам печатает правило и длину после обрыва.
struct Guards: ParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Стражи потока на сохранённых выжимках JSON.", shouldDisplay: false)

    @Argument(help: "Файлы JSON с summary или parts[].summary.")
    var paths: [String]

    func run() throws {
        struct Part: Decodable { var summary: String }
        struct Saved: Decodable { var summary: String?; var parts: [Part]? }
        for path in paths {
            let saved = try JSONDecoder().decode(Saved.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let texts = saved.parts.map { $0.enumerated().map { ("часть \($0.offset)", $0.element.summary) } } ?? saved.summary.map { [("", $0)] } ?? []
            for (label, text) in texts {
                let s = Array(text.unicodeScalars)
                var ends = Set(stride(from: 64, to: s.count, by: 64))
                for (i, c) in s.enumerated() where c == "\n" { ends.insert(i + 1) }
                ends.insert(s.count)
                var hit: (String, Int)?
                for end in ends.sorted() {
                    let (kept, rule) = StreamGuard.cut(StreamGuard.string(s[..<end]))
                    if let rule {
                        hit = (rule, kept.unicodeScalars.count)
                        break
                    }
                }
                let name = (path as NSString).lastPathComponent
                print("\(name) \(label)| \(hit?.0 ?? "-") \(hit?.1 ?? s.count) \(s.count)")
            }
        }
    }
}
#endif

/// Настройки расшифровки, общие для transcribe и add.
struct SettingsOptions: ParsableArguments {
    @Option(help: "Модели распознавания через запятую, как в настройках приложения.")
    var models = Settings.defaultModels

    @Flag(help: "Левый канал - я, правый - собеседник.")
    var stereo = false

    @Option(help: "Сколько голосов в записи, если известно.")
    var voices = 0

    @Flag(name: .customLong("no-voices"), help: "Не делить по голосам.")
    var noVoices = false

    @Option(help: "Модель помощника для выжимки.")
    var llm = ""

    @Flag(help: "Выжимка: о чём говорили, договорённости, задачи (нужен --llm).")
    var summary = false

    @Option(help: "Имена и термины через запятую.")
    var words = ""

    var settings: Settings {
        Settings(models: models.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }, stereo: stereo,
                 diarize: !noVoices, voices: voices, words: words.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) },
                 llm: llm, summary: summary && !llm.isEmpty)
    }
}

struct Transcribe: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Расшифровать файлы и папки; результат ложится рядом.")

    @Argument(help: "Файлы или папки с записями.")
    var paths: [String]

    @Option(help: "Формат: md, txt, srt, vtt, json, docx.")
    var format: Format = .md

    @Flag(help: "Расшифровать здесь же, даже если приложение запущено.")
    var local = false

    @OptionGroup var options: SettingsOptions

    func run() async throws {
        let calls = Call.group(try Engine.collect(paths).map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        guard !calls.isEmpty else { throw ValidationError("в \(paths.joined(separator: ", ")) нет записей") }
        let client = APIClient()
        if !local && client.available {
            try await viaApp(client, calls)
        } else {
            try await inProcess(calls)
        }
    }

    private func inProcess(_ calls: [Call]) async throws {
        let worker = Worker()
        worker.refresh()
        let tr = Transcriber(worker: worker)
        if !tr.ready {
            err("ставлю модели, один раз")
            try await tr.install { err($0) }
        }
        for call in calls {
            err((call.out as NSString).lastPathComponent)
            let t = try await tr.transcribe(call, options.settings) { showProgress($0) }
            try write(t, call)
        }
    }

    private func viaApp(_ client: APIClient, _ calls: [Call]) async throws {
        var events = try await client.events().makeAsyncIterator()
        let recs = try await client.post([RecordSummary].self, "/records", AddRequest(paths: calls.flatMap(\.files), settings: options.settings))
        var waiting: [String: Call] = [:]
        for call in calls {
            guard let r = recs.first(where: { $0.files == call.files }) else { continue }
            if r.status == .done {
                try await export(client, r.id, call)
            } else {
                waiting[r.id] = call
                if r.status != .queued && r.status != .running {
                    _ = try await client.post(RecordSummary.self, "/records/\(r.id)/retry")
                }
            }
        }
        while !waiting.isEmpty, let e = try await events.next() {
            guard let id = e.id, let call = waiting[id] else { continue }
            switch (e.kind, e.status) {
            case (.progress, _):
                if let p = e.progress { showProgress(p) }
            case (.record, .done?):
                try await export(client, id, call)
                waiting[id] = nil
            case (.record, .failed?), (.record, .canceled?):
                throw APIError(status: 500, message: "\((call.out as NSString).lastPathComponent): \(e.error ?? e.status!.rawValue)")
            default:
                break
            }
        }
    }

    private func export(_ client: APIClient, _ id: String, _ call: Call) async throws {
        let data = try await client.send("GET", "/records/\(id)/export", query: ["format": format.rawValue])
        let out = call.out + "." + format.fileExtension
        try data.write(to: URL(fileURLWithPath: out))
        err("\r-> \(out)          ")
    }

    private func write(_ t: Transcript, _ call: Call) throws {
        let out = call.out + "." + format.fileExtension
        try format.render(t).write(to: URL(fileURLWithPath: out))
        err("\r-> \(out)          ")
    }
}

extension Format: ExpressibleByArgument {}

struct Add: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Поставить записи в очередь приложения.")

    @Argument var paths: [String]
    @OptionGroup var options: SettingsOptions

    func run() async throws {
        let full = paths.map { URL(fileURLWithPath: $0).standardizedFileURL.path }
        let recs = try await APIClient().post([RecordSummary].self, "/records", AddRequest(paths: full, settings: options.settings))
        for r in recs { print("\(r.id)  \(r.status.rawValue)  \(r.title)") }
    }
}

struct List: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Записи в приложении.")

    @Option(help: "Искать в названиях и тексте.")
    var search = ""

    func run() async throws {
        let recs = try await APIClient().get([RecordSummary].self, "/records", query: search.isEmpty ? [:] : ["search": search])
        for r in recs {
            var line = "\(r.id)  \(Format.dateTime(r.recorded))  \(r.status.rawValue.padding(toLength: 8, withPad: " ", startingAt: 0))  "
            line += "\(Format.clock(r.duration).padding(toLength: 8, withPad: " ", startingAt: 0))  \(r.title)"
            if let p = r.progress { line += "  [\(p.stage) \(p.done)/\(p.total)]" }
            if r.missing { line += "  (файл не найден)" }
            print(line)
        }
    }
}

struct Show: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Показать или выгрузить расшифровку.")

    @Argument var id: String
    @Option var format: Format = .md
    @Option(name: .shortAndLong, help: "Записать в файл вместо вывода.")
    var output: String?

    func run() async throws {
        let data = try await APIClient().send("GET", "/records/\(id)/export", query: ["format": format.rawValue])
        if let output {
            try data.write(to: URL(fileURLWithPath: output))
        } else {
            FileHandle.standardOutput.write(data)
        }
    }
}

struct Rename: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Назвать голос: simple-talk rename <id> SPEAKER_0 Глеб.")

    @Argument var id: String
    @Argument var voice: String
    @Argument var name: String

    func run() async throws {
        _ = try await APIClient().send("PATCH", "/records/\(id)", body: PatchRequest(names: [voice: name]))
    }
}

struct Retry: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Расшифровать запись заново.")

    @Argument var id: String
    @OptionGroup var options: SettingsOptions
    @Flag(help: "Взять настройки из флагов, а не прежние.")
    var reset = false

    func run() async throws {
        _ = try await APIClient().post(RecordSummary.self, "/records/\(id)/retry", RetryRequest(settings: reset ? options.settings : nil))
    }
}

struct Cancel: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Снять с очереди или остановить расшифровку.")
    @Argument var id: String

    func run() async throws {
        _ = try await APIClient().post(RecordSummary.self, "/records/\(id)/cancel")
    }
}

struct Remove: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "rm", abstract: "Убрать запись в корзину: через 30 дней она сотрётся, вернуть можно в приложении.")
    @Argument var id: String

    func run() async throws {
        _ = try await APIClient().send("DELETE", "/records/\(id)")
    }
}

struct Ask: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Спросить о своих разговорах: ответ со ссылками на места в записях.")

    @Argument(help: "Вопрос.")
    var question: [String]

    func run() async throws {
        let a = try await APIClient().post(Assistant.Answer.self, "/ask", AskRequest(question: question.joined(separator: " ")))
        print(a.text)
        if !a.cited.isEmpty { print() }
        for n in a.cited {
            let s = a.sources[n - 1]
            print("[\(n)] \(s.title), \(Format.dateTime(s.date)), \(Format.clock(s.passage.start))  simple-talk://open?id=\(s.record)")
        }
    }
}

struct Extract: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        abstract: "Задачи и выжимка из готовой расшифровки JSON тем же кодом, что в приложении: для замера на наборе.")

    @Argument(help: "Файлы расшифровки JSON (simple-talk transcribe --format json или набор для замера).")
    var paths: [String]

    @Option(help: "Модель помощника.")
    var llm = "mlx-community/Qwen3-14B-4bit"

    @Flag(name: .customLong("no-summary"), help: "Только задачи.")
    var noSummary = false

    @Option(help: "Файл GGUF: через сервер GGUF (путь в SIMPLE_TALK_GGUF_SERVER или сборка из tools) вместо воркера.")
    var gguf: String?

    func run() async throws {
        struct Out: Encodable {
            var file: String
            var summary: String?
            var promises: [Promise]
        }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("simple-talk-extract-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records")))
        let server = gguf == nil ? nil : LLMServer(binaries: LLMServer.binaries())
        defer { if let server { Task { await server.shutdown() } } }
        engine.transcriber.llm.value = server
        let llm = gguf ?? llm
        let assistant = Assistant(engine: engine, llm: server, dir: dir.appendingPathComponent("index")) { llm }
        for path in paths {
            let t = try JSONDecoder.iso.decode(Transcript.self, from: Data(contentsOf: URL(fileURLWithPath: path)))
            let name = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
            let promises = try await assistant.findPromises(t.segments, record: name, llm: llm)
            let summary = noSummary ? nil : try await assistant.writeSummary(t, llm: llm)
            print(String(decoding: try JSONEncoder.iso.encode(Out(file: path, summary: summary, promises: promises)), as: UTF8.self))
            fflush(stdout)
        }
    }
}

struct Promises: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Обещания и задачи из разговоров.")

    @Flag(help: "Показать и выполненные.")
    var all = false

    func run() async throws {
        let items = try await APIClient().get([PromiseItem].self, "/promises", query: all ? [:] : ["open": "1"])
        for i in items {
            let p = i.promise
            var line = (p.done ? "[x] " : "[ ] ") + (p.who.isEmpty ? "" : p.who + ": ") + p.what
            if !p.dueWords.isEmpty { line += " (\(p.dueWords))" }
            print(line + "  - \(i.title), \(Format.date(i.date)), \(Format.clock(p.at))")
        }
    }
}

struct Watch: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "События приложения вживую, по строке JSON.")

    func run() async throws {
        for try await e in try await APIClient().events() {
            print(String(decoding: try Wire.encoder.encode(e), as: UTF8.self))
            fflush(stdout)
        }
    }
}

struct Status: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Готовность: модели, программы, приложение.")

    func run() async throws {
        let client = APIClient()
        print("приложение: \(client.available ? "запущено" : "не запущено")")
        let tr = Transcriber()
        print("модели: \(tr.ready ? "готовы" : "не поставлены (simple-talk setup)")")
        let miss = tr.missingTools
        print("программы: \(miss.isEmpty ? "все есть" : "нет \(miss.joined(separator: ", "))")")
        if !Worker.appleSilicon { print("не Apple Silicon: голоса, выжимка и запасная модель недоступны") }
    }
}

struct Setup: AsyncParsableCommand {
    static let configuration = CommandConfiguration(abstract: "Скачать модели распознавания (один раз).")

    func run() async throws {
        try await Transcriber().install { print($0) }
    }
}

func err(_ s: String) {
    FileHandle.standardError.write(Data((s + "\n").utf8))
}

func showProgress(_ p: JobProgress) {
    let line = p.total > 0 ? "\r\(p.stage) \(p.done)/\(p.total)   " : "\r\(p.stage)...      "
    FileHandle.standardError.write(Data(line.utf8))
}
