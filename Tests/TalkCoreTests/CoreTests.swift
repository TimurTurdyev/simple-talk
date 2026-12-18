import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import Testing
@testable import TalkCore

@Suite struct VoteTests {
    @Test func majorityFixesPivot() {
        let (text, unsure) = Vote.join(Vote.words([
            "Ну ты знаешь, где октябрьский камиссариат?",
            "ну ты знаешь где октябрьский комиссариат",
            "ну ты знаешь где октябрьский комиссариат",
        ]))
        #expect(text == "Ну ты знаешь, где октябрьский комиссариат")
        #expect(unsure.isEmpty)
    }

    @Test func insertionsAndDeletions() {
        // Пропущенное опорой слово вставляется, если его слышали обе другие; лишнее слово опоры убирается.
        let (text, _) = Vote.join(Vote.words([
            "через время их эээ просто невозможно",
            "через некоторое время их просто невозможно",
            "через некоторое время их просто невозможно найти",
        ]))
        #expect(text == "через некоторое время их просто невозможно")
    }

    @Test func tieMarksUnsure() {
        let (text, unsure) = Vote.join(Vote.words(["позвони в пятницу", "позвони в среду", "позвони в субботу"]))
        #expect(text == "позвони в пятницу")
        #expect(unsure == ["пятницу / среду / субботу"])
    }
}

@Suite struct EchoTests {
    @Test func dropsSpeakerEchoKeepsInterruption() {
        let got = Echo.drop([
            Seg(start: 0, end: 3, speaker: "собеседник", text: "Привет, как дела у тебя?"),
            Seg(start: 0.2, end: 3, speaker: "я", text: "привет как дела"),
            Seg(start: 3.5, end: 5, speaker: "я", text: "Нормально, а у тебя?"),
            Seg(start: 4, end: 5, speaker: "собеседник", text: "угу"),
        ])
        #expect(got.count == 3)
        #expect(got[0].speaker == "собеседник")
        #expect(got[1].text == "Нормально, а у тебя?")
    }

    @Test func singleTrackUntouched() {
        let mono = [Seg(start: 0, end: 1, text: "да"), Seg(start: 0, end: 1, text: "да")]
        #expect(Echo.drop(mono).count == 2)
    }
}

@Suite struct NameTests {
    @Test func parse() throws {
        let m = try #require(Meta(path: "/x/2026-10-19_16-10-24_out_+79000000001_part2_incomplete.ogg"))
        #expect(m.direction == "out" && m.number == "+79000000001" && m.part == 2 && m.incomplete)
        #expect(m.stamp == "2026-10-19_16-10-24")
        let contact = try #require(Meta(path: "2026-10-19_16-02-47_in_Мама.ogg"))
        #expect(contact.number == "Мама" && contact.part == 1 && !contact.incomplete)
        for name in ["call-test.m4a", "2026-10-19_out_+7999.ogg", "2026-10-19_16-02-47_up_+7999.ogg"] {
            #expect(Meta(path: name) == nil, "\(name) не из Simple Record")
        }
    }

    @Test func group() {
        let calls = Call.group([
            "/c/2026-10-19_16-10-24_out_+7999_part2.ogg",
            "/c/call-test.m4a",
            "/c/2026-10-19_16-10-24_out_+7999_part3_incomplete.ogg",
            "/c/2026-10-19_16-10-24_out_+7999.ogg",
            "/c/2026-10-19_16-10-24_in_+7999.ogg",
            "/d/2026-10-19_16-10-24_out_+7999.ogg",
        ])
        #expect(calls.count == 4)
        #expect(calls[0].files == [
            "/c/2026-10-19_16-10-24_out_+7999.ogg",
            "/c/2026-10-19_16-10-24_out_+7999_part2.ogg",
            "/c/2026-10-19_16-10-24_out_+7999_part3_incomplete.ogg",
        ])
        #expect(calls[0].meta?.incomplete == true)
        #expect(calls[0].out == "/c/2026-10-19_16-10-24_out_+7999")
        #expect(calls[1].out == "/c/call-test" && calls[1].files.count == 1 && calls[1].meta == nil)
        #expect(calls[2].meta?.direction == "in")
        #expect(calls[3].out == "/d/2026-10-19_16-10-24_out_+7999")
    }

    /// Звонок мессенджера: без номера и направления; части могут начинаться не с первой.
    @Test func messengerCall() throws {
        let m = try #require(Meta(path: "/c/2026-10-27_15-27-03_call_unknown.ogg"))
        #expect(m.direction == "call" && m.number.isEmpty && m.isCall)
        let calls = Call.group(["/c/2026-10-27_15-27-03_call_unknown_part4.ogg", "/c/2026-10-27_15-27-03_call_unknown_part2.ogg"])
        #expect(calls.count == 1 && calls[0].title == "Звонок")
        #expect(calls[0].files == ["/c/2026-10-27_15-27-03_call_unknown_part2.ogg", "/c/2026-10-27_15-27-03_call_unknown_part4.ogg"])
        #expect(calls[0].out == "/c/2026-10-27_15-27-03_call_unknown")
    }
}

@Suite struct RenderTests {
    @Test func replies() {
        let got = Format.replies([
            Seg(start: 0, end: 2, speaker: "я", text: "Алло."),
            Seg(start: 2.5, end: 4, speaker: "я", text: "Слышно?", unsure: ["слышно"]),
            Seg(start: 4.2, end: 5, speaker: "собеседник", text: "Да."),
            Seg(start: 5.1, end: 5.3, speaker: "собеседник", text: "  "),
            Seg(start: 9, end: 10, speaker: "собеседник", text: "Ты тут?"),
        ])
        #expect(got.count == 3)
        #expect(got[0].text == "Алло. Слышно?" && got[0].end == 4 && got[0].unsure.count == 1)
        #expect(got[0].first == 0 && got[0].last == 1)
        #expect(got[2].start == 9 && got[2].first == 4)
    }

    @Test func subtitles() throws {
        let t = Transcript(segments: [Seg(start: 3661.5, end: 3662.0005, speaker: "я", text: "Да."), Seg(start: 1, end: 2, text: "")])
        let srt = String(decoding: try Format.srt.render(t), as: UTF8.self)
        #expect(srt == "1\n01:01:01,500 --> 01:01:02,001\nя: Да.\n\n")
        let vtt = String(decoding: try Format.vtt.render(t), as: UTF8.self)
        #expect(vtt.hasPrefix("WEBVTT\n\n01:01:01.500 --> 01:01:02.001\n"))
    }

    @Test func docxOpensAndKeepsText() throws {
        let t = Transcript(title: "Звонок <Глеб & Ко>", summary: "## Коротко\n- счёт до пятницы", segments: [
            Seg(start: 0, end: 2, speaker: "я", text: "Цена 5 < 7?", unsure: ["5"]),
        ])
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".docx")
        try Format.docx.render(t).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }

        // Архив читает системная программа: так проверяется, что zip настоящий, а не только наш.
        let unzip = Process()
        #if os(Windows)
        unzip.executableURL = URL(fileURLWithPath: #"C:\Windows\System32\tar.exe"#)
        unzip.arguments = ["-xOf", file.path, "word/document.xml"]
        #else
        unzip.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        unzip.arguments = ["-p", file.path, "word/document.xml"]
        #endif
        let pipe = Pipe()
        unzip.standardOutput = pipe
        try unzip.run()
        let xml = pipe.fileHandleForReading.readDataToEndOfFile()
        unzip.waitUntilExit()
        #expect(unzip.terminationStatus == 0)

        final class Collect: NSObject, XMLParserDelegate {
            var text = ""
            func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
        }
        let collect = Collect()
        let parser = XMLParser(data: xml)
        parser.delegate = collect
        #expect(parser.parse(), "document.xml не разбирается")
        for want in ["Звонок <Глеб & Ко>", "• счёт до пятницы", "я: ", "Цена 5 < 7? [?]"] {
            #expect(collect.text.contains(want), "нет \(want)")
        }
    }
}

@Suite struct VoicesTests {
    /// Вектор со сходством s к base; остаток уходит в свою ось axis, чтобы такие векторы не были похожи друг на друга.
    func near(_ base: [Float], _ s: Float, axis: Int) -> [Float] {
        var v = base.map { $0 * s }
        v[axis] = (1 - s * s).squareRoot()
        return v
    }

