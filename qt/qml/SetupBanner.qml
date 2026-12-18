import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Компонентов для расшифровки нет - скачать по кнопке, один раз.
Rectangle {
    id: banner
    required property Setup setup

    visible: setup.known && !setup.ready
    implicitHeight: visible ? content.implicitHeight + 28 : 0
    color: Theme.tints[3]

    Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.line }

    RowLayout {
        id: content
        anchors.verticalCenter: parent.verticalCenter
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.leftMargin: 24
        anchors.rightMargin: 24
        spacing: 16

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            Label {
                Layout.fillWidth: true
                text: banner.setup.running ? "Скачиваю компоненты для расшифровки"
                                           : "Для расшифровки нужны компоненты: около 1,6 ГБ, один раз"
                color: Theme.text
                font.pixelSize: 14
                font.weight: Font.DemiBold
                wrapMode: Text.Wrap
            }
            Label {
                Layout.fillWidth: true
                readonly property bool failed: banner.setup.problem !== ""
                visible: text !== ""
                text: failed ? banner.setup.problem : banner.setup.running ? banner.setup.line : "Скачивание только по этой кнопке, дальше всё работает без сети."
                color: failed ? Theme.recording : Theme.secondary
                font.pixelSize: 13
                elide: Text.ElideRight
            }
        }
        BusyIndicator {
            visible: banner.setup.running
            running: visible
            implicitWidth: 28
            implicitHeight: 28
        }
        Button {
            visible: !banner.setup.running
            text: banner.setup.problem !== "" ? "Повторить" : "Скачать"
            highlighted: true
            onClicked: banner.setup.start()
        }
    }
}
