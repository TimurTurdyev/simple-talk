import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Темы: проекты, клиенты, дела.
Item {
    id: page
    signal openRecord(string id, real at)
    property Records records
    property string editing
    property string expanded

    function create(name) {
        if (name.trim() !== "")
            Api.call("POST", "/topics", { text: name.trim() }, () => topics.reload())
    }
    function rename(id, name) {
        if (name.trim() !== "")
            Api.call("PATCH", "/topics/" + id, { name: name.trim() }, () => topics.reload())
        editing = ""
    }
    function remove(id) {
        Api.call("DELETE", "/topics/" + id, {}, () => topics.reload())
    }

    Feed {
        id: topics
        path: "/topics"
    }
    Feed {
        id: todos
        path: "/todos"
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: topics.items
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        header: PageHeader {
            width: list.width
            title: "Темы"
            subtitle: "Проекты, клиенты, дела: чтобы разговоры и задачи по ним были вместе."
            TextField {
                width: parent.width
                placeholderText: "Новая тема: напишите и нажмите Enter"
                Accessible.name: "Новая тема"
                onAccepted: {
                    page.create(text)
                    text = ""
                }
            }
        }

        delegate: Item {
            id: topic
            required property var modelData
            readonly property bool editing: page.editing === modelData.id
            readonly property bool open: page.expanded === modelData.id
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            width: ListView.view.width
            height: row.implicitHeight + inside.implicitHeight + 16

            Rectangle {
                x: topic.side - 14
                y: 3
                width: row.width + 28
                height: topic.height - 6
                radius: 8
                color: topic.open ? Theme.tints[0] : hover.hovered ? Theme.line : "transparent"
            }
            RowLayout {
                id: row
                x: topic.side
                y: 8
                width: Math.min(Theme.column, topic.width - 64)
                spacing: 8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    visible: !topic.editing
                    Label {
                        Layout.fillWidth: true
                        text: topic.modelData.name
                        color: Theme.text
                        font.family: Theme.serif
                        font.pixelSize: 18
                        font.bold: true
                        wrapMode: Text.Wrap
                        Accessible.role: Accessible.Button
                        Accessible.name: topic.modelData.name
                        Accessible.onPressAction: page.expanded = topic.open ? "" : topic.modelData.id
                        TapHandler { onTapped: page.expanded = topic.open ? "" : topic.modelData.id }
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                    }
                    Label {
                        Layout.fillWidth: true
                        readonly property var names: topic.modelData.people.filter(p => !p.deleted).map(p => p.name)
                        visible: names.length > 0
                        text: names.join(", ")
                        color: Theme.secondary
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                    }
                }
                TextField {
                    Layout.fillWidth: true
                    visible: topic.editing
                    text: topic.modelData.name
                    onVisibleChanged: if (visible) { forceActiveFocus(); selectAll() }
                    onAccepted: page.rename(topic.modelData.id, text)
                    Keys.onEscapePressed: page.editing = ""
                }
                Button {
                    visible: hover.hovered && !topic.editing
                    flat: true
                    text: "Переименовать"
                    onClicked: page.editing = topic.modelData.id
                }
                Button {
                    visible: hover.hovered && !topic.editing
                    flat: true
                    text: "Удалить"
                    onClicked: page.remove(topic.modelData.id)
                }
            }
            Column {
                id: inside
                x: topic.side
                y: row.y + row.height + 6
                width: row.width
                visible: topic.open
                height: visible ? implicitHeight : 0
                spacing: 4

                readonly property var talks: topic.open && page.records ? page.records.rows.filter(r => r.topic === topic.modelData.id) : []
                readonly property var tasks: topic.open ? todos.items.filter(t => t.topic === topic.modelData.id && !t.deleted) : []

                Label {
                    text: inside.talks.length > 0 ? "Разговоры" : "Разговоров в теме пока нет: тема ставится на странице записи"
                    color: Theme.secondary
                    font.pixelSize: 12
                }
                Repeater {
                    model: inside.talks
                    delegate: Label {
                        required property var modelData
                        text: modelData.title + "   " + Platform.when(new Date(modelData.recorded).toISOString())
                        color: Theme.ink
                        font.pixelSize: 14
                        Accessible.role: Accessible.Button
                        Accessible.name: modelData.title
                        Accessible.onPressAction: page.openRecord(modelData.id, -1)
                        TapHandler { onTapped: page.openRecord(parent.modelData.id, -1) }
                        HoverHandler { cursorShape: Qt.PointingHandCursor }
                    }
                }
                Label {
                    visible: inside.tasks.length > 0
                    topPadding: 6
                    text: "Задачи"
                    color: Theme.secondary
                    font.pixelSize: 12
                }
                Repeater {
                    model: inside.tasks
                    delegate: CheckBox {
                        required property var modelData
                        text: modelData.title
                        checked: modelData.done
                        onCheckedChanged: if (checked !== modelData.done) Api.call("PATCH", "/todos/" + modelData.id, { done: checked }, () => todos.reload())
                    }
                }
            }
            HoverHandler { id: hover }
        }
    }
}