    let a: [Float] = { var v = [Float](repeating: 0, count: 8); v[0] = 1; return v }()
    let b: [Float] = { var v = [Float](repeating: 0, count: 8); v[1] = 1; return v }()

    @Test func mergesSplitVoiceButKeepsStranger() {
        let prints = ["голос 1": a, "голос 2": b, "голос 3": near(a, 0.8, axis: 2), "голос 4": near(b, 0.65, axis: 3), "голос 5": near(a, 0.3, axis: 4)]
        let talk = ["голос 1": 900.0, "голос 2": 700, "голос 3": 300, "голос 4": 20, "голос 5": 30]
        let m = Voices.merges(prints: prints, talk: talk)
        #expect(m == ["голос 3": "голос 1", "голос 4": "голос 2"], "похожий - склеен, мелкий и похожий - склеен, чужой - нет")
    }

    @Test func relabelRenumbersByAppearance() {
        let segs = [Seg(start: 0, end: 1, speaker: "голос 2", text: "а"), Seg(start: 1, end: 2, speaker: "голос 3", text: "б"),
                    Seg(start: 2, end: 3, speaker: "голос 1", text: "в")]
        let (out, renamed) = Voices.relabel(segs, merges: ["голос 3": "голос 2"])
        #expect(out.map(\.speaker) == ["голос 1", "голос 1", "голос 2"])
        #expect(renamed["голос 3"] == "голос 1" && renamed["голос 1"] == "голос 2")
    }

    @Test func recognizeGivesEachPersonOnce() {
        let book = ["Глеб": [a], "Дарья": [b]]
        let got = Voices.recognize(prints: ["голос 1": near(a, 0.85, axis: 2), "голос 2": near(a, 0.7, axis: 3), "голос 3": near(b, 0.3, axis: 4)], book: book)
        #expect(got == ["голос 1": "Глеб"], "Глеб - тому, кто похож сильнее; непохожий не подписан")
    }
}

@Suite struct AssistantTests {
    @Test func passagesOverlapByOneReply() {
        let words = String(repeating: "слово ", count: 20)
        var segs: [Seg] = []
        for i in 0..<6 {
            let start = Double(i) * 10
            segs.append(Seg(start: start, end: start + 5, speaker: i % 2 == 0 ? "я" : "Глеб", text: words))
        }
        let t = Transcript(segments: segs)
        let p = Passage.make(t, maxChars: 400)
        #expect(p.count == 3)
        #expect(p[0].start == 0 && p[1].start == 20 && p[2].start == 40, "следующий отрывок начинается с последней реплики предыдущего")
        #expect(p[0].text.hasPrefix("я: слово") && p[0].text.contains("\nГлеб: "))
    }

    @Test func citationsInOrder() {
        #expect(Prompts.citations("Счёт до пятницы [2]. Сумма 40 тысяч [1, 3], ещё раз [2][4].") == [2, 1, 3, 4])
        #expect(Prompts.citations("В записях этого нет").isEmpty)
    }

    @Test func promisesFromChattyAnswer() {
        let answer = """
        Вот что нашёл:
        ```json
        [{"who": "я", "what": "прислать счёт", "when": "до пятницы", "time": "12:30"},
         {"who": "Глеб", "what": "", "when": ""},
         {"who": "Глеб", "what": "перезвонить", "time": "1:02:03"},
         {"who": "Глеб", "what": "сделать", "time": "1:03:00"},
         {"who": "я", "what": "купить на рынке", "items": ["Яйца", " Хлеб "], "time": "1:04:00"},
         {"who": "голос 2", "what": "сделать так, чтобы дата не уходила из калькулятора", "time": "51:23"},
         {"who": "Голос 2", "what": "поправить, чтобы дата не уходила из калькулятора", "time": "51:25"}]
        ```
        """
        let p = Prompts.parsePromises(answer, record: "r1")
        #expect(p.count == 4, "пустое и расплывчатое выкинуто, одно дело дважды - один раз")
        #expect(p[2].items == ["Яйца", "Хлеб"] && p[2].full == "купить на рынке: Яйца, Хлеб")
        #expect(p[0] == Promise(id: "r1-0", who: "я", what: "прислать счёт", due: "до пятницы", at: 750))
        #expect(p[1].at == 3723 && p[1].due == "")
        #expect(Prompts.parsePromises("обещаний нет", record: "r1").isEmpty)
    }

    @Test func verdictKeepsOnlyClearYes() {
        let yes = Prompts.parseVerdict("Ответ:\n```json\n{\"commitment\": \"Да\", \"who\": \" голос 2 \"}\n```")
        #expect(yes?.keep == true && yes?.who == "голос 2")
        #expect(Prompts.parseVerdict("{\"commitment\": \"нет\", \"who\": \"я\"}")?.keep == false)
        #expect(Prompts.parseVerdict("{\"commitment\": \"да\"}")?.who == "", "исполнитель остаётся прежним")
        #expect(Prompts.parseVerdict("да, это дело") == nil, "без JSON задачу не оставляем")
    }

    /// Места для вопроса "сделано ли": редкое общее слово важнее частого, места не жмутся друг к другу.
    @Test func doneSpotsAndGeneralQuotes() {
        let segs = [
            Seg(start: 0, end: 5, speaker: "голос 1", text: "По гарантии смотрим экран гарантии."),
            Seg(start: 10, end: 15, speaker: "голос 2", text: "Мониторинг статусов в старом проде уже работает."),
            Seg(start: 20, end: 25, speaker: "голос 1", text: "Статусов там много, гарантии тоже."),
            Seg(start: 100, end: 105, speaker: "голос 2", text: "Гарантия по статусам потом."),
            Seg(start: 130, end: 135, speaker: "голос 1", text: "Про гарантию всё."),
        ]
        let p = Promise(id: "a-0", who: "я", what: "сделать мониторинг статусов гарантии в старом проде")
        #expect(Prompts.doneSpots(Format.replies(segs), p) == [10, 100], "20 с - ближе 45 к первому месту")
        let general = Prompts.generalQuotes([("a", "можно считать, что готово"), ("b", "В принципе можно считать, что готово"),
                                             ("c", "мониторинг уже работает"), ("a", "можно считать готово")])
        #expect(general == [0, 1, 3], "одна фраза на два дела - общая")
        #expect(Prompts.parseDone("{\"done\": \"Да\", \"quote\": \" уже работает \"}")! == (true, "уже работает"))
    }

    /// Фраза для разбора: предложение с общими словами дела, даже если место указывает на соседнее "да".
    @Test func evidenceFindsTheSentence() {
        let segs = [
            Seg(start: 0, end: 6, speaker: "я", text: "Привет. Слушай, скинь мне карту склада, пожалуйста. А то не найду."),
            Seg(start: 7, end: 8, speaker: "собеседник", text: "Да, скину."),
            Seg(start: 60, end: 64, speaker: "я", text: "Карту склада в другой раз посмотрим."),
        ]
        let p = Promise(id: "a-0", who: "собеседник", what: "скинуть карту склада", at: 7)
        let e = Prompts.evidence(Format.replies(segs), for: p)
        #expect(e?.text == "Слушай, скинь мне карту склада, пожалуйста." && e?.speaker == "я" && e?.at == 0)
        #expect(Prompts.evidence(Format.replies(segs), for: Promise(id: "a-1", who: "я", what: "купить", at: 300)) == nil)
        // Разные основы одного глагола: фраза с ним важнее реплики, ближайшей к месту.
        let call = [
            Seg(start: 56, end: 58, speaker: "собеседник", text: "Да-да-да-да-да, вообще отлично."),
            Seg(start: 64, end: 66, speaker: "я", text: "Да, ты корректируй, если что."),
        ]
        let fix = Prompts.evidence(Format.replies(call), for: Promise(id: "b-1", who: "собеседник", what: "корректировать", at: 56))
        #expect(fix?.text == "Да, ты корректируй, если что.")
    }
}

