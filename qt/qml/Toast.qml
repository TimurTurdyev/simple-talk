import QtQuick
import QtQuick.Controls
import SimpleTalk

// Сообщение внизу окна; у удаления - "Вернуть".
Rectangle {
    id: toast
    property string undo
    signal undone(string id)

    function show(text, undoId) {
        message.text = text
        undo = undoId || ""
        visible = true
        opacity = 1
        hide.restart()
    }

    visible: false
    opacity: 0
    radius: 8
    color: Theme.dark ? "#2C2F47" : "#23263A"
    implicitWidth: row.implicitWidth + 36
    implicitHeight: 44

    Behavior on opacity { NumberAnimation { duration: 160 } }
    onOpacityChanged: if (opacity === 0) visible = false

    Row {
        id: row
        anchors.centerIn: parent
        spacing: 18
        Label {
            id: message
            anchors.verticalCenter: parent.verticalCenter
            color: "#F4F5FB"
            font.pixelSize: 14
        }
        Label {
            anchors.verticalCenter: parent.verticalCenter
            visible: toast.undo !== ""
            text: "Вернуть"
            color: "#9AA6F5"
            font.pixelSize: 14
            font.weight: Font.DemiBold
            Accessible.role: Accessible.Button
            Accessible.name: "Вернуть"
            Accessible.onPressAction: {
                toast.undone(toast.undo)
                toast.opacity = 0
            }
            TapHandler {
                onTapped: {
                    toast.undone(toast.undo)
                    toast.opacity = 0
                }
            }
            HoverHandler { cursorShape: Qt.PointingHandCursor }
        }
    }

    // Пока мышь над сообщением, оно не прячется: человек тянется к "Вернуть".
    HoverHandler { id: over }
    Timer {
        id: hide
        interval: 8000
        onTriggered: over.hovered ? restart() : toast.opacity = 0
    }
}
