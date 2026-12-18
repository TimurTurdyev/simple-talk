import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Корзина: вернуть или удалить насовсем; через 30 дней записи удаляются сами.
Item {
    id: page
    signal notice(string text)
    property string confirm

    function restore(id) {
        Api.call("POST", "/records/" + id + "/restore", {}, ok => {
            trash.reload()
            page.notice(ok ? "Запись вернулась" : "Запись не вернулась")
        })
    }
    function purge(id) {
        confirm = ""
        Api.call("DELETE", "/records/" + id + "?forever=1", {}, ok => {
            trash.reload()
            page.notice(ok ? "Удалено насовсем" : "Не удалилось")
        })
    }

    Feed {
        id: trash
        path: "/trash"
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: trash.items
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        header: PageHeader {
            width: list.width
            title: "Корзина"
            subtitle: trash.items.length > 0 ? "Записи лежат здесь 30 дней, потом удаляются сами."
                                             : trash.loaded ? "Корзина пуста" : ""
        }

        delegate: Item {
            id: card
            required property var modelData
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            width: ListView.view.width
            height: row.implicitHeight + 16

            Rectangle {
                x: card.side - 14
                y: 3
                width: row.width + 28
                height: card.height - 6
                radius: 8
                color: hover.hovered ? Theme.line : "transparent"
            }
            RowLayout {
                id: row
                x: card.side
                y: 8
                width: Math.min(Theme.column, card.width - 64)
                spacing: 8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Label {
                        Layout.fillWidth: true
                        text: card.modelData.title
                        color: Theme.text
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                        elide: Text.ElideRight
                    }
                    Label {
                        text: Platform.when(card.modelData.recorded) + (card.modelData.duration > 0 ? ", " + Platform.span(card.modelData.duration) : "")
                        color: Theme.secondary
                        font.pixelSize: 12
                    }
                }
                Button {
                    text: "Вернуть"
                    onClicked: page.restore(card.modelData.id)
                }
                Button {
                    flat: true
                    text: page.confirm === card.modelData.id ? "Точно удалить?" : "Удалить насовсем"
                    onClicked: {
                        if (page.confirm === card.modelData.id)
                            page.purge(card.modelData.id)
                        else
                            page.confirm = card.modelData.id
                    }
                }
            }
            HoverHandler { id: hover }
        }
    }
}