@Suite struct NotesTests {
    let segs = [
        Seg(start: 0, end: 8, speaker: "Глеб", text: "Готовы отгрузить двести модулей."),
        Seg(start: 9, end: 17, speaker: "я", text: "Цена та же?"),
        Seg(start: 18, end: 25, speaker: "Глеб", text: "Да, четыре двести."),
        Seg(start: 200, end: 210, speaker: "я", text: "Тогда до четверга."),
    ]

    @Test func notesLandOnReplyThatWasSounding() {
        let replies = Format.replies(segs)
        let placed = Notes.place([Note(at: 20, text: "цена?"), Note(at: 3, text: "объём"), Note(text: "без времени"),
                                  Note(at: 150, text: "после паузы")], in: replies)
        #expect(placed[2]?.map(\.text) == ["цена?", "после паузы"], "в паузе - к последней прозвучавшей реплике, по времени")
        #expect(placed[0]?.map(\.text) == ["объём"])
        #expect(!placed.values.joined().contains { $0.text == "без времени" })
    }

    @Test func windowLooksMostlyBack() {
        let w = Notes.window(segs, at: 30)
        #expect(w.map(\.start) == [0, 9, 18], "пишут вдогонку сказанному: берём минуту назад, а не будущее через три минуты")
        #expect(Prompts.acceptEnhanced("Нет.") == nil && Prompts.acceptEnhanced("Цена 4 200 [0:18]") == "Цена 4 200 [0:18]")
        #expect(Prompts.acceptEnhanced("нет [0:40]") == nil, "отказ с приписанным временем - тоже отказ")
    }
}

@Suite struct DueDateTests {
    var cal: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Moscow")!
        return c
    }()

    /// Разговор в среду 14 октября 2026, 14:30.
    var said: Date { cal.date(from: DateComponents(year: 2026, month: 10, day: 14, hour: 14, minute: 30))! }

    func day(_ text: String) -> String? {
        DueDate.resolve(text, from: said, calendar: cal).map {
            let c = cal.dateComponents([.month, .day], from: $0)
            return "\(c.day!).\(c.month!)"
        }
    }

    @Test func relativeWords() {
        #expect(day("сегодня вечером") == "14.10")
        #expect(day("завтра утром") == "15.10")
        #expect(day("послезавтра") == "16.10")
        #expect(day("через три дня") == "17.10")
        #expect(day("через неделю") == "21.10")
        #expect(day("через 2 недели") == "28.10")
    }

    @Test func weekdaysFromTheDayOfTheCall() {
        #expect(day("до пятницы") == "16.10", "ближайшая пятница после разговора в среду")
        #expect(day("во вторник") == "20.10")
        #expect(day("в среду до обеда") == "21.10", "среда, сказанная в среду, - уже следующая")
        #expect(day("в следующую пятницу") == "23.10")
        #expect(day("до конца недели") == "16.10")
        #expect(day("на следующей неделе") == "19.10")
    }

    @Test func nightCallLivesInPreviousDay() {
        let night = cal.date(from: DateComponents(year: 2026, month: 10, day: 22, hour: 1, minute: 14))!
        let d = { (t: String) in DueDate.resolve(t, from: night, calendar: self.cal).map { self.cal.component(.day, from: $0) } }
        #expect(d("завтра в 9 утра") == 22, "в час ночи завтра - это наступающее утро")
        #expect(d("сегодня") == 22 && d("послезавтра") == 23)
    }

    @Test func datesAndMonths() {
        #expect(day("до 25-го") == "25.10")
        #expect(day("к 1 ноября") == "1.11")
        #expect(day("10 числа") == "10.11", "число уже прошло в этом месяце - следующий месяц")
        #expect(day("до конца месяца") == "31.10")
        #expect(day("в 5 часов") == nil, "время, а не дата")
        #expect(day("когда сможешь") == nil)
        #expect(day("") == nil)
    }

    @Test func inputLineSplitsOffDue() {
        // Понедельник 26 октября 2026, полдень.
        let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 26, hour: 12))!
        let s = { (t: String) -> String in
            let r = DueDate.split(t, from: now, calendar: self.cal)
            return r.title + (r.due.map { " | \(self.cal.component(.day, from: $0)).\(self.cal.component(.month, from: $0))" } ?? "")
        }
        #expect(s("позвонить Борису в пятницу") == "позвонить Борису | 30.10")
        #expect(s("в пятницу позвонить Борису") == "позвонить Борису | 30.10")
        #expect(s("отправить счёт до 25 ноября") == "отправить счёт | 25.11")
        #expect(s("вернуть дрель через неделю") == "вернуть дрель | 2.11")
        #expect(s("купить краску завтра, и валик") == "купить краску, и валик | 27.10")
        #expect(s("к 5-му заплатить за свет") == "заплатить за свет | 5.11")
        #expect(s("отчёт за 25 октября до пятницы") == "отчёт за 25 октября | 30.10", "срок - последняя фраза")
        #expect(s("посчитать среднюю цену") == "посчитать среднюю цену", "сред- внутри слова - не среда")
        #expect(s("встреча в 5 часов") == "встреча в 5 часов")
        #expect(s("завтра") == "завтра | 27.10", "без остального заголовок - сама строка")
    }
}

@Suite struct SpeechStatsTests {
    @Test func shareInterruptionsFillers() throws {
        let segs = [
            Seg(start: 0, end: 10, speaker: "Глеб", text: "Мы готовы отгрузить двести модулей в октябре."),
            Seg(start: 8, end: 20, speaker: "я", text: "Ну вот, как бы, это самое, давай договор до пятницы, ну."),
            Seg(start: 19.8, end: 25, speaker: "Глеб", text: "Хорошо."),
            Seg(start: 25, end: 30, speaker: "я", text: "Отлично."),
        ]
        let s = try #require(SpeechStats.of(segs, isMe: { $0 == "я" }))
        #expect(s.mySeconds == 17 && s.otherSeconds == 15.2)
        #expect(s.interrupted == 1, "начал в 8 с, пока Глеб говорил до 10")
        #expect(s.interruptedBy == 0, "стык в 0.2 с - не перебивание")
        #expect(s.fillers["ну"] == 2 && s.fillers["вот"] == 1 && s.fillers["как бы"] == 1 && s.fillers["это самое"] == 1)
        #expect(s.topFillers.first?.word == "ну")
        #expect(SpeechStats.of([Seg(start: 0, end: 5, speaker: "я", text: "монолог")], isMe: { $0 == "я" }) == nil, "без собеседника не считаем")
    }
}

@Test func voiceMemoNames() throws {
    let d = try #require(VoiceMemo.date(path: "/x/Recordings/20260929 143515.m4a"))
    let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
    #expect([c.year, c.month, c.day, c.hour, c.minute, c.second] == [2026, 9, 29, 14, 35, 15])
    #expect(VoiceMemo.date(path: "20260929 143515-2.m4a") != nil)
    #expect(VoiceMemo.date(path: "20261399 143515.m4a") == nil, "нет такого месяца")
    #expect(VoiceMemo.date(path: "2026-09-29_14-35-15_in_+79000000002.ogg") == nil)
    #expect(Call(files: ["20260929 143515.m4a"]).title == "Диктофон")
}

@Test func phoneDictaphoneNames() throws {
    let m = try #require(Meta(path: "/in/2026-10-20_14-14-44_memo_part2_incomplete.ogg"))
    #expect(!m.isCall && m.number.isEmpty && m.part == 2 && m.incomplete)
    let calls = Call.group(["/in/2026-10-20_14-14-44_memo.ogg", "/in/2026-10-20_14-14-44_memo_part2.ogg",
                            "/in/2026-10-20_16-34-32_out_+79000000003.ogg"])
    #expect(calls.count == 2, "части диктофона - одна запись")
    #expect(calls[0].files.count == 2 && calls[0].title == "Диктофон" && calls[0].out.hasSuffix("2026-10-20_14-14-44_memo"))
    #expect(calls[1].meta?.isCall == true && calls[1].meta?.number == "+79000000003" && calls[1].title == "Исходящий +79000000003")
}

