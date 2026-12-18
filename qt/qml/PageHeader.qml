import QtQuick
import QtQuick.Controls
import SimpleTalk

// Заголовок страницы раздела над колонкой читаемой ширины.
Item {
    id: header
    property string title
    property string subtitle
    default property alias extra: more.data
    readonly property real side: Math.max(32, (width - Theme.column) / 2)

    implicitHeight: column.implicitHeight

    Column {
        id: column
        x: header.side
        width: Math.min(Theme.column, header.width - 64)
        topPadding: 36
        bottomPadding: 20
        spacing: 8

        Label {
            width: parent.width
            text: header.title
            color: Theme.text
            font.family: Theme.serif
            font.pixelSize: 30
            font.bold: true
            wrapMode: Text.Wrap
        }
        Label {
            width: parent.width
            visible: text !== ""
            text: header.subtitle
            color: Theme.secondary
            font.pixelSize: 13
            wrapMode: Text.Wrap
        }
        Column {
            id: more
            width: parent.width
            topPadding: 6
            spacing: 8
        }
    }
}
