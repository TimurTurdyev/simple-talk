import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

// Подключение Simple Record: код на 10 минут, список подключённых телефонов.
Item {
    id: page
    property var phones: null
    property string confirm
    signal notice(string text)

    // Первый подключённый телефон: дальше всё должно работать само, в том числе после перезагрузки.
    onPhonesChanged: {
        if (!phones || phones.devices.length === 0 || !Platform.once("loginAsked"))
            return
        if (!Platform.launchAtLogin() && Platform.setLaunchAtLogin(true))
            notice("Simple Talk будет открываться при входе в систему, чтобы записи с телефона приходили и после перезагрузки. "
                   + "Выключить - в настройках, вкладка «Источники».")
    }

    function load() {
        Api.call("GET", "/phones", {}, (ok, data) => { if (ok) page.phones = data })
    }
    function newCode() {
        Api.call("POST", "/phones/code", {}, (ok, data) => { if (ok) page.phones = data })
    }
    function unpair(id) {
        confirm = ""
        Api.call("DELETE", "/phones/" + encodeURIComponent(id), {}, () => page.load())
    }

    onVisibleChanged: if (visible) load()
    Connections {
        target: Api
        function onReadyChanged() { if (Api.ready && page.visible) page.load() }
    }
    // Пока показан код, телефон вот-вот подключится: обновляем список сами.
    Timer {
        interval: 3000
        repeat: true
        running: page.visible && page.phones !== null && !!page.phones.code
        onTriggered: Api.call("GET", "/phones", {}, (ok, data) => {
            if (ok)
                page.phones = Object.assign({}, data, { code: page.phones.code })
        })
    }

    ListView {
        id: list
        anchors.fill: parent
        clip: true
        model: page.phones ? page.phones.devices : []
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        header: PageHeader {
            width: list.width
            title: "Телефон"
            subtitle: "Simple Record на телефоне сам присылает сюда записи звонков и диктофона по домашней сети. "
                      + "Компьютер принимает файлы только от подключённого телефона, в интернет ничего не уходит."
            Label {
                width: parent.width
                visible: page.phones !== null && !page.phones.running && page.phones.devices.length > 0
                text: "Приём с телефона не запустился. Перезапустите программу."
                color: Theme.recording
                wrapMode: Text.Wrap
            }
            Label {
                topPadding: 8
                text: page.phones && page.phones.devices.length > 0 ? "Подключённые" : "Подключённых телефонов пока нет"
                color: Theme.text
                font.pixelSize: 15
                font.weight: Font.DemiBold
            }
        }

        delegate: Item {
            id: device
            required property var modelData
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            width: ListView.view.width
            height: row.implicitHeight + 16

            RowLayout {
                id: row
                x: device.side
                y: 8
                width: Math.min(Theme.column, device.width - 64)
                spacing: 8

                ColumnLayout {
                    Layout.fillWidth: true
                    spacing: 2
                    Label {
                        text: device.modelData.name
                        color: Theme.text
                        font.pixelSize: 15
                        font.weight: Font.DemiBold
                    }
                    Label {
                        Layout.fillWidth: true
                        text: (device.modelData.seen ? "на связи " + Platform.ago(device.modelData.seen) + (device.modelData.cable ? ", по кабелю" : "")
                                                     : "ещё не присылал") + ", подключён " + Platform.day(device.modelData.paired)
                        color: Theme.secondary
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: page.confirm === device.modelData.tokenHash
                        text: "Перестанет присылать записи, пока его не подключат заново."
                        color: Theme.recording
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                    }
                }
                Button {
                    visible: page.confirm === device.modelData.tokenHash
                    text: "Оставить"
                    flat: true
                    onClicked: page.confirm = ""
                }
                Button {
                    text: "Отвязать"
                    onClicked: {
                        if (page.confirm === device.modelData.tokenHash)
                            page.unpair(device.modelData.tokenHash)
                        else
                            page.confirm = device.modelData.tokenHash
                    }
                }
            }
        }

        footer: Item {
            width: list.width
            height: more.implicitHeight + 48
            readonly property real side: Math.max(32, (width - Theme.column) / 2)

            Column {
                id: more
                x: parent.side
                y: 20
                width: Math.min(Theme.column, parent.width - 64)
                spacing: 10

                Label {
                    text: "Подключить телефон"
                    color: Theme.text
                    font.pixelSize: 15
                    font.weight: Font.DemiBold
                }
                Button {
                    visible: !(page.phones && page.phones.code)
                    text: "Получить код"
                    highlighted: true
                    enabled: Api.ready
                    onClicked: page.newCode()
                }
                Column {
                    visible: !!(page.phones && page.phones.code)
                    spacing: 6
                    Label {
                        text: "Код для телефона, действует 10 минут:"
                        color: Theme.secondary
                    }
                    Label {
                        text: page.phones && page.phones.code ? page.phones.code.slice(0, 3) + " " + page.phones.code.slice(3) : ""
                        color: Theme.ink
                        font.family: Theme.serif
                        font.pixelSize: 44
                        font.bold: true
                        font.letterSpacing: 4
                        font.features: { "tnum": 1 }
                    }
                    Label {
                        width: more.width
                        text: "Введите его в Simple Record на телефоне: Настройки, «Отправка на компьютер»."
                        color: Theme.secondary
                        wrapMode: Text.Wrap
                    }
                }
                Label {
                    width: parent.width
                    text: "Если Windows спросит про доступ к сети, разрешите его для частных сетей, иначе телефон не достучится. "
                          + "Не находит по сети (роутер разделяет устройства) - подключите телефон кабелем с включённой отладкой по USB."
                          + (page.phones && page.phones.port ? " Порт " + page.phones.port + "." : "")
                    color: Theme.secondary
                    font.pixelSize: 12
                    wrapMode: Text.Wrap
                }
            }
        }
    }
}
