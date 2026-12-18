import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import SimpleTalk

Rectangle {
    id: panel
    property Records model
    property string current
    property string section
    signal opened(string id)
    signal navigate(string key)
    signal record()
    property bool recording

    function pick() {
        picker.open()
    }

    // Внутри встроенного компонента id файла не видны: выделение и нажатие задаются снаружи.
    component NavItem: Item {
        id: nav
        property string glyph
        property string label
        property bool selected
        signal chosen()

        implicitHeight: 36
        Layout.fillWidth: true

        Rectangle {
            anchors.fill: parent
            anchors.leftMargin: 8
            anchors.rightMargin: 8
            radius: 6
            color: nav.selected ? Theme.tints[0] : navHover.hovered ? Theme.line : "transparent"
        }
        Row {
            x: 20
            anchors.verticalCenter: parent.verticalCenter
            spacing: 12
            Icon {
                anchors.verticalCenter: parent.verticalCenter
                glyph: nav.glyph
                color: nav.selected ? Theme.ink : Theme.text
            }
            Label {
                anchors.verticalCenter: parent.verticalCenter
                text: nav.label
                color: nav.selected ? Theme.ink : Theme.text
                font.pixelSize: 14
                font.weight: nav.selected ? Font.DemiBold : Font.Normal
            }
        }
        Accessible.role: Accessible.Button
        Accessible.name: nav.label
        Accessible.onPressAction: nav.chosen()
        HoverHandler {
            id: navHover
            cursorShape: Qt.PointingHandCursor
        }
        TapHandler { onTapped: nav.chosen() }
    }

    color: Theme.shelf

    FileDialog {
        id: picker
        title: "Добавить записи"
        fileMode: FileDialog.OpenFiles
        nameFilters: ["Звук и видео (*.m4a *.mp3 *.wav *.ogg *.op?s *.oga *.flac *.aac *.amr *.wma *.mp4 *.webm *.mkv *.mov)",
                      "Все файлы (*)"]
        onAccepted: panel.model.add(selectedFiles)
    }

    ColumnLayout {
        anchors.fill: parent
        anchors.topMargin: 14
        anchors.bottomMargin: 10
        spacing: 14

        Button {
            Layout.fillWidth: true
            Layout.leftMargin: 12
            Layout.rightMargin: 12
            visible: Api.canRecord
            enabled: Api.ready && !panel.recording
            onClicked: panel.record()
            Accessible.name: "Записать созвон"
            contentItem: Row {
                spacing: 10
                leftPadding: 4
                Rectangle {
                    anchors.verticalCenter: parent.verticalCenter
                    width: 10
                    height: 10
                    radius: 5
                    color: Theme.recording
                }
                Label {
                    anchors.verticalCenter: parent.verticalCenter
                    text: panel.recording ? "Идёт запись" : "Записать созвон"
                    color: Theme.text
                    font.pixelSize: 14
                }
            }
        }

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            NavItem { glyph: "\uE80F"; label: "Обзор"; selected: panel.section === "overview"; onChosen: panel.navigate("overview") }
            NavItem { glyph: "\uE721"; label: "Спросить"; selected: panel.section === "ask"; onChosen: panel.navigate("ask") }
            NavItem { glyph: "\uE9D5"; label: "Задачи"; selected: panel.section === "tasks"; onChosen: panel.navigate("tasks") }
            NavItem { glyph: "\uE716"; label: "Люди"; selected: panel.section === "people"; onChosen: panel.navigate("people") }
            NavItem { glyph: "\uE8B7"; label: "Темы"; selected: panel.section === "topics"; onChosen: panel.navigate("topics") }
        }

        RowLayout {
            Layout.leftMargin: 20
            Layout.rightMargin: 16
            spacing: 8
            Label {
                text: "Записи"
                color: Theme.text
                font.family: Theme.serif
                font.pixelSize: 24
                font.bold: true
            }
            Label {
                text: panel.model && panel.model.count > 0 ? panel.model.count : ""
                color: Theme.secondary
                font.pixelSize: 14
                Layout.alignment: Qt.AlignBaseline
            }
            Item { Layout.fillWidth: true }
            Button {
                text: "Добавить"
                highlighted: true
                enabled: Api.ready
                onClicked: picker.open()
            }
        }

        TextField {
            id: search
            Layout.fillWidth: true
            Layout.leftMargin: 16
            Layout.rightMargin: 16
            placeholderText: "Найти в записях"
            Accessible.name: "Найти в записях"
            onTextChanged: searchLater.restart()
            Timer {
                id: searchLater
                interval: 250
                onTriggered: panel.model.search(search.text)
            }
        }

        ListView {
            id: list
            Layout.fillWidth: true
            Layout.fillHeight: true
            clip: true
            model: panel.model
            spacing: 2
            reuseItems: true
            boundsBehavior: Flickable.StopAtBounds
            ScrollBar.vertical: ScrollBar {}

            Label {
                anchors.fill: parent
                anchors.margins: 24
                visible: list.count === 0 && Api.ready
                text: search.text !== "" ? "Ничего не нашлось" : "Перетащите сюда записи разговоров\nили нажмите «Добавить»"
                color: Theme.secondary
                horizontalAlignment: Text.AlignHCenter
                verticalAlignment: Text.AlignVCenter
                wrapMode: Text.Wrap
            }

            delegate: Item {
                id: item
                required property string recordId
                required property string title
                required property string when
                required property string span
                required property string status
                required property double progress
                required property string problem
                readonly property bool selected: panel.section === "record" && panel.current === recordId

                width: ListView.view.width
                height: body.implicitHeight + 20

                Rectangle {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    radius: 8
                    color: item.selected ? Theme.tints[0] : hover.hovered ? Theme.line : "transparent"
                }

                ColumnLayout {
                    id: body
                    x: 20
                    y: 10
                    width: item.width - 40
                    spacing: 4

                    Label {
                        Layout.fillWidth: true
                        text: item.title
                        color: Theme.text
                        font.pixelSize: 14
                        font.weight: Font.DemiBold
                        wrapMode: Text.Wrap
                        maximumLineCount: 2
                        elide: Text.ElideRight
                    }
                    RowLayout {
                        Layout.fillWidth: true
                        Label {
                            text: item.status === "queued" ? "В очереди"
                                : item.status === "running" ? "Расшифровываю" : item.when
                            color: Theme.secondary
                            font.pixelSize: 12
                        }
                        Item { Layout.fillWidth: true }
                        Label {
                            text: item.span
                            color: Theme.secondary
                            font.pixelSize: 12
                            font.features: { "tnum": 1 }
                        }
                    }
                    // Только у той, что расшифровывается: полоса "в очереди" у каждой - лишняя перерисовка на слабом компьютере.
                    ProgressBar {
                        Layout.fillWidth: true
                        visible: item.status === "running"
                        indeterminate: item.progress < 0
                        value: Math.max(0, item.progress)
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: item.status === "failed"
                        text: item.problem || "Не удалось обработать"
                        color: Theme.recording
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                        maximumLineCount: 3
                        elide: Text.ElideRight
                    }
                }

                Accessible.role: Accessible.ListItem
                Accessible.name: item.title
                Accessible.onPressAction: panel.opened(item.recordId)
                HoverHandler { id: hover }
                TapHandler { onTapped: panel.opened(item.recordId) }
            }
        }

        Label {
            Layout.leftMargin: 20
            visible: !Api.ready && Api.problem !== ""
            text: Api.problem
            color: Theme.secondary
            font.pixelSize: 12
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            NavItem { glyph: "\uE8EA"; label: "Телефон"; selected: panel.section === "phone"; onChosen: panel.navigate("phone") }
            NavItem { glyph: "\uE74D"; label: "Корзина"; selected: panel.section === "trash"; onChosen: panel.navigate("trash") }
            NavItem { glyph: "\uE713"; label: "Настройки"; selected: panel.section === "settings"; onChosen: panel.navigate("settings") }
        }
    }
}
