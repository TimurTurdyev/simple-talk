import QtQuick
import QtQuick.Controls
import SimpleTalk

// Поиск по смыслу в разговорах; щелчок по найденному - запись с этого места.
Item {
    id: page
    signal openRecord(string id, real at)
    property var answer: null
    property bool asking: false
    property string problem

    function ask(question) {
        if (question.trim() === "")
            return
        asking = true
        problem = ""
        Api.call("POST", "/ask", { question: question.trim() }, (ok, data) => {
            asking = false
            answer = ok ? data : null
            if (!ok)
                problem = data && data.error ? data.error : "Поиск не ответил"
        })
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: page.answer ? page.answer.sources : []
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        header: PageHeader {
            width: list.width
            title: "Спросить"
            subtitle: "Найдёт место в разговорах по смыслу, даже если там звучали другие слова."

            TextField {
                width: parent.width
                placeholderText: "Например: когда договорились созвониться"
                Accessible.name: "Вопрос"
                onAccepted: page.ask(text)
            }
            Label {
                visible: page.asking
                text: "Ищу…"
                color: Theme.secondary
            }
            Label {
                width: parent.width
                visible: page.problem !== ""
                text: page.problem
                color: Theme.recording
                wrapMode: Text.Wrap
            }
            Label {
                width: parent.width
                visible: text !== ""
                text: page.answer ? page.answer.text : ""
                color: Theme.text
                font.family: Theme.serif
                font.pixelSize: 17
                lineHeight: 1.3
                wrapMode: Text.Wrap
            }
            Label {
                visible: page.answer !== null && page.answer.sources.length === 0
                text: "Ничего похожего не нашлось"
                color: Theme.secondary
            }
        }

        delegate: Item {
            id: hit
            required property var modelData
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            width: ListView.view.width
            height: box.implicitHeight + 16

            Rectangle {
                x: hit.side - 14
                y: 4
                width: box.width + 28
                height: hit.height - 8
                radius: 8
                color: hover.hovered ? Theme.line : "transparent"
            }
            Column {
                id: box
                x: hit.side
                y: 8
                width: Math.min(Theme.column, hit.width - 64)
                spacing: 4
                Row {
                    spacing: 10
                    Label {
                        text: hit.modelData.title
                        color: Theme.ink
                        font.pixelSize: 13
                        font.weight: Font.DemiBold
                    }
                    Label {
                        text: Platform.day(hit.modelData.date) + ", " + Platform.clock(hit.modelData.passage.start)
                        color: Theme.secondary
                        font.pixelSize: 12
                    }
                }
                Text {
                    width: parent.width
                    text: hit.modelData.passage.text
                    textFormat: Text.PlainText
                    wrapMode: Text.Wrap
                    maximumLineCount: 6
                    elide: Text.ElideRight
                    color: Theme.text
                    font.family: Theme.serif
                    font.pixelSize: 16
                    lineHeight: 1.3
                }
            }

            Accessible.role: Accessible.Button
            Accessible.name: hit.modelData.title + ": " + hit.modelData.passage.text
            Accessible.onPressAction: page.openRecord(hit.modelData.record, hit.modelData.passage.start)
            HoverHandler {
                id: hover
                cursorShape: Qt.PointingHandCursor
            }
            TapHandler { onTapped: page.openRecord(hit.modelData.record, hit.modelData.passage.start) }
        }
    }
}