@Test func askScopeByTime() {
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = TimeZone(identifier: "Europe/Moscow")!
    let now = cal.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 12))!
    let day = { (d: Int) in AskScope.day(cal.date(from: DateComponents(year: 2026, month: 10, day: d))!) }
    #expect(AskScope.of("О какой цене договорились в последнем звонке?", now: now, calendar: cal) == .latest(calls: true))
    #expect(AskScope.of("Что было в последней записи?", now: now, calendar: cal) == .latest(calls: false))
    #expect(AskScope.of("Что вчера обсуждали с Глебом?", now: now, calendar: cal) == day(20))
    #expect(AskScope.of("Позавчера говорили про склад?", now: now, calendar: cal) == day(19))
    // Срок, а не день разговора.
    #expect(AskScope.of("Что я обещал сделать до вчера?", now: now, calendar: cal) == .all)
    #expect(AskScope.of("Что я обещал сделать на этой неделе?", now: now, calendar: cal) == .all)
}

@Test func punctuationFromOneModelWordsFromOther() {
    let m = Punctuate.merge
    #expect(m("Привет, как дела?", "привет как дела") == "Привет, как дела?", "совпало - берём с пунктуацией")
    #expect(m("Таз медным газом.", "таз медным тазом") == "Таз медным тазом.", "другое слово - от модели без пунктуации, точка остаётся")
    #expect(m("Цена 4200 рублей, ну и 50%.", "цена четыре тысячи двести рублей ну и пятьдесят процентов")
            == "Цена 4200 рублей, ну и 50%.", "цифры совпадают со словами и остаются цифрами")
    #expect(m("Всё верно.", "всё верно ну ладно") == "Всё верно. ну ладно", "второй голос внахлёст не теряется")
    #expect(m("Ну, да, конечно.", "да конечно") == "Да, конечно.", "лишнее слово уходит, заглавная переходит дальше")
    #expect(m("Да. Хорошо", "да") == "Да.", "конец фразы с выкинутого слова не дублируется")
    #expect(m("Я так же думаю.", "я также думаю") == "Я так же думаю." && m("Ввиду сроков.", "в виду сроков") == "Ввиду сроков.",
            "слитно или раздельно - как у модели с пунктуацией")
    #expect(m("", "алло") == "алло" && m("Алло.", "") == "Алло.")
    #expect(Punctuate.marked(punct: "Таз медным газом, 4200.", plain: "таз медным тазом четыре тысячи двести").unsure == ["тазом / газом"],
            "спорное - только другое слово, не цифры и не знаки")
}

@Test func glossaryStemsMergesAndLearnsFromEdits() {
    #expect(["владислав", "марина", "ольга", "паша", "олег"].map(Glossary.stem) == ["влади", "марин", "ольг", "паша", "олег"])
    #expect(Glossary.entry("Kedr", kind: "name", source: "voice", at: 0) == nil, "латиницу модель не напишет")

    func e(_ w: String, _ ms: Int, deleted: Bool? = nil) -> WordEntry {
        var x = Glossary.entry(w, kind: "name", source: "manual", at: ms)!
        x.deleted = deleted
        return x
    }
    let merged = Glossary.merge([e("Злата", 5), e("Борис", 7, deleted: true), e("Пегас", 3)],
                                [e("Злата", 5, deleted: true), e("Борис", 9), e("Пегас", 4, deleted: true)])
    #expect(merged.map(\.isDeleted) == [false, true, true], "позже побеждает, при равном времени - удаление")

    let fixed = Glossary.corrections(old: "позвони малине и олег тоже", new: "Позвони Злате, и Олег тоже")
    #expect(fixed.map(\.word) == ["Злате", "Олег"] && fixed.allSatisfy { $0.kind == "name" })
    #expect(Glossary.corrections(old: "это ладно", new: "Это ладно").isEmpty, "заглавная в начале фразы - не имя")

    let names = [e("Марина", 1), e("Олег", 1)]
    #expect(Glossary.capitalize("марину и олега позвали на маринад", names: names) == "Марину и Олега позвали на маринад")
}

@Test func summaryGetsVoiceNamesGivenLater() {
    let names = ["голос 1": "Аркадий", "голос 2": "Я"]
    #expect(Voices.named("Голос 2 пообещал скинуть страницы. Голос 1 - доработать меню по указаниям Голоса 2. Голос 3 молчал.", names)
            == "Я пообещал скинуть страницы. Аркадий - доработать меню по указаниям Я. Голос 3 молчал.")
    #expect(Voices.named("голос 12 сказал", names) == "голос 12 сказал", "голос 12 - не голос 1")
}

@Test func sameNameAcrossCases() {
    #expect(Glossary.sameName("Паше", "Паша Соколов") && Glossary.sameName("Гены", "Гена") && Glossary.sameName("Глебу", "глеб"))
    #expect(!Glossary.sameName("Марина", "маринад") && !Glossary.sameName("Паша", "Алексей"))
}

@Test func summaryNumbersOnlyAsSaid() {
    let said = "срочный вывоз от 12, обычный стоит 8 630 рублей, 15% бесплатно"
    let summary = "## Коротко\nПро вывоз.\n## Цифры\n- 12 500 - срочный вывоз\n- 8 630 - обычный вывоз\n- 15% - бесплатно\n## Не решили\n- сроки"
    #expect(Prompts.checkNumbers(summary, against: said) == "## Коротко\nПро вывоз.\n## Цифры\n- 8 630 - обычный вывоз\n- 15% - бесплатно\n## Не решили\n- сроки")
    #expect(Prompts.checkNumbers("## Цифры\n- 70 видео", against: "без чисел") == "", "пустой раздел убирается")
}

@Test func emptySummarySectionsDropped() {
    let s = "## Коротко\nБорис просил посмотреть ошибку.\n\n## Не решили\n-\n\n## Цифры\nНет.\n## Договорились\n- посмотреть ошибку"
    #expect(Prompts.dropEmpty(s) == "## Коротко\nБорис просил посмотреть ошибку.\n\n## Договорились\n- посмотреть ошибку")
}

@Test func repeatedSummaryLinesDropped() {
    let s = "## Договорились\n- Макет к пятнице.\n- макет к пятнице\n- Фон пришлёт Паша.\n- Макет к пятнице.\n\n## Цифры\n- 100%\n- 100%\n- Макет к пятнице."
    #expect(Prompts.dropRepeats(s) == "## Договорились\n- Макет к пятнице.\n- Фон пришлёт Паша.\n\n## Цифры\n- 100%\n- Макет к пятнице.",
            "повтор в другом разделе остаётся")
}

@Suite struct DateCodingTests {
    struct Stamp: Codable { var at: Date }

