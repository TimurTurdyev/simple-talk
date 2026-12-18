import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Обзор: сегодня и вчера, месяц в цифрах, 30 дней столбиками, кто чаще на связи, сроки, последние разговоры.
Item {
    id: page
    signal openRecord(string id, real at)
    signal add()
    signal record()

    readonly property var named: ["Январь", "Февраль", "Март", "Апрель", "Май", "Июнь", "Июль", "Август", "Сентябрь", "Октябрь", "Ноябрь", "Декабрь"]
    readonly property var inMonth: ["январе", "феврале", "марте", "апреле", "мае", "июне", "июле", "августе", "сентябре", "октябре", "ноябре", "декабре"]
    readonly property var list: everything.rows
    readonly property var stats: compute(list)

    function talks(n, seconds) {
        return Platform.count(n, "разговор", "разговора", "разговоров") + ", " + Platform.span(seconds)
    }

    function compute(list) {
        const now = new Date()
        const today = new Date(now.getFullYear(), now.getMonth(), now.getDate())
        const yesterday = new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1)
        const prev = new Date(now.getFullYear(), now.getMonth() - 1, 1)
        const s = { monthCount: 0, monthSeconds: 0, monthWords: 0, lastCount: 0, lastSeconds: 0, total: 0, totalSeconds: 0,
                    queued: 0, todayCount: 0, todaySeconds: 0, yesterdayCount: 0, yesterdaySeconds: 0, days: [], recent: [], when: {} }
        const byDay = {}
        for (const r of list) {
            if (r.status === "queued" || r.status === "running")
                s.queued++
            if (!(r.duration > 0))
                continue
            const when = new Date(r.recorded)
            s.when[r.id] = r.recorded
            s.total++
            s.totalSeconds += r.duration
            if (when.getFullYear() === now.getFullYear() && when.getMonth() === now.getMonth()) {
                s.monthCount++
                s.monthSeconds += r.duration
                s.monthWords += r.words
            } else if (when.getFullYear() === prev.getFullYear() && when.getMonth() === prev.getMonth()) {
                s.lastCount++
                s.lastSeconds += r.duration
            }
            const day = new Date(when.getFullYear(), when.getMonth(), when.getDate()).getTime()
            if (day === today.getTime()) {
                s.todayCount++
                s.todaySeconds += r.duration
            } else if (day === yesterday.getTime()) {
                s.yesterdayCount++
                s.yesterdaySeconds += r.duration
            }
            byDay[day] = (byDay[day] || 0) + r.duration
        }
        for (let back = 29; back >= 0; back--) {
            const d = new Date(today.getFullYear(), today.getMonth(), today.getDate() - back)
            s.days.push({ date: d, seconds: byDay[d.getTime()] || 0, today: back === 0 })
        }
        s.recent = list.filter(r => r.status === "done").sort((a, b) => b.recorded - a.recorded).slice(0, 5)
        return s
    }

    // Подзаголовок: что было сегодня и вчера и что в очереди.
    readonly property string lately: {
        const s = stats
        const parts = []
        if (s.todayCount > 0)
            parts.push("Сегодня " + talks(s.todayCount, s.todaySeconds))
        if (s.yesterdayCount > 0)
            parts.push((s.todayCount > 0 ? "вчера " : "Вчера ") + talks(s.yesterdayCount, s.yesterdaySeconds))
        if (parts.length === 0)
            parts.push("Сегодня и вчера разговоров не было")
        if (s.queued > 0)
            parts.push(Platform.count(s.queued, "запись", "записи", "записей") + " в очереди на расшифровку")
        return parts.join(", ")
    }

    // С прошлым месяцем словами: "+51" при одном разговоре в прошлом месяце ничего не говорит.
    readonly property string compared: {
        const s = stats
        const now = new Date()
        const words = Number(s.monthWords).toLocaleString(Qt.locale("ru_RU"), "f", 0) + " "
                      + Platform.count(s.monthWords, "слово", "слова", "слов").replace(/^\d+ /, "") + " расшифровано"
        const last = inMonth[(now.getMonth() + 11) % 12]
        return s.lastCount > 0 ? words + ". В " + last + " - " + talks(s.lastCount, s.lastSeconds) + "."
                               : words + ". В " + last + " записей не было."
    }

    // Чаще всего на связи за 30 дней: по числу разговоров с человеком.
    readonly property var frequent: {
        const since = Date.now() - 30 * 86400000
        return people.items.map(p => ({ name: p.name, last: p.last, count: p.records.filter(id => (stats.when[id] || 0) >= since).length }))
                           .filter(p => p.count > 0).sort((a, b) => b.count - a.count).slice(0, 5)
    }

    // Ближайшие сроки: открытые задачи со сроком, просроченные сверху.
    readonly property var deadlines: todos.items.filter(t => !t.done && !t.deleted && t.dueOn).sort((a, b) => a.dueOn.localeCompare(b.dueOn))
    readonly property int late: {
        const d = new Date()
        const two = n => (n < 10 ? "0" : "") + n
        const today = d.getFullYear() + "-" + two(d.getMonth() + 1) + "-" + two(d.getDate())
        return deadlines.filter(t => t.dueOn < today).length
    }

    Records { id: everything }
    Feed {
        id: people
        path: "/people"
    }
    Feed {
        id: todos
        path: "/todos"
    }

    component SectionTitle: Label {
        color: Theme.text
        font.pixelSize: 15
        font.weight: Font.DemiBold
        topPadding: 14
    }
    component Link: Label {
        id: link
        signal activated()
        color: Theme.ink
        font.pixelSize: 14
        elide: Text.ElideRight
        Accessible.role: Accessible.Button
        Accessible.name: text
        Accessible.onPressAction: link.activated()
        TapHandler { onTapped: link.activated() }
        HoverHandler { cursorShape: Qt.PointingHandCursor }
    }

    Flickable {
        id: flick
        anchors.fill: parent
        contentHeight: body.implicitHeight + 72
        boundsBehavior: Flickable.StopAtBounds
        clip: true
        ScrollBar.vertical: ScrollBar {}

        ColumnLayout {
            id: body
            x: Math.max(32, (flick.width - Theme.column) / 2)
            y: 36
            width: Math.min(Theme.column, flick.width - 64)
            spacing: 8

            Label {
                text: "Обзор"
                color: Theme.text
                font.family: Theme.serif
                font.pixelSize: 30
                font.bold: true
            }
            Label {
                Layout.fillWidth: true
                visible: page.stats.total > 0
                text: page.lately
                color: Theme.secondary
                font.pixelSize: 13
                wrapMode: Text.Wrap
            }

            // Первые записи ещё расшифровываются: сказать, что работа идёт, а не показывать пустой экран.
            ColumnLayout {
                Layout.fillWidth: true
                visible: page.stats.total === 0 && page.stats.queued > 0
                spacing: 8
                Label {
                    Layout.fillWidth: true
                    topPadding: 12
                    text: "Расшифровываю " + Platform.count(page.stats.queued, "запись", "записи", "записей")
                    color: Theme.text
                    font.family: Theme.serif
                    font.pixelSize: 20
                    wrapMode: Text.Wrap
                }
                Label {
                    Layout.fillWidth: true
                    text: "Готовый текст откроется по щелчку в списке слева, а здесь появятся сводка и последние разговоры."
                    color: Theme.secondary
                    wrapMode: Text.Wrap
                }
            }

            // Записей ещё нет: что сделать первым.
            ColumnLayout {
                Layout.fillWidth: true
                visible: page.stats.total === 0 && page.stats.queued === 0
                spacing: 12
                Label {
                    Layout.fillWidth: true
                    topPadding: 12
                    text: "Перетащите сюда запись разговора или нажмите «Добавить»"
                    color: Theme.text
                    font.family: Theme.serif
                    font.pixelSize: 20
                    wrapMode: Text.Wrap
                }
                Label {
                    Layout.fillWidth: true
                    text: "Звонок, созвон или диктофон: ogg, mp3, wav, m4a, видео. Текст будет по репликам, с временем и голосами. "
                          + "Файлы остаются на этом компьютере."
                    color: Theme.secondary
                    wrapMode: Text.Wrap
                }
                RowLayout {
                    spacing: 8
                    Button {
                        text: "Добавить записи"
                        highlighted: true
                        onClicked: page.add()
                    }
                    Button {
                        visible: Api.canRecord
                        text: "Записать созвон"
                        onClicked: page.record()
                    }
                }
            }

            ColumnLayout {
                Layout.fillWidth: true
                visible: page.stats.total > 0
                spacing: 8

                SectionTitle { text: page.named[new Date().getMonth()] }
                RowLayout {
                    spacing: 28
                    Repeater {
                        model: [
                            { value: String(page.stats.monthCount), label: Platform.count(page.stats.monthCount, "разговор", "разговора", "разговоров").replace(/^\d+ /, "") },
                            { value: Platform.span(page.stats.monthSeconds), label: "вместе" }
                        ]
                        delegate: Column {
                            required property var modelData
                            Label {
                                text: modelData.value
                                color: Theme.text
                                font.family: Theme.serif
                                font.pixelSize: 36
                                font.bold: true
                                font.features: { "tnum": 1 }
                            }
                            Label {
                                text: modelData.label
                                color: Theme.secondary
                            }
                        }
                    }
                }
                Label {
                    Layout.fillWidth: true
                    text: page.compared
                    color: Theme.secondary
                    wrapMode: Text.Wrap
                }

                // 30 дней столбиками: высота - сколько разговаривали за день.
                Label {
                    readonly property real peak: Math.max(0, ...page.stats.days.map(d => d.seconds))
                    visible: peak > 0
                    topPadding: 8
                    text: "Самый долгий день - " + Platform.span(peak)
                    color: Theme.secondary
                    font.pixelSize: 12
                }
                Row {
                    id: strip
                    Layout.fillWidth: true
                    Layout.preferredHeight: 64
                    spacing: 3
                    readonly property real peak: Math.max(60, ...page.stats.days.map(d => d.seconds))
                    Repeater {
                        model: page.stats.days
                        delegate: Item {
                            required property var modelData
                            width: (strip.width - strip.spacing * 29) / 30
                            height: 64
                            Rectangle {
                                anchors.bottom: parent.bottom
                                width: parent.width
                                height: modelData.seconds > 0 ? Math.max(6, 64 * modelData.seconds / strip.peak) : 3
                                radius: 2
                                color: modelData.seconds > 0 ? Theme.ink : Theme.line
                                opacity: modelData.seconds > 0 && !modelData.today ? 0.75 : 1
                            }
                            HoverHandler { id: dayHover }
                            ToolTip.visible: dayHover.hovered
                            ToolTip.delay: 300
                            ToolTip.text: Platform.day(modelData.date.toISOString()) + (modelData.seconds > 0 ? ": " + Platform.span(modelData.seconds) : ": разговоров не было")
                        }
                    }
                }
                RowLayout {
                    Layout.fillWidth: true
                    Label {
                        text: page.stats.days.length ? Platform.day(page.stats.days[0].date.toISOString()) : ""
                        color: Theme.secondary
                        font.pixelSize: 11
                    }
                    Item { Layout.fillWidth: true }
                    Label {
                        text: "сегодня"
                        color: Theme.secondary
                        font.pixelSize: 11
                    }
                }
                Label {
                    text: "Всего в архиве " + Platform.count(page.stats.total, "запись", "записи", "записей") + ", " + Platform.span(page.stats.totalSeconds) + "."
                    color: Theme.secondary
                    font.pixelSize: 12
                }

                SectionTitle {
                    visible: page.frequent.length > 0
                    text: "Чаще всего на связи"
                }
                Repeater {
                    model: page.frequent
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Label {
                            text: modelData.name
                            color: Theme.text
                            font.pixelSize: 14
                            font.weight: Font.DemiBold
                        }
                        Label {
                            Layout.fillWidth: true
                            text: Platform.count(modelData.count, "разговор", "разговора", "разговоров") + ", последний " + Platform.day(modelData.last)
                            color: Theme.secondary
                            font.pixelSize: 13
                            elide: Text.ElideRight
                        }
                    }
                }

                RowLayout {
                    visible: page.deadlines.length > 0
                    spacing: 10
                    SectionTitle { text: "Ближайшие сроки" }
                    Label {
                        visible: page.late > 0
                        topPadding: 14
                        text: page.late + " просрочено"
                        color: Theme.voices[3]
                        font.pixelSize: 13
                    }
                }
                Repeater {
                    model: page.deadlines.slice(0, 5)
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Label {
                            Layout.fillWidth: true
                            text: modelData.title
                            color: Theme.text
                            font.pixelSize: 14
                            elide: Text.ElideRight
                        }
                        Label {
                            text: "до " + Platform.day(modelData.dueOn)
                            color: Theme.secondary
                            font.pixelSize: 13
                        }
                    }
                }

                SectionTitle {
                    visible: page.stats.recent.length > 0
                    text: "Последние разговоры"
                }
                Repeater {
                    model: page.stats.recent
                    delegate: RowLayout {
                        required property var modelData
                        Layout.fillWidth: true
                        Link {
                            Layout.fillWidth: true
                            text: modelData.title
                            onActivated: page.openRecord(modelData.id, -1)
                        }
                        Label {
                            text: Platform.when(new Date(modelData.recorded).toISOString())
                            color: Theme.secondary
                            font.pixelSize: 13
                        }
                    }
                }
            }
        }
    }
}
