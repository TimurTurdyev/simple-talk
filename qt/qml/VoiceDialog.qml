import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Подписать голос: щелчок по имени над репликой.
Popup {
    id: popup
    property string label
    signal renamed(string label, string name)

    function ask(label, name, near) {
        popup.label = label
        field.text = name === label ? "" : name
        const p = near.mapToItem(parent, 0, near.height + 6)
        x = Math.min(p.x, parent.width - width - 16)
        y = Math.min(p.y, parent.height - height - 16)
        open()
        field.forceActiveFocus()
        field.selectAll()
    }

    function apply() {
        renamed(label, field.text)
        close()
    }

    padding: 14
    modal: false
    focus: true

    ColumnLayout {
        spacing: 10
        Label {
            text: "Кто это?"
            font.weight: Font.DemiBold
        }
        TextField {
            id: field
            Layout.preferredWidth: 280
            placeholderText: popup.label
            Accessible.name: "Имя голоса"
            onAccepted: popup.apply()
        }
        RowLayout {
            spacing: 8
            Button {
                text: "Сохранить"
                highlighted: true
                onClicked: popup.apply()
            }
            Button {
                text: "Отмена"
                flat: true
                onClicked: popup.close()
            }
        }
    }
}