    /// Отметка с телефона в мс возвращается той же: иначе телефон считает свою правку новее и шлёт её по кругу.
    @Test func millisecondsSurviveDisk() throws {
        for ms in [1792708851583, 1792708851001, 1792708852587, 1792708863712, 1792708851000] {
            let data = try JSONEncoder.pretty.encode(Stamp(at: Date(timeIntervalSince1970: Double(ms) / 1000)))
            let back = try JSONDecoder.iso.decode(Stamp.self, from: data).at
            #expect(Int((back.timeIntervalSince1970 * 1000).rounded()) == ms, "\(String(decoding: data, as: UTF8.self))")
        }
        let old = try JSONDecoder.iso.decode(Stamp.self, from: Data(#"{"at": "2026-10-22T22:40:51Z"}"#.utf8))
        #expect(old.at.timeIntervalSince1970 == 1792708851, "старые файлы без долей секунды")
    }
}

@Suite struct StemmerTests {
    /// Список общий с телефоном: основы выведены по описанию Snowball, обе реализации обязаны его проходить.
    @Test func sameStemsAsPhone() {
        let pairs = ["пользователями": "пользовател", "красивая": "красив", "бегала": "бега", "купить": "куп", "купил": "куп",
                     "купила": "куп", "куплю": "купл", "борису": "борис", "бориса": "борис", "борис": "борис",
                     "подменного": "подмен", "подменный": "подмен", "фонда": "фонд", "возможность": "возможн",
                     "удобство": "удобств", "ёлка": "елк", "сделаешь": "сдела", "перезвоню": "перезвон", "курочки": "курочк",
                     "участниками": "участник", "договорились": "договор", "встретиться": "встрет", "сделав": "сдела",
                     "увидев": "увид", "гарантийный": "гарантийн", "гарантия": "гарант", "сильнейший": "сильн", "ванна": "ван",
                     "Склады": "склад", "складскую": "складск", "и": "и", "в": "в", "15": "15"]
        for (word, stem) in pairs {
            #expect(Stemmer.russian(word) == stem, "\(word)")
        }
        #expect(Stemmer.roots("Купила курочки, ёлку!") == "куп курочк елк")
    }

    /// Подсветка находит то же, что поиск: любая форма слова, последнее слово запроса - ещё и по началу.
    @Test func hitsLikeSearch() {
        let text = "Склады пустые, на складе Борис; складскую ведомость купила."
        let found = { (q: String) in Stemmer.hits(q, in: text).map { String(text[$0]) } }
        #expect(found("скла") == ["Склады", "складе", "складскую"])
        #expect(found("склады купить") == ["Склады", "складе", "купила"], "не последнее слово - только по основе")
        #expect(found("ск").isEmpty)
    }
}

@Suite struct TopicTests {
    typealias M = Topic.Member

    @Test func mergeKeepsLaterAndDeletionOnTie() {
        let mine = Topic(id: "t-1", name: "Гарантия", people: [M(name: "Борис Зуев", numbers: ["+79000000004"], updated_ms: 10)], updated_ms: 10)
        var phone = Topic(id: "t-1", name: "Гарантия и ремонт", people: [M(name: "Борис", numbers: ["89000000004"], updated_ms: 20),
                                                                        M(name: "Гена", updated_ms: 20)], updated_ms: 20)
        let m = Topic.merge(mine, phone)
        #expect(m.name == "Гарантия и ремонт" && m.people.count == 2, "общий номер - один человек")
        #expect(m.people[0].name == "Борис" && m.people[0].numbers == ["+79000000004", "89000000004"])

        phone.deleted = true
        phone.updated_ms = 10
        #expect(Topic.merge(Topic(id: "t-1", name: "Гарантия", updated_ms: 10), phone).deleted, "при равном времени побеждает удаление")

        let gone = Topic.merge(m, Topic(id: "t-1", name: "Гарантия и ремонт", people: [M(name: "Гена", deleted: true, updated_ms: 30)], updated_ms: 20))
        #expect(gone.active.map(\.name) == ["Борис"], "человек без номеров узнаётся по имени, позднее удаление побеждает")
    }

    @Test func namesakesWithDifferentNumbersStayApart() {
        let a = M(name: "Алексей", numbers: ["+79000000005"], updated_ms: 1)
        let b = M(name: "Алексей", numbers: ["+79000000006"], updated_ms: 1)
        #expect(!a.same(b) && a.same(M(name: "алексей", updated_ms: 1)))
    }

    @Test func topicNamedInQuestion() {
        let topics = [Topic(id: "g", name: "Гарантия", updated_ms: 1), Topic(id: "s", name: "Сайт Kedr", updated_ms: 1),
                      Topic(id: "x", name: "Склады", deleted: true, updated_ms: 1)]
        #expect(Topic.named(in: "что решили по гарантии?", topics)?.id == "g")
        #expect(Topic.named(in: "Что обещали по сайту kedr", topics)?.id == "s")
        #expect(Topic.named(in: "что по сайту?", topics) == nil, "нужны все слова названия")
        #expect(Topic.named(in: "что на складе", topics) == nil, "удалённая тема не ищется")
    }

    @Test func suggestByPeopleSkipsArchived() {
        let boris = M(name: "Борис", numbers: ["+79000000004"], updated_ms: 1)
        let gena = M(name: "Гена", updated_ms: 1)
        let topics = [Topic(id: "a", name: "Гарантия", people: [boris, gena], updated_ms: 1),
                      Topic(id: "b", name: "Старый проект", people: [boris, gena], archived: true, updated_ms: 5),
                      Topic(id: "c", name: "Сайт", people: [boris], updated_ms: 9)]
        #expect(Topic.suggest(topics, for: [M(name: "Борис Зуев", numbers: ["89000000004"], updated_ms: 0), gena])?.id == "a")
        #expect(Topic.suggest(topics, for: [M(name: "Конфета", updated_ms: 0)]) == nil)
    }
}

@Suite struct TodoMergeTests {
    func todo(_ edits: (inout Todo) -> Void = { _ in }) -> Todo {
        var t = Todo(id: "t", title: "купить", created: Date(timeIntervalSince1970: 1_800_000_000))
        t.edit(Todo.Field.allCases, at: 1_800_000_000_000) { _ in }
        edits(&t)
        return t
    }

    /// Правки разных полей с двух сторон обе остаются; одного поля - побеждает поздняя; срок едет датой и временем
    /// вместе; пункт отмечен там, добавлен здесь - оба на месте; удаление при равном времени побеждает.
    @Test func fieldsAndItemsMergeSeparately() {
        let base = todo { $0.items = [Todo.Item(id: "a", text: "хлеб", updated_ms: 1)] }
        var mac = base, phone = base
        mac.edit([.title], at: 1_800_000_010_000) { $0.title = "купить к ужину" }
        mac.edit([.items], at: 1_800_000_020_000) { $0.items.append(Todo.Item(id: "b", text: "сыр", updated_ms: 1_800_000_020_000)) }
        phone.edit([.body], at: 1_800_000_015_000) { $0.body = "в магазине у дома" }
        phone.edit([.due], at: 1_800_000_016_000) { $0.dueOn = "2027-01-15"; $0.dueTime = "18:30" }
        phone.items[0].done = true
        phone.items[0].updated_ms = 1_800_000_017_000
        phone.edit([.title], at: 1_800_000_005_000) { $0.title = "старый заголовок" }
        let m = Todo.merge(mac, phone)
        #expect(m.title == "купить к ужину" && m.body == "в магазине у дома")
        #expect(m.dueOn == "2027-01-15" && m.dueTime == "18:30")
        #expect(m.items.map(\.id) == ["a", "b"] && m.items[0].done)
        let back = Todo.merge(phone, mac)
        #expect(back.title == m.title && back.body == m.body && back.dueOn == m.dueOn && back.items == m.items, "с обеих сторон итог один")

        var gone = base, kept = base
        gone.edit([.deleted], at: 1_800_000_030_000) { $0.deleted = true }
        kept.changed["deleted"] = gone.changed["deleted"]
        #expect(Todo.merge(kept, gone).deleted, "при равном времени удаление побеждает")
    }

    /// Прежний todos.json: одна строка и срок словами - заголовок и день от даты, когда задачу записали.
    @Test func oldTodoMigrates() throws {
        let old = #"{"id": "x", "text": "позвонить Борису", "due": "завтра", "done": false, "created": "2026-10-20T10:00:00.000Z"}"#
        let t = try JSONDecoder.iso.decode(Todo.self, from: Data(old.utf8))
        #expect(t.title == "позвонить Борису" && t.dueOn == "2026-10-21" && t.items.isEmpty && !t.deleted)
        let vague = #"{"id": "y", "text": "отчёт", "due": "как-нибудь потом", "done": false, "created": "2026-10-20T10:00:00.000Z"}"#
        let v = try JSONDecoder.iso.decode(Todo.self, from: Data(vague.utf8))
        #expect(v.dueOn == nil && v.body == "Срок: как-нибудь потом")
    }
}

@Suite struct SummarySectionTests {
    @Test func sectionLinesUntilNextHeading() {
        let text = """
        ## Коротко
        Созвонились про сайт.
        ## Договорились
        - макет к пятнице
        * счёт выставит Аркадий

        ## Не решили
        Ничего конкретного.
        ## Цифры
        1. 40 тысяч за макет
        """
        #expect(Summary.section(text, "Договорились") == ["макет к пятнице", "счёт выставит Аркадий"])
        #expect(Summary.section(text, "Не решили").isEmpty, "\"Ничего конкретного\" - не пункт")
        #expect(Summary.section(text, "Цифры") == ["40 тысяч за макет"], "раздел последним, нумерованный список")
        #expect(Summary.section(text, "Задачи").isEmpty, "раздела нет")
    }

    @Test func itemTimeIsWhereItWasSaid() {
        let said = ["Привет, слышно меня?", "Да, слышно хорошо.", "Сначала про отпуск в августе, как съездили?",
                    "Отлично, море тёплое, дети довольны.", "Здорово. Теперь по работе.", "Счёт за макет выставит Аркадий до пятницы.",
                    "Хорошо, жду счёт.", "И ещё: мы решили, что комплектация остаётся на главной.", "Договорились, оставляем.", "Всё, пока."]
        let segs = said.enumerated().map { i, t in
            Seg(start: Double(i) * 10, end: Double(i) * 10 + 5, speaker: i % 2 == 0 ? "я" : "собеседник", text: t)
        }
        let t = Summary.times(["Аркадий выставит счёт за макет", "комплектацию оставили на главной"], in: Format.replies(segs), of: segs)
        #expect((30...50).contains(t[0] ?? -1), "окно из трёх реплик начинается не раньше чем за две до сказанного")
        #expect((50...70).contains(t[1] ?? -1), "другая форма слова - то же место")
    }

    @Test func itemTimeInsideLongMonologue() {
        let said = ["Сначала про погоду, у нас третий день дождь.", "Потом звонил Паша насчёт отчёта за квартал.",
                    "Бухгалтерия просит акты до среды.", "Новый сотрудник пока осваивается.", "Сервер ночью перезагружали, всё поднялось.",
                    "В столовой поменяли меню.", "Кофемашину так и не починили.", "Отпуск у меня в декабре.", "Ключи от склада у охраны.",
                    "Борис завтра приедет на производство проверять калибровку.", "Вечером созвонимся ещё раз.", "Ну всё, пока."]
        // Без пауз длиннее секунды: три минуты - одна реплика.
        let segs = said.enumerated().map { i, t in Seg(start: Double(i) * 15, end: Double(i) * 15 + 14.5, speaker: "собеседник", text: t) }
        let t = Summary.times(["Борис завтра на производстве проверит калибровку"], in: Format.replies(segs), of: segs)
        #expect((105...135).contains(t[0] ?? -1), "место внутри реплики, а не её начало")
    }
}

@Suite struct SummaryPartsTests {
    /// Реплики по 8 секунд каждые 10, долгие паузы в 14:40 и 29:35.
    func talk(minutes: Int) -> [Seg] {
        (0..<(minutes * 6)).compactMap { i in
            let start = Double(i) * 10
            if (880...900).contains(start) || (1775...1790).contains(start) { return nil }
            return Seg(start: start, end: start + 8, speaker: i % 2 == 0 ? "я" : "собеседник", text: "реплика \(i)")
        }
    }

    @Test func cutsAtLongestPauseNearEveryQuarterHour() {
        let segs = talk(minutes: 40)
        #expect(Summary.cuts(segs, duration: 40 * 60) == [910, 1800], "граница в паузе, ближайшей к 15 и 30 минутам")
        #expect(Summary.cuts(talk(minutes: 20), duration: 20 * 60).isEmpty, "короче 25 минут - целиком")
        let parts = Summary.parts(segs, duration: 40 * 60)
        #expect(parts.count == 3 && parts.map(\.segs.count).reduce(0, +) == segs.count, "каждая реплика ровно в одной части")
        #expect(parts[1].segs.first?.start == 910 && parts[1].to == 1800)
    }

    @Test func mergeKeepsLatestPartOfTheSameSubject() {
        let parts = [
            "## Договорились\n- Макет сделает Аркадий к пятнице\n## Не решили\n- Сколько текста показывать бесплатно\n",
            "## Договорились\n- Аркадий сделает макет к пятнице\n- Показывать бесплатно 500 символов текста\n## Не решили\n- нет\n",
            "## Не решили\n- Нужны ли исходники фонов у Паши\n",
        ]
        let lists = Summary.merge(parts)
        #expect(lists.map(\.title) == ["Договорились", "Не решили"])
        #expect(lists[0].items == ["Аркадий сделает макет к пятнице", "Показывать бесплатно 500 символов текста"],
                "один пункт на предмет, словами поздней части; вопрос, решённый позже, ушёл в решения")
        #expect(lists[1].items == ["Нужны ли исходники фонов у Паши"], "заглушка 'нет' не пункт")
    }

    @Test func shortDoesNotDenyTheDecisionsBelow() {
        let text = "## Коротко\nСозвонились про сайт. Разговор завершился без конкретных решений, но с пониманием дальнейших шагов.\n\n## Договорились\n- Макет к пятнице."
        #expect(Prompts.dropNoDecisions(text) == "## Коротко\nСозвонились про сайт.\n\n## Договорились\n- Макет к пятнице.")
        for form in ["без принятия решений", "без конкретного решения", "без окончательных договорённостей"] {
            let other = text.replacingOccurrences(of: "без конкретных решений", with: form)
            #expect(Prompts.dropNoDecisions(other).hasPrefix("## Коротко\nСозвонились про сайт.\n\n"), Comment(rawValue: form))
        }
        let partly = text.replacingOccurrences(of: "без конкретных решений,", with: "без конкретных решений по оплате,")
        #expect(Prompts.dropNoDecisions(partly) == partly, "решений нет только по части вопросов - не противоречие")
        let none = "## Коротко\nРазговор завершился без решений.\n\n## Не решили\n- Когда созвониться."
        #expect(Prompts.dropNoDecisions(none) == none, "без списка решений фраза верна")
        let maybe = "## Коротко\nСозвонились про сайт. Разговор завершился без конкретных решений.\n\n## Возможно, договорились\n- Макет к пятнице."
        #expect(Prompts.dropNoDecisions(maybe) == "## Коротко\nСозвонились про сайт.\n\n## Возможно, договорились\n- Макет к пятнице.",
                "неподтверждённые решения - тоже решения")
    }

