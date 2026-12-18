import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Задачи: открытые сверху, сделанные ниже; новая - одной строкой.
Item {
    id: page
    signal openRecord(string id, real at)
    readonly property var open: todos.items.filter(t => !t.done && !t.deleted)
    readonly property var closed: todos.items.filter(t => t.done && !t.deleted)

    // Срок из самой строки, как на Маке: "Позвонить Фёдору в пятницу" - задача "Позвонить Фёдору" до пятницы.
    property var parsed: null
    property bool keepDue: true

    function add(text) {
        const line = text.trim()
        if (line === "")
            return
        const p = keepDue && parsed && parsed.dueOn && parsed.line === line ? parsed : null
        Api.call("POST", "/todos", p ? { title: p.title, dueOn: p.dueOn } : { title: line }, () => todos.reload())
        parsed = null
        keepDue = true
    }
    function parse(text) {
        const line = text.trim()
        if (line === "") {
            parsed = null
            keepDue = true
            return
        }
        Api.call("GET", "/todos/parse?text=" + encodeURIComponent(line), {}, (ok, data) => {
            if (ok)
                page.parsed = Object.assign({ line: line }, data)
        })
    }
    function setDone(id, done) {
        Api.call("PATCH", "/todos/" + id, { done: done }, () => todos.reload())
    }
    function remove(id) {
        Api.call("DELETE", "/todos/" + id, {}, () => todos.reload())
    }

    Feed {
        id: todos
        path: "/todos"
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: page.open.concat(page.closed)
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        header: PageHeader {
            width: list.width
            title: "Задачи"
            subtitle: page.open.length > 0 ? Platform.count(page.open.length, "открытая задача", "открытые задачи", "открытых задач")
                                           : todos.loaded ? "Открытых задач нет" : ""
            TextField {
                id: draft
                width: parent.width
                placeholderText: "Новая задача: напишите и нажмите Enter"
                Accessible.name: "Новая задача"
                onTextChanged: parseLater.restart()
                onAccepted: {
                    parseLater.stop()
                    page.add(text)
                    text = ""
                }
                Timer {
                    id: parseLater
                    interval: 150
                    onTriggered: page.parse(draft.text)
                }
            }
            Row {
                visible: page.keepDue && !!page.parsed && !!page.parsed.dueOn && page.parsed.line === draft.text.trim()
                spacing: 8
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: page.parsed && page.parsed.dueOn ? "срок " + Platform.day(page.parsed.dueOn) : ""
                    color: Theme.voices[3]
                    font.pixelSize: 12
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: page.parsed && page.parsed.phrase ? "из слов «" + page.parsed.phrase + "»" : ""
                    color: Theme.secondary
                    font.pixelSize: 12
                }
                Button {
                    anchors.verticalCenter: parent.verticalCenter
                    text: "Без срока"
                    flat: true
                    font.pixelSize: 12
                    ToolTip.visible: hovered
                    ToolTip.text: "Слова останутся в названии"
                    onClicked: page.keepDue = false
                }
            }
        }

        delegate: Item {
            id: task
            required property var modelData
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            width: ListView.view.width
            height: row.implicitHeight + 14

            Rectangle {
                x: task.side - 14
                y: 2
                width: row.width + 28
                height: task.height - 4
                radius: 8
                color: hover.hovered ? Theme.line : "transparent"
            }
            RowLayout {
                id: row
                x: task.side - 6
                y: 7
                width: Math.min(Theme.column, task.width - 64) + 6
                spacing: 8

                CheckBox {
                    checked: task.modelData.done
                    // Не onToggled: отметка через специальные возможности его не вызывает.
                    onCheckedChanged: if (checked !== task.modelData.done) page.setDone(task.modelData.id, checked)
                    Accessible.name: (checked ? "Сделано: " : "Сделать: ") + task.modelData.title
                }
                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Label {
                        Layout.fillWidth: true
                        text: task.modelData.title
                        color: task.modelData.done ? Theme.secondary : Theme.text
                        font.pixelSize: 15
                        font.strikeout: task.modelData.done
                        wrapMode: Text.Wrap
                    }
                    Label {
                        Layout.fillWidth: true
                        readonly property var parts: [
                            task.modelData.dueOn ? "до " + Platform.day(task.modelData.dueOn) + (task.modelData.dueTime ? ", " + task.modelData.dueTime : "") : "",
                            task.modelData.person ? task.modelData.person.name : ""
                        ].filter(p => p !== "")
                        visible: parts.length > 0
                        text: parts.join(", ")
                        color: Theme.secondary
                        font.pixelSize: 12
                    }
                }
                Button {
                    visible: !!task.modelData.record
                    flat: true
                    text: "Из разговора"
                    onClicked: page.openRecord(task.modelData.record, task.modelData.at === undefined || task.modelData.at === null ? -1 : task.modelData.at)
                }
                Button {
                    visible: hover.hovered
                    flat: true
                    text: "Удалить"
                    onClicked: page.remove(task.modelData.id)
                }
            }
            HoverHandler { id: hover }
        }
    }
}
