import QtQuick
import QtQuick.Controls
import SimpleTalk

// Люди из подписанных голосов и номеров: сколько говорили и последние разговоры.
Item {
    id: page
    signal openRecord(string id, real at)
    property Records records
    property string expanded
    property string renaming

    function rename(from, to) {
        renaming = ""
        if (to.trim() !== "" && to.trim() !== from)
            Api.call("POST", "/people/rename", { from: from, to: to.trim() }, () => people.reload())
    }

    Feed {
        id: people
        path: "/people"
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: people.items
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        header: PageHeader {
            width: list.width
            title: "Люди"
            subtitle: people.items.length > 0 ? Platform.count(people.items.length, "человек", "человека", "человек") + " в разговорах"
                                              : people.loaded ? "Подпишите голоса в записях - здесь появятся люди и разговоры с ними" : ""
        }

        delegate: Item {
            id: person
            required property var modelData
            readonly property bool open: page.expanded === modelData.name
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            width: ListView.view.width
            height: box.implicitHeight + 18

            Rectangle {
                x: person.side - 14
                y: 3
                width: box.width + 28
                height: person.height - 6
                radius: 8
                color: person.open ? Theme.tints[0] : hover.hovered ? Theme.line : "transparent"
            }
            Column {
                id: box
                x: person.side
                y: 9
                width: Math.min(Theme.column, person.width - 64)
                spacing: 3

                TextField {
                    width: parent.width
                    visible: page.renaming === person.modelData.name
                    text: person.modelData.name
                    Accessible.name: "Новое имя"
                    onVisibleChanged: if (visible) { forceActiveFocus(); selectAll() }
                    onAccepted: page.rename(person.modelData.name, text)
                    Keys.onEscapePressed: page.renaming = ""
                }
                Label {
                    width: parent.width
                    visible: page.renaming !== person.modelData.name
                    text: person.modelData.name
                    color: Theme.text
                    font.family: Theme.serif
                    font.pixelSize: 19
                    font.bold: true
                    TapHandler { onTapped: page.expanded = person.open ? "" : person.modelData.name }
                    HoverHandler { cursorShape: Qt.PointingHandCursor }
                    Accessible.role: Accessible.Button
                    Accessible.name: person.modelData.name
                    Accessible.onPressAction: page.expanded = person.open ? "" : person.modelData.name
                }
                Label {
                    width: parent.width
                    text: Platform.count(person.modelData.records.length, "разговор", "разговора", "разговоров")
                          + ", последний " + Platform.day(person.modelData.last) + ", всего " + Platform.span(person.modelData.seconds)
                    color: Theme.secondary
                    font.pixelSize: 12
                }
                Label {
                    width: parent.width
                    visible: text !== ""
                    text: person.modelData.numbers.filter(n => n !== person.modelData.name).join(", ")
                    color: Theme.secondary
                    font.pixelSize: 12
                }
                Column {
                    visible: person.open
                    topPadding: 6
                    spacing: 4
                    Repeater {
                        model: person.open ? person.modelData.records.slice(0, 15) : []
                        delegate: Label {
                            required property string modelData
                            text: (page.records ? page.records.titleOf(modelData) : "") || "Запись"
                            color: Theme.ink
                            font.pixelSize: 14
                            TapHandler { onTapped: page.openRecord(parent.modelData, -1) }
                            HoverHandler { cursorShape: Qt.PointingHandCursor }
                            Accessible.role: Accessible.Button
                            Accessible.name: text
                            Accessible.onPressAction: page.openRecord(modelData, -1)
                        }
                    }
                }
            }
            Button {
                anchors.right: box.right
                y: 6
                visible: hover.hovered && page.renaming === ""
                flat: true
                text: "Переименовать"
                onClicked: page.renaming = person.modelData.name
            }
            HoverHandler { id: hover }
        }
    }
}