    @Test func secondRunConfirmsAgreedItems() {
        let first = "## Коротко\nПро сайт.\n\n## Договорились\n- Макет сделает Аркадий к пятнице.\n- Фон пришлёт Паша.\n- Оплата частями.\n\n"
            + "## Решили не делать\n- Тёмную тему.\n\n## Не решили\n- Когда созвониться.\n\n## Цифры\n- 500 символов"
        let second = "## Договорились\n- Аркадий сделает макет к пятнице\n- Паша пришлёт исходники фона\n## Не решили\n- Оплата частями"
        #expect(Summary.confirm(first, by: second) == "## Коротко\nПро сайт.\n\n## Договорились\n- Макет сделает Аркадий к пятнице.\n- Фон пришлёт Паша.\n\n"
                + "## Решили не делать\n- Тёмную тему.\n\n## Возможно, договорились\n- Оплата частями.\n\n## Не решили\n- Когда созвониться.\n\n## Цифры\n- 500 символов",
                "пункт другими словами подтверждён, неповторённый ушёл за 'Решили не делать', пункт только второго прогона не добавлен")
        #expect(Summary.confirm(first, by: "## Коротко\nПро сайт.") == "## Коротко\nПро сайт.\n\n## Решили не делать\n- Тёмную тему.\n\n"
                + "## Возможно, договорились\n- Макет сделает Аркадий к пятнице.\n- Фон пришлёт Паша.\n- Оплата частями.\n\n## Не решили\n- Когда созвониться.\n\n## Цифры\n- 500 символов",
                "без подтверждённых раздела 'Договорились' нет")
        #expect(Summary.confirm("## Коротко\nПро сайт.", by: second) == "## Коротко\nПро сайт.", "нечего проверять - текст как есть")
    }

    @Test func joinRetellsPartsInOrderAndListsByTime() {
        let texts = ["## Коротко\nПро сайт.\n## Пересказ\nГоворили о макете.\nПаша пришлёт фон.\n## Цифры\n- 500 символов\n",
                     "## Коротко\nПро оплату.\n## Цифры\n- 15%\n", "## Коротко\nПро сроки.\n## Пересказ\nСрок - пятница.\n"]
        let parts = [0.0, 910, 1800].map { Summary.Part(from: $0, to: $0 + 900, segs: []) }
        let lists = [(title: "Договорились", items: ["позже сказанное", "раньше сказанное"])]
        let text = Summary.join(short: "## Коротко\nПро сайт, оплату и сроки.", parts: parts, texts: texts, lists: lists,
                                times: ["раньше сказанное": 10, "позже сказанное": 200])
        #expect(text.hasPrefix("## Коротко\nПро сайт, оплату и сроки.\n\n## Пересказ\n[0:00] Говорили о макете. Паша пришлёт фон.\n\n[30:00] Срок - пятница.\n\n"),
                "пересказы частей абзацами с временем начала, часть без пересказа пропущена")
        #expect(Summary.section(text, "Договорились") == ["раньше сказанное", "позже сказанное"])
        #expect(Summary.section(text, "Цифры") == ["500 символов", "15%"], "цифры всех частей")
        #expect(Summary.shortPrompt(texts) == "Про сайт.\nПро оплату.\nПро сроки.")
        #expect(Summary.join(short: "", parts: parts, texts: texts, lists: [], times: [:]).hasPrefix("## Коротко\nПро сайт.\n"),
                "без ответа модели - \"Коротко\" первой части")
    }
}

