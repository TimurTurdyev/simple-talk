import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Тема записи: выбрать из списка, убрать или завести новую прямо здесь.
Popup {
    id: picker
    property var topics: []
    property string current
    signal chosen(string id)
    signal created(string name)

    width: 320
    padding: 8
    focus: true

    contentItem: ColumnLayout {
        spacing: 2

        ListView {
            Layout.fillWidth: true
            Layout.preferredHeight: Math.min(contentHeight, 300)
            clip: true
            model: picker.topics.filter(t => !t.archived)
            delegate: ItemDelegate {
                required property var modelData
                width: ListView.view.width
                text: modelData.name
                highlighted: modelData.id === picker.current
                onClicked: {
                    picker.chosen(modelData.id)
                    picker.close()
                }
            }
        }
        ItemDelegate {
            Layout.fillWidth: true
            visible: picker.current !== ""
            text: "Без темы"
            onClicked: {
                picker.chosen("")
                picker.close()
            }
        }
        TextField {
            Layout.fillWidth: true
            placeholderText: "Новая тема"
            Accessible.name: "Новая тема записи"
            onAccepted: {
                picker.created(text)
                text = ""
                picker.close()
            }
        }
    }
}
