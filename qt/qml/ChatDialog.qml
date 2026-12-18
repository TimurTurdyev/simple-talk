import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import SimpleTalk

// Чат из выгрузки Telegram: кем подписать голосовые, тема, куда класть текст для агента; новый - разбирать или не трогать.
Dialog {
    id: dialog
    property var chat: null
    property var topics: []
    property var names: ({})
    property string folder
    property string topic
    // Темы ещё не пришли: список тем не должен перетереть тему чата.
    property bool ready
    signal notice(string text)

    function show(c) {
        chat = c
        const n = {}
        for (const s of c.senders)
            n[s.from] = s.name
        names = n
        folder = c.folder || ""
        topic = c.topic || ""
        ready = false
        topics = []
        Api.call("GET", "/topics", {}, (ok, data) => {
            if (!ok)
                return
            dialog.topics = data
            topicBox.currentIndex = Math.max(0, topicBox.indexOfValue(dialog.topic))
            dialog.ready = true
        })
        open()
    }

    function finish(decision) {
        Api.call("PATCH", "/chats/" + encodeURIComponent(chat.id), { names: names, folder: folder, topic: topic, decision: decision }, (ok, data) => {
            if (!ok)
                dialog.notice("Чат не сохранился: " + (data && data.error ? data.error : "движок не ответил"))
        })
        close()
    }

    readonly property string summary: {
        if (!chat)
            return ""
        const parts = [chat.personal ? "личный чат" : "группа", Platform.count(chat.messages, "сообщение", "сообщения", "сообщений")]
        if (chat.first && chat.last) {
            const a = Platform.day(chat.first), b = Platform.day(chat.last)
            parts.push(a === b ? a : a + " - " + b)
        }
        if (chat.voices > 0)
            parts.push(Platform.count(chat.voices, "голосовое", "голосовых", "голосовых") + " на " + Platform.clock(chat.voiceSeconds))
        return parts.join(", ")
    }

    title: chat ? chat.name : ""
    // Подписи с переносом иначе растягивают диалог на ширину своего текста.
    width: Math.min(580, parent.width - 48)
    modal: true
    parent: Overlay.overlay
    anchors.centerIn: parent
    footer: DialogButtonBox {
        Button {
            visible: dialog.chat !== null && dialog.chat.decision === "ask"
            text: "Не трогать"
            flat: true
            DialogButtonBox.buttonRole: DialogButtonBox.DestructiveRole
            onClicked: dialog.finish("no")
        }
        Button {
            text: "Отмена"
            DialogButtonBox.buttonRole: DialogButtonBox.RejectRole
        }
        Button {
            text: dialog.chat && dialog.chat.decision === "ask" ? "Разбирать" : "Сохранить"
            highlighted: true
            DialogButtonBox.buttonRole: DialogButtonBox.AcceptRole
        }
    }
    onAccepted: finish("yes")

    FolderDialog {
        id: folderPicker
        title: "Папка, где агент будет читать переписку"
        onAccepted: dialog.folder = Platform.nativePath(selectedFolder)
    }

    ColumnLayout {
        width: dialog.availableWidth
        spacing: 16

        Label {
            Layout.fillWidth: true
            text: dialog.summary
            color: Theme.secondary
            wrapMode: Text.Wrap
        }
        ColumnLayout {
            Layout.fillWidth: true
            visible: dialog.chat !== null && dialog.chat.senders.length > 0
            spacing: 8

            Label {
                text: "Голосовые подпишутся так"
                color: Theme.text
                font.weight: Font.DemiBold
            }
            Repeater {
                model: dialog.chat ? dialog.chat.senders : []
                delegate: RowLayout {
                    id: sender
                    required property var modelData
                    Layout.fillWidth: true
                    spacing: 10
                    Label {
                        Layout.preferredWidth: 170
                        text: sender.modelData.shown
                        color: Theme.secondary
                        elide: Text.ElideRight
                    }
                    TextField {
                        Layout.fillWidth: true
                        text: dialog.names[sender.modelData.from] || ""
                        placeholderText: "Имя"
                        Accessible.name: "Имя для " + sender.modelData.shown
                        onTextChanged: {
                            if (text === (dialog.names[sender.modelData.from] || ""))
                                return
                            const n = Object.assign({}, dialog.names)
                            n[sender.modelData.from] = text
                            dialog.names = n
                        }
                    }
                }
            }
            Label {
                Layout.fillWidth: true
                text: "Запись голосового встанет к этому человеку, а голос запомнится. Себя подпишите «я»."
                color: Theme.secondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }
        }
        RowLayout {
            Layout.fillWidth: true
            spacing: 10
            Label {
                Layout.preferredWidth: 170
                text: "Тема"
                color: Theme.text
            }
            ComboBox {
                id: topicBox
                Layout.fillWidth: true
                textRole: "name"
                valueRole: "id"
                model: [{ name: "Без темы", id: "" }].concat(dialog.topics.filter(t => !t.archived))
                Accessible.name: "Тема чата"
                onCurrentIndexChanged: if (dialog.ready && currentIndex >= 0) dialog.topic = valueAt(currentIndex)
            }
        }
        ColumnLayout {
            Layout.fillWidth: true
            spacing: 6
            RowLayout {
                Layout.fillWidth: true
                spacing: 10
                Label {
                    Layout.preferredWidth: 170
                    text: "Текст для агента"
                    color: Theme.text
                }
                Label {
                    Layout.fillWidth: true
                    text: dialog.folder !== "" ? dialog.folder : "только в папке выгрузки"
                    color: dialog.folder !== "" ? Theme.text : Theme.secondary
                    elide: Text.ElideMiddle
                }
                Button {
                    visible: dialog.folder !== ""
                    text: "Убрать"
                    flat: true
                    onClicked: dialog.folder = ""
                }
                Button {
                    text: "Выбрать..."
                    Accessible.name: "Выбрать папку для агента"
                    onClicked: folderPicker.open()
                }
            }
            Label {
                Layout.fillWidth: true
                text: "Вся переписка одним файлом, голосовые текстом; новые выгрузки дописываются в него сами. "
                      + "В каждой выгрузке рядом с result.json ещё ляжет chat.md с её сообщениями."
                color: Theme.secondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }
        }
    }
}