@Suite struct TelegramExportTests {
    static let folder = URL(fileURLWithPath: "/tmp/ChatExport_2026-10-27")

    static func export(_ messages: String, name: String = "Нина", type: String = "personal_chat") -> Data {
        Data("""
        {"name": "\(name)", "type": "\(type)", "id": 805399123, "messages": [\(messages)]}
        """.utf8)
    }

    @Test func parsesTextVoiceAndMissingFiles() throws {
        let data = Self.export("""
        {"id": 10, "type": "service", "date": "2026-10-27T15:00:00", "date_unixtime": "1761566400", "actor": "Нина", "action": "pin_message", "text": ""},
        {"id": 11, "type": "message", "date": "2026-10-27T15:01:00", "date_unixtime": "1761566460", "from": "Нина", "from_id": "user805399123",
         "text": ["Смотри ", {"type": "bold", "text": "тут"}, ""], "text_entities": []},
        {"id": 12, "type": "message", "date": "2026-10-27T15:02:00", "date_unixtime": "1761566520", "from": "Олег", "from_id": "user1",
         "file": "voice_messages/audio_1@27-10-2026_15-02-00.ogg", "media_type": "voice_message", "duration_seconds": 33, "text": "", "reply_to_message_id": 11},
        {"id": 13, "type": "message", "date": "2026-10-27T15:03:00", "date_unixtime": "1761566580", "from": null, "from_id": "user2",
         "file": "(File not included. Change data exporting settings to download.)", "media_type": "video_message", "duration_seconds": 9, "text": ""},
        {"id": 14, "type": "message", "date": "2026-10-27T15:04:00", "date_unixtime": "1761566640", "from": "Нина", "from_id": "user805399123",
         "photo": "photos/photo_1@27-10-2026_15-04-00.jpg", "text": "макет"}
        """)
        let parsed = try TelegramExport.parse(data, folder: Self.folder)
        #expect(parsed.chats.count == 1)
        let log = try #require(parsed.chats.first)
        #expect(log.key == "tg-805399123")
        #expect(log.peer == "user805399123", "в личном чате собеседник - сам чат")
        #expect(log.messages.map(\.id) == [11, 12, 13, 14], "служебное пропущено")
        #expect(log.messages[0].text == "Смотри тут")
        let voice = log.messages[1]
        #expect(voice.isVoice && voice.duration == 33 && voice.reply == 11)
        #expect(voice.file == "/tmp/ChatExport_2026-10-27/voice_messages/audio_1@27-10-2026_15-02-00.ogg")
        #expect(log.messages[2].media == .round && log.messages[2].file == nil && log.messages[2].name == "Удалённый аккаунт")
        #expect(log.messages[3].media == .photo && log.messages[3].file?.hasSuffix("photos/photo_1@27-10-2026_15-04-00.jpg") == true)
    }

    @Test func wholeAccountExportKnowsMe() throws {
        let data = Data("""
        {"personal_information": {"user_id": 42}, "chats": {"list": [
          {"name": "Группа", "type": "private_group", "id": 7, "messages": []},
          {"name": "Борис", "type": "personal_chat", "id": 8, "messages": []}
        ]}}
        """.utf8)
        let parsed = try TelegramExport.parse(data, folder: Self.folder)
        #expect(parsed.me == "user42")
        #expect(parsed.chats.map(\.key) == ["tg-7", "tg-8"])
        #expect(parsed.chats[0].peer == nil)
        #expect(throws: TelegramExport.ParseError.self) { try TelegramExport.parse(Data("{\"a\": 1}".utf8), folder: Self.folder) }
    }

    @Test func overlappingExportsMergeWithoutRepeats() {
        let t = Date(timeIntervalSince1970: 1_761_566_400)
        var old = ChatLog(key: "tg-1", name: "romashka", kind: "private_group", messages: [
            ChatMessage(id: 1, date: t, from: "user1", name: "Людмила", text: "раз"),
            ChatMessage(id: 2, date: t, from: "user1", name: "Людмила", text: "", media: .voice, file: "/a/audio_1.ogg"),
        ])
        old.messages[1].record = "rec1"
        let new = ChatLog(key: "tg-1", name: "romashka.ru", kind: "private_group", messages: [
            ChatMessage(id: 2, date: t, from: "user1", name: "Людмила", text: "", media: .voice, file: nil),
            ChatMessage(id: 3, date: t, from: "user1", name: "Людмила", text: "три"),
            ChatMessage(id: 1, date: t, from: "user1", name: "Людмила", text: "раз, поправлено"),
        ])
        let m = old.merged(with: new)
        #expect(m.name == "romashka.ru")
        #expect(m.messages.map(\.id) == [1, 2, 3])
        #expect(m.messages[0].text == "раз, поправлено", "свежая выгрузка перекрывает правку")
        #expect(m.messages[1].record == "rec1" && m.messages[1].file == "/a/audio_1.ogg", "запись и файл голосового остаются")
    }

    @Test func textForAgentHasVoicesAsText() {
        let t = Date(timeIntervalSince1970: 1_761_566_400)
        var voice = ChatMessage(id: 2, date: t.addingTimeInterval(60), from: "user805399123", name: "Нина", text: "", media: .voice,
                                file: "/a/audio_1.ogg", duration: 33, reply: 1)
        voice.record = "rec1"
        let log = ChatLog(key: "tg-805399123", name: "Нина", kind: "personal_chat", peer: "user805399123", messages: [
            ChatMessage(id: 1, date: t, from: "user1", name: "Timur", text: "Как с сайтами?"),
            voice,
            ChatMessage(id: 3, date: t.addingTimeInterval(120), from: "user805399123", name: "Нина", text: "", media: .round, duration: 9),
            ChatMessage(id: 4, date: t.addingTimeInterval(180), from: "user805399123", name: "Нина", text: "", media: .voice,
                        file: "/a/audio_2.ogg", duration: 5, record: "rec2"),
        ])
        let names = ["user805399123": "Нина Андреевна", "user1": "я"]
        let relative = { (m: ChatMessage) in m.file.map { String($0.dropFirst(3)) } }
        let text = ChatText.render(log, names: names, voice: { $0 == "rec1" ? "Сайтов будет два." : nil }, path: relative, updated: t)
        let time = { (s: Double) in Format.time(t.addingTimeInterval(s)) }
        let day = String(Format.date(t).prefix(5))
        #expect(text.hasPrefix("# Нина\n"))
        #expect(text.contains("## \(Format.date(t)), "))
        #expect(text.contains("**\(time(0)) я**: Как с сайтами?"))
        #expect(text.contains("**\(time(60)) Нина Андреевна** (ответ на \(day) \(time(0)) я: \"Как с сайтами?\", голосовое 0:33, audio_1.ogg): Сайтов будет два."),
                "ответ - на что именно, путь к звуку рядом с расшифровкой")
        #expect(text.contains("**\(time(120)) Нина Андреевна** (кружок 0:09, файл не выгружен)\n"))
        #expect(text.contains("**\(time(180)) Нина Андреевна** (голосовое 0:05, audio_2.ogg, ещё расшифровывается)\n"))
        let one = ChatText.render(log, names: names, voice: { _ in nil }, only: [1], updated: t)
        #expect(one.contains("Как с сайтами?") && !one.contains("голосовое"))
        let outside = ChatLog(key: "k", name: "Нина", kind: "personal_chat", messages: [
            ChatMessage(id: 9, date: t, from: "user1", name: "Timur", text: "да", reply: 599129)])
        #expect(ChatText.render(outside, names: [:], voice: { _ in nil }, updated: t).contains("(ответ на сообщение вне выгрузки, id 599129)"))
    }

    @Test func gapBetweenExportsThatDoNotOverlap() {
        #expect(ChatText.gaps([(first: 1, last: 10), (first: 5, last: 20)]).isEmpty, "выгрузки перекрываются")
        #expect(ChatText.gaps([(first: 30, last: 40), (first: 1, last: 10), (first: 8, last: 20)]) == [30], "между 20 и 30 нет выгрузки")
        let t = Date(timeIntervalSince1970: 1_761_566_400)
        let log = ChatLog(key: "k", name: "Чат", kind: "private_group", messages: [
            ChatMessage(id: 20, date: t, from: "a", name: "А", text: "вчера"),
            ChatMessage(id: 30, date: t.addingTimeInterval(86400), from: "a", name: "А", text: "сегодня")])
        let text = ChatText.render(log, names: [:], voice: { _ in nil }, gaps: [30], updated: t)
        #expect(text.contains("> Возможен пропуск: между \(Format.dateTime(t)) и \(Format.dateTime(t.addingTimeInterval(86400)))"))
    }

    @Test func doubtfulWordsAreMarkedWithTheOtherVariant() {
        #expect(ChatText.doubts("Нужен вариант Латини-сайт, как у них.", ["латини-сайт / лендинг-сайт"])
                == "Нужен вариант Латини-сайт [? лендинг-сайт], как у них.")
        #expect(ChatText.doubts("Чтоб нет, это сразу нет", ["чтоб / ", "нет это / нет"]) == "Чтоб [?] нет, это [? нет] сразу нет",
                "второе место ищется после первого, пустой вариант - просто [?]")
        #expect(ChatText.doubts("без сомнений", ["другое / слово"]) == "без сомнений", "чего нет в тексте, не трогаем")
    }
}

