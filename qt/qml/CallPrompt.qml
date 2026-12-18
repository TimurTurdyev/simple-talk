import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtQuick.Window
import SimpleTalk

// Другое приложение начало созвон: в углу экрана спросить, записать ли его. Видно и при окне в трее, фокус не забирает.
Window {
    id: prompt
    property var call: null
    signal record(string app)

    function ask(d) {
        call = d
        x = Screen.virtualX + Screen.desktopAvailableWidth - width - 16
        y = Screen.virtualY + Screen.desktopAvailableHeight - height - 16
        visible = true
    }
    // Пустой app - закрыть в любом случае.
    function dismiss(app) {
        if (call && app !== "" && call.app !== app)
            return
        visible = false
        call = null
    }

    flags: Qt.Tool | Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint | Qt.WindowDoesNotAcceptFocus
    width: 380
    height: body.implicitHeight + 32
    color: Theme.card
    title: "Simple Talk: созвон"

    Rectangle {
        anchors.fill: parent
        color: "transparent"
        border.color: Theme.line
    }
    ColumnLayout {
        id: body
        x: 16
        y: 16
        width: parent.width - 32
        spacing: 4

        Label {
            Layout.fillWidth: true
            text: (prompt.call ? prompt.call.name : "") + " использует микрофон"
            color: Theme.text
            font.pixelSize: 15
            font.weight: Font.DemiBold
            wrapMode: Text.Wrap
        }
        Label {
            Layout.fillWidth: true
            text: "Записать созвон и расшифровать? Запись остановится сама, когда созвон кончится."
            color: Theme.secondary
            wrapMode: Text.Wrap
        }
        RowLayout {
            Layout.topMargin: 10
            Layout.alignment: Qt.AlignRight
            spacing: 8
            Button {
                text: "Не сейчас"
                flat: true
                onClicked: prompt.dismiss("")
            }
            Button {
                text: "Записать"
                highlighted: true
                onClicked: {
                    const app = prompt.call ? prompt.call.app : ""
                    prompt.dismiss("")
                    prompt.record(app)
                }
            }
        }
    }
}
