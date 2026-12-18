import QtCore
import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import SimpleTalk

Item {
    id: page
    property alias replies: transcript

    // Выжимка по разделам, как на Маке: "Коротко" и "Пересказ" открыты, "Договорились" первые пять, остальное свёрнуто.
    readonly property var summaryParts: sections(transcript.summary)
    readonly property var restParts: summaryParts.filter(s => !["коротко", "пересказ", "договорились", "решили не делать",
                                                                 "возможно, договорились", "не решили"].includes(s.title.toLowerCase()))
    readonly property int shownAgreed: 5
    property bool allAgreed: false
    property bool maybeShown: false
    property bool openShown: false
    property bool restShown: false

    // Разделы "## ...": строки без маркеров списка, пустых и "ничего конкретного".
    function sections(text) {
        const out = []
        let cur = null
        for (const raw of (text || "").split("\n")) {
            const line = raw.trim()
            if (line.startsWith("#")) {
                cur = { title: line.replace(/^#+\s*/, ""), lines: [] }
                out.push(cur)
                continue
            }
            if (!cur || line === "")
                continue
            const item = line.replace(/^([-*•]|\d+[.)])\s*/, "").trim()
            if (item === "" || item.toLowerCase().startsWith("ничего конкретного"))
                continue
            cur.lines.push(item)
        }
        return out
    }

    function part(title) {
        const s = summaryParts.find(x => x.title.toLowerCase() === title.toLowerCase())
        return s ? s.lines : []
    }

    // Секунда, где прозвучал пункт: из "[м:сс]" в начале или из найденных движком мест; -1 - неизвестно.
    function timeOf(body) {
        const m = body.match(/^\[(\d+):(\d{2})\]/)
        if (m)
            return Number(m[1]) * 60 + Number(m[2])
        const at = transcript.summaryAt[body]
        return at === undefined ? -1 : Number(at)
    }

    // Строка выжимки; at - секунда, где пункт прозвучал (-1 - неизвестно), щелчок просит перемотку.
    // Встроенный компонент не видит id страницы, поэтому всё нужное приходит свойствами.
    component SummaryLine: RowLayout {
        id: line
        property string body
        property bool bullet: false
        property real at: -1
        signal jump(real seconds)
        width: parent ? parent.width : 0
        spacing: 8
        function clock(s) {
            const m = Math.floor(s / 60), r = Math.floor(s % 60)
            return m + ":" + (r < 10 ? "0" : "") + r
        }
        Label {
            visible: line.bullet
            Layout.alignment: Qt.AlignTop
            text: "•"
            color: Theme.secondary
            font.pixelSize: 14
        }
        Label {
            Layout.fillWidth: true
            text: line.body
            color: Theme.text
            font.pixelSize: 14
            lineHeight: 1.25
            wrapMode: Text.Wrap
            MouseArea {
                anchors.fill: parent
                enabled: line.at >= 0
                cursorShape: enabled ? Qt.PointingHandCursor : Qt.ArrowCursor
                onClicked: line.jump(line.at)
            }
        }
        Label {
            visible: line.at >= 0
            Layout.alignment: Qt.AlignTop
            text: line.clock(line.at)
            color: Theme.secondary
            font.pixelSize: 12
        }
    }

    component Fold: Button {
        property bool open: false
        flat: true
        font.pixelSize: 13
        contentItem: Label {
            text: (parent.open ? "▾ " : "▸ ") + parent.text
            color: Theme.secondary
            font.pixelSize: 13
        }
    }
    property alias view: view
    signal removed(string id)
    signal retried(string id)
    signal notice(string text)

    property real pendingAt: -1

    function open(id) {
        transcript.load(id)
    }

    function openAt(id, at) {
        pendingAt = at
        transcript.load(id)
    }

    function playAt(seconds) {
        if (player.item)
            player.item.seek(seconds)
        else
            player.loaded.connect(() => player.item.seek(seconds))
    }

    function saveAs(format) {
        saver.format = format
        const name = transcript.title.replace(/[\\/:*?"<>|]/g, " ").trim() || "Запись"
        saver.selectedFile = StandardPaths.writableLocation(StandardPaths.DocumentsLocation) + "/" + name + "." + format
        saver.open()
    }

    Feed {
        id: topicList
        path: "/topics?all=1"
    }
    readonly property string topicName: {
        const t = topicList.items.find(t => t.id === transcript.topic)
        return t ? t.name : ""
    }

    Replies {
        id: transcript
        property string shown
        onNotice: text => page.notice(text)
        // Заголовок вырастает после загрузки, а список держит первую реплику на месте - вернуться к началу.
        onLoaded: {
            if (recordId !== shown) {
                shown = recordId
                view.contentY = view.originY
            }
            if (page.pendingAt >= 0) {
                const at = page.pendingAt
                page.pendingAt = -1
                page.playAt(at)
            }
        }
    }

    FileDialog {
        id: saver
        property string format
        title: "Сохранить расшифровку"
        fileMode: FileDialog.SaveFile
        nameFilters: format === "docx" ? ["Документ Word (*.docx)"] : format === "srt" ? ["Субтитры (*.srt)"] : ["Текст (*.txt)"]
        onAccepted: transcript.save(format, selectedFile)
    }

    TopicPicker {
        id: topicPicker
        onChosen: topicId => transcript.setTopic(topicId)
        onCreated: name => transcript.newTopic(name)
    }

    VoiceDialog {
        id: voiceDialog
        parent: page
        onRenamed: (label, name) => transcript.rename(label, name)
    }

    Label {
        anchors.centerIn: parent
        visible: transcript.recordId === "" && !transcript.loading
        text: "Выберите запись слева"
        color: Theme.secondary
        font.pixelSize: 15
    }

    ColumnLayout {
        anchors.fill: parent
        visible: transcript.recordId !== ""
        spacing: 0

        ListView {
            id: view
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: transcript
            reuseItems: true
            cacheBuffer: 1200
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            header: Item {
                width: view.width
                height: heading.implicitHeight
                // Заголовок дорастает после загрузки: если мы у начала, держим его на виду.
                onHeightChanged: Qt.callLater(() => {
                    if (!view.moving && view.contentY < view.originY + height + 40)
                        view.contentY = view.originY
                })

                Column {
                    id: heading
                    x: view.side
                    width: Math.min(Theme.column, view.width - 64)
                    topPadding: 36
                    bottomPadding: 22
                    spacing: 8

                    Label {
                        width: parent.width
                        text: transcript.title
                        color: Theme.text
                        font.family: Theme.serif
                        font.pixelSize: 30
                        font.bold: true
                        wrapMode: Text.Wrap
                    }
                    Label {
                        text: transcript.subtitle
                        color: Theme.secondary
                        font.pixelSize: 13
                    }
                    Row {
                        spacing: 8
                        topPadding: 4
                        visible: transcript.status === "done"
                        Button {
                            id: topicButton
                            text: page.topicName !== "" ? "Тема: " + page.topicName : "Тема…"
                            onClicked: {
                                topicPicker.topics = topicList.items
                                topicPicker.current = transcript.topic
                                topicPicker.parent = topicButton
                                topicPicker.y = topicButton.height + 4
                                topicPicker.open()
                            }
                        }
                        Button {
                            text: "Сохранить как…"
                            onClicked: formats.open()
                            Menu {
                                id: formats
                                y: parent.height
                                MenuItem { text: "Документ Word (.docx)"; onTriggered: page.saveAs("docx") }
                                MenuItem { text: "Текст (.txt)"; onTriggered: page.saveAs("txt") }
                                MenuItem { text: "Субтитры (.srt)"; onTriggered: page.saveAs("srt") }
                            }
                        }
                        Button {
                            text: "Удалить"
                            flat: true
                            onClicked: page.removed(transcript.recordId)
                        }
                    }
                    Column {
                        id: summaryBox
                        width: parent.width
                        topPadding: 12
                        spacing: 6
                        visible: transcript.status === "done" && (page.summaryParts.length > 0 || Api.helper || transcript.summarizing)

                        RowLayout {
                            width: parent.width
                            spacing: 10
                            Label {
                                text: "Выжимка"
                                color: Theme.text
                                font.pixelSize: 17
                                font.weight: Font.DemiBold
                            }
                            Item { Layout.fillWidth: true }
                            BusyIndicator {
                                visible: transcript.summarizing
                                running: visible
                                implicitWidth: 20
                                implicitHeight: 20
                            }
                            Label {
                                visible: transcript.summarizing
                                text: "Пишу выжимку"
                                color: Theme.secondary
                                font.pixelSize: 12
                            }
                            Button {
                                visible: Api.helper && !transcript.summarizing
                                text: page.summaryParts.length > 0 ? "Переписать" : "Написать"
                                onClicked: transcript.summarize()
                            }
                        }
                        Label {
                            width: parent.width
                            visible: page.summaryParts.length === 0 && !transcript.summarizing && Api.helperState !== ""
                            text: Api.helperState
                            color: Theme.secondary
                            font.pixelSize: 12
                            wrapMode: Text.Wrap
                        }
                        Repeater {
                            model: page.part("Коротко")
                            SummaryLine { body: modelData; at: page.timeOf(modelData); onJump: seconds => player.seek(seconds) }
                        }
                        Repeater {
                            model: page.part("Пересказ")
                            SummaryLine { body: modelData; at: page.timeOf(modelData); onJump: seconds => player.seek(seconds) }
                        }
                        Label {
                            visible: page.part("Договорились").length > 0
                            text: "Договорились"
                            color: Theme.text
                            font.pixelSize: 15
                            font.weight: Font.DemiBold
                            topPadding: 6
                        }
                        Repeater {
                            model: page.allAgreed ? page.part("Договорились") : page.part("Договорились").slice(0, page.shownAgreed)
                            SummaryLine { body: modelData; bullet: true; at: page.timeOf(modelData); onJump: seconds => player.seek(seconds) }
                        }
                        Fold {
                            visible: page.part("Договорились").length > page.shownAgreed
                            open: page.allAgreed
                            text: page.allAgreed ? "Свернуть" : "Ещё " + (page.part("Договорились").length - page.shownAgreed)
                            onClicked: page.allAgreed = !page.allAgreed
                        }
                        Label {
                            visible: page.part("Решили не делать").length > 0
                            text: "Решили не делать"
                            color: Theme.text
                            font.pixelSize: 15
                            font.weight: Font.DemiBold
                            topPadding: 6
                        }
                        Repeater {
                            model: page.part("Решили не делать")
                            SummaryLine { body: modelData; bullet: true; at: page.timeOf(modelData); onJump: seconds => player.seek(seconds) }
                        }
                        Fold {
                            visible: page.part("Возможно, договорились").length > 0
                            open: page.maybeShown
                            text: "Возможно, договорились: " + page.part("Возможно, договорились").length + ", проверьте по записи"
                            onClicked: page.maybeShown = !page.maybeShown
                        }
                        Repeater {
                            model: page.maybeShown ? page.part("Возможно, договорились") : []
                            SummaryLine { body: modelData; bullet: true; at: page.timeOf(modelData); onJump: seconds => player.seek(seconds) }
                        }
                        Fold {
                            visible: page.part("Не решили").length > 0
                            open: page.openShown
                            text: "Возможно, не решили: " + page.part("Не решили").length + ", проверьте по записи"
                            onClicked: page.openShown = !page.openShown
                        }
                        Repeater {
                            model: page.openShown ? page.part("Не решили") : []
                            SummaryLine { body: modelData; bullet: true; at: page.timeOf(modelData); onJump: seconds => player.seek(seconds) }
                        }
                        Fold {
                            visible: page.restParts.length > 0
                            open: page.restShown
                            text: page.restParts.map(s => s.title).join(", ")
                            onClicked: page.restShown = !page.restShown
                        }
                        Repeater {
                            model: page.restShown ? page.restParts : []
                            Column {
                                width: parent ? parent.width : 0
                                spacing: 6
                                Label {
                                    visible: page.restParts.length > 1
                                    text: modelData.title
                                    color: Theme.text
                                    font.pixelSize: 15
                                    font.weight: Font.DemiBold
                                }
                                Repeater {
                                    model: modelData.lines
                                    SummaryLine { body: modelData; bullet: true }
                                }
                            }
                        }
                    }
                    RowLayout {
                        width: parent.width
                        visible: transcript.status === "queued" || transcript.status === "running"
                        spacing: 12
                        Label {
                            text: transcript.status === "running" ? "Расшифровываю" : "В очереди на расшифровку"
                            color: Theme.secondary
                            wrapMode: Text.Wrap
                        }
                        ProgressBar {
                            id: waiting
                            Layout.fillWidth: true
                            indeterminate: true
                        }
                    }
                    RowLayout {
                        width: parent.width
                        visible: transcript.status === "failed" || transcript.status === "canceled"
                        spacing: 12
                        Label {
                            Layout.fillWidth: true
                            text: transcript.problem || (transcript.status === "canceled" ? "Запись не расшифрована" : "Расшифровка остановлена")
                            color: transcript.problem ? Theme.recording : Theme.secondary
                            wrapMode: Text.Wrap
                        }
                        Button {
                            text: transcript.status === "canceled" && !transcript.problem ? "Расшифровать" : "Повторить"
                            highlighted: true
                            onClicked: page.retried(transcript.recordId)
                        }
                        Button {
                            text: "Удалить"
                            flat: true
                            onClicked: page.removed(transcript.recordId)
                        }
                    }
                }
            }

            delegate: Item {
                id: row
                required property int index
                required property double start
                required property string speaker
                required property string label
                required property string text
                required property int voice
                required property string time
                required property bool continues
                readonly property bool current: index === player.currentIndex
                property bool editing: false

                ListView.onPooled: editing = false

                width: ListView.view.width
                height: body.implicitHeight + (continues ? 10 : 22)

                Rectangle {
                    x: view.side - 14
                    y: 4
                    width: body.width + 28
                    height: row.height - 8
                    radius: 8
                    visible: row.current || row.editing
                    color: row.editing ? Theme.line : Theme.tints[row.voice]
                }

                Column {
                    id: body
                    x: view.side
                    y: row.continues ? 5 : 11
                    width: Math.min(Theme.column, row.width - 64)
                    spacing: 4

                    Row {
                        visible: !row.continues
                        spacing: 10
                        Label {
                            id: who
                            text: row.speaker
                            color: Theme.voices[row.voice]
                            font.pixelSize: 13
                            font.weight: Font.DemiBold
                            ToolTip.visible: whoHover.hovered
                            ToolTip.text: "Подписать голос"
                            ToolTip.delay: 600
                            Accessible.role: Accessible.Button
                            Accessible.name: "Подписать голос: " + row.speaker
                            Accessible.onPressAction: voiceDialog.ask(row.label, row.speaker, who)
                            TapHandler { onTapped: voiceDialog.ask(row.label, row.speaker, who) }
                            HoverHandler {
                                id: whoHover
                                cursorShape: Qt.PointingHandCursor
                            }
                        }
                        Label {
                            text: row.time
                            color: Theme.secondary
                            font.pixelSize: 12
                            font.features: { "tnum": 1 }
                        }
                    }
                    Text {
                        width: parent.width
                        visible: !row.editing
                        text: row.text
                        textFormat: Text.PlainText
                        wrapMode: Text.Wrap
                        color: Theme.text
                        font.family: Theme.serif
                        font.pixelSize: 17
                        lineHeight: 1.3

                        Accessible.role: Accessible.Button
                        Accessible.name: row.speaker + ", " + row.time + ": " + row.text
                        Accessible.onPressAction: player.seek(row.start)

                        // Щелчок - слушать с этой реплики, двойной - поправить текст. Первый щелчок двойного Qt тоже
                        // считает одиночным, поэтому звук - только если второго щелчка не было.
                        TapHandler {
                            onTapped: if (tapCount === 1) listenLater.restart()
                            onDoubleTapped: {
                                listenLater.stop()
                                row.editing = true
                            }
                        }
                        Timer {
                            id: listenLater
                            interval: Qt.styleHints.mouseDoubleClickInterval
                            onTriggered: player.seek(row.start)
                        }
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                    }
                    // Выгруженный Loader сохраняет прежнюю высоту: без visible под репликой осталось бы место правки.
                    Loader {
                        width: parent.width
                        active: row.editing
                        visible: row.editing
                        sourceComponent: Column {
                            spacing: 8
                            TextArea {
                                id: area
                                width: parent.width
                                text: row.text
                                wrapMode: TextEdit.Wrap
                                font.family: Theme.serif
                                font.pixelSize: 17
                                Component.onCompleted: {
                                    forceActiveFocus()
                                    cursorPosition = length
                                }
                                Keys.onEscapePressed: row.editing = false
                                Keys.onReturnPressed: event => {
                                    if (event.modifiers & Qt.ControlModifier) {
                                        transcript.edit(row.index, area.text)
                                        row.editing = false
                                    } else {
                                        event.accepted = false
                                    }
                                }
                            }
                            Row {
                                spacing: 8
                                Button {
                                    text: "Сохранить"
                                    highlighted: true
                                    onClicked: {
                                        transcript.edit(row.index, area.text)
                                        row.editing = false
                                    }
                                }
                                Button {
                                    text: "Отмена"
                                    flat: true
                                    onClicked: row.editing = false
                                }
                                Label {
                                    anchors.verticalCenter: parent.verticalCenter
                                    text: "Ctrl+Enter - сохранить, Esc - отмена"
                                    color: Theme.secondary
                                    font.pixelSize: 12
                                }
                            }
                        }
                    }
                }
            }
        }

        Loader {
            id: player
            readonly property int currentIndex: item ? item.currentIndex : -1
            function seek(seconds) {
                if (item)
                    item.seek(seconds)
            }
            Layout.fillWidth: true
            active: transcript.audio.toString() !== ""
            sourceComponent: PlayerBar {
                source: transcript.audio
                replies: transcript
                onCurrentIndexChanged: if (playing && !view.moving && currentIndex >= 0) view.positionViewAtIndex(currentIndex, ListView.Contain)
            }
        }
    }
}