@Suite struct SamePersonTests {
    @Test func fullNamesMustMatchWholeShortNameByFirstWord() {
        #expect(Glossary.samePerson("Нина", "Нина Андреевна"), "короткое имя - тот же человек")
        #expect(Glossary.samePerson("нина андреевна", "Нина Андреевна"))
        #expect(!Glossary.samePerson("Нина Соколова", "Нина Андреевна"), "тёзки с разными фамилиями - разные люди")
        #expect(Glossary.samePerson("Ян", "ян"), "короткое имя целиком")
        #expect(!Glossary.samePerson("Нина", "Борис"))
    }
}

@Suite struct FixesTests {
    /// Правка "фокусов" -> "Пегас" ставится туда, где модели разошлись на этом слове, но не туда, где обе
    /// услышали "фокусов" одинаково: это может быть и настоящее слово.
    @Test func ownerFixGoesOnlyIntoDisputes() {
        let fixes = Dictionary(uniqueKeysWithValues: Fixes.pairs(old: "можно перейти в фокусов один", new: "можно перейти в Пегас один").map { ($0.heard, $0.right) })
        #expect(fixes == ["фокусов": "Пегас"])
        let (text, unsure) = Fixes.apply("Для всех фокусов, и тут фокусов.", unsure: ["фокусов / pegus"], fixes: fixes)
        #expect(text == "Для всех Пегас, и тут фокусов.")
        #expect(unsure.isEmpty)
        // Одна модель сказала само исправление, другая новое: тоже исправление.
        #expect(Fixes.apply("пять пегус", unsure: ["пегус / пегас"], fixes: fixes).text == "пять Пегас")
        // Обе сказали новое - решает человек, пометка остаётся.
        #expect(Fixes.apply("пять пегус", unsure: ["пегус / pegus"], fixes: fixes).unsure == ["пегус / pegus"])
    }

    @Test func rewrittenReplyTeachesNothing() {
        #expect(Fixes.pairs(old: "ну это вот как бы так", new: "Да, именно поэтому мы и решили").isEmpty)
    }
}

@Suite struct StreamGuardTests {
    @Test func tailRepeatIsCutByWholeLine() {
        let text = "## Коротко\nРазговор о сайте.\n\n## Пересказ\nГолос 1 сказал: " + String(repeating: "Да, ", count: 8)
        let (kept, rule) = StreamGuard.cut(text)
        #expect(rule == "looped")
        #expect(kept == "## Коротко\nРазговор о сайте.\n\n## Пересказ\n")
        #expect(StreamGuard.cut("## Коротко\nРазговор о сайте и тексте.\n").rule == nil)
    }

    @Test func fifthSameItemCutsAtSecond() {
        let item = "- Сделать ссылку для Windows.\n"
        let text = "## Договорились\n" + item + "- Нина допишет страницу.\n" + String(repeating: item, count: 4)
        let (kept, rule) = StreamGuard.cut(text)
        #expect(rule == "repeated")
        #expect(kept == "## Договорились\n" + item + "- Нина допишет страницу.\n")
        // Новый раздел начинает счёт заново; три одинаковых подряд уже ловит петля предложений.
        let split = "## Договорились\n" + String(repeating: item, count: 2) + "## Не решили\n" + String(repeating: item, count: 2)
        #expect(StreamGuard.cut(split).rule == nil)
        #expect(StreamGuard.cut("## Договорились\n" + String(repeating: item, count: 3)).rule == "cycled")
    }

    @Test func sectionOverTwentyLinesIsCut() {
        let text = "## Цифры\n" + (1...21).map { "- Номер: \($0).\n" }.joined()
        let (kept, rule) = StreamGuard.cut(text)
        #expect(rule == "overflow")
        #expect(kept.split(separator: "\n").count == 21)
    }

    @Test func sentenceCycleKeepsFirstPass() {
        let cycle = "Голос 1 говорит, что хочет текст как у Паши. Голос 2 предлагает оглавление и текст. Голос 3 соглашается, что это хорошо. "
        let text = "## Пересказ\n" + String(repeating: cycle, count: 3) + "Голос 1 гово"
        let (kept, rule) = StreamGuard.cut(text)
        #expect(rule == "cycled")
        #expect(kept == "## Пересказ\n" + cycle.trimmingCharacters(in: .whitespaces) + "\n")
        // Одно и то же предложение в разных местах пересказа - не петля.
        let honest = "## Пересказ\nГолос 1 согласился, что это правильно. Обсудили сроки сдачи работ. Голос 1 согласился, что это правильно. "
            + "Потом перешли к бюджету проекта. Голос 1 согласился, что это правильно. Решили встретиться в среду.\n"
        #expect(StreamGuard.cut(honest).rule == nil)
    }

    @Test func nextHeadFollowsThePromptOrder() {
        let system = "Разделы:\n## Коротко\n...\n## Пересказ\n...\n## Договорились\n...\n## Цифры\n"
        let heads = StreamGuard.heads(in: system)
        #expect(heads == ["## Коротко", "## Пересказ", "## Договорились", "## Цифры"])
        #expect(StreamGuard.nextHead(after: "## Коротко\nabc.\n\n## Пересказ  \nтекст\n", heads: heads) == "## Договорились")
        #expect(StreamGuard.nextHead(after: "текст без заголовка", heads: heads) == "## Коротко")
        #expect(StreamGuard.nextHead(after: "## Цифры\n- 5.\n", heads: heads) == nil)
        #expect(StreamGuard.nextHead(after: "## Своё\n- 5.\n", heads: heads) == nil)
    }
}

@Suite struct SectionEndTests {
    @Test func stopsAtTheHeadingAfterTheWantedSection() {
        let partial = "## Коротко\nО сайте.\n\n## Пересказ\nГоворили о тексте.\n\n## Договорились  \n- Сделать ссылку.\n"
        #expect(StreamGuard.sectionEnd(partial, after: "Договорились") == nil)
        #expect(StreamGuard.sectionEnd(partial + "\n#", after: "Договорились") == nil)
        // Следующий заголовок только начат - нужный раздел уже дописан.
        for next in ["\n## Н", "\n## Не решили\n- Сроки.\n"] {
            let text = partial + next
            #expect(StreamGuard.sectionEnd(text, after: "Договорились").map { String(text[..<$0]) } == partial + "\n")
        }
        // Раздела нет вовсе - обрывать нечего.
        #expect(StreamGuard.sectionEnd("## Коротко\nО сайте.\n## Цифры\n- 5.\n", after: "Договорились") == nil)
    }
}
