import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Идёт запись созвона: время, уровни своего голоса и собеседника, пометка, пауза, остановка.
Rectangle {
    id: bar
    property var status: ({ state: "idle" })
    readonly property bool active: status.state !== "idle"
    signal stopped(string recordId)
    signal notice(string text)

    // body для start - {"app": ...}: созвон, замеченный по микрофону.
    function command(action, body) {
        Api.call("POST", "/rec/" + action, body || {}, (ok, data) => {
            if (!ok)
                bar.notice(data && data.error ? data.error : "Запись не ответила")
            else if (action === "stop" && data.record)
                bar.stopped(data.record)
        })
    }

    visible: active || (status.error || "") !== ""
    implicitHeight: visible ? content.implicitHeight + 24 : 0
    color: Qt.rgba(0.90, 0.28, 0.29, Theme.dark ? 0.16 : 0.08)

    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.line }

    component Meter: Row {
        property string label
        property real level
        spacing: 6
        Label {
            anchors.verticalCenter: parent.verticalCenter
            text: parent.label
            color: Theme.secondary
            font.pixelSize: 12
        }
        Rectangle {
            anchors.verticalCenter: parent.verticalCenter
            width: 70
            height: 6
            radius: 3
            color: Theme.line
            Rectangle {
                width: parent.width * Math.min(1, Math.sqrt(Math.max(0, parent.parent.level)))
                height: parent.height
                radius: 3
                color: Theme.voices[1]
            }
        }
    }

    ColumnLayout {
        id: content
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 24
        anchors.rightMargin: 24
        spacing: 6

        RowLayout {
            Layout.fillWidth: true
            spacing: 14
            visible: bar.active

            Rectangle {
                width: 12
                height: 12
                radius: 6
                color: Theme.recording
                opacity: bar.status.state === "recording" ? 1 : 0.4
                SequentialAnimation on opacity {
                    running: bar.status.state === "recording"
                    loops: Animation.Infinite
                    NumberAnimation { to: 0.35; duration: 700 }
                    NumberAnimation { to: 1; duration: 700 }
                }
            }
            Label {
                text: (bar.status.state === "paused" ? "Пауза " : bar.status.state === "saving" ? "Сохраняю " : "Запись ")
                      + Platform.clock(bar.status.elapsed || 0)
                color: Theme.text
                font.pixelSize: 15
                font.weight: Font.DemiBold
                font.features: { "tnum": 1 }
            }
            Meter { label: "Я"; level: bar.status.mic || 0 }
            Meter { label: "Собеседник"; level: bar.status.system || 0 }
            Item { Layout.fillWidth: true }
            Button {
                text: "Пометка"
                flat: true
                enabled: bar.status.state === "recording"
                onClicked: {
                    bar.command("mark")
                    bar.notice("Пометка на " + Platform.clock(bar.status.elapsed || 0))
                }
            }
            Button {
                text: bar.status.state === "paused" ? "Продолжить" : "Пауза"
                flat: true
                enabled: bar.status.state === "recording" || bar.status.state === "paused"
                onClicked: bar.command(bar.status.state === "paused" ? "resume" : "pause")
            }
            Button {
                text: "Остановить"
                highlighted: true
                enabled: bar.status.state !== "saving" && bar.status.state !== "starting"
                onClicked: bar.command("stop")
            }
        }
        Label {
            Layout.fillWidth: true
            visible: text !== ""
            text: bar.status.error || bar.status.hint || ""
            color: bar.status.error ? Theme.recording : Theme.secondary
            font.pixelSize: 12
            wrapMode: Text.Wrap
        }
    }
}
