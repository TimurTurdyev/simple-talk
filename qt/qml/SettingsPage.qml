import QtQuick
import QtQuick.Controls
import QtQuick.Dialogs
import QtQuick.Layouts
import SimpleTalk

// Настройки по вкладкам, как на Маке: расшифровка, откуда приходят записи, голоса, словарь, состояние программы.
Item {
    id: page
    required property Options options
    signal notice(string text)
    signal openChat(var chat)

    property var voices: []
    property var words: []
    property var folders: []
    property var vaultState: null
    property var usage: null
    property var chats: null
    property string forgetting
    property string wordFilter
    property bool atLogin
    property bool vaultPending

    readonly property var sources: ({ voice: "имя человека", edit: "из правки", manual: "вручную", contact: "телефон", calendar: "календарь" })

    readonly property var shownWords: {
        const key = wordFilter.trim().toLowerCase().replace(/ё/g, "е")
        const match = w => key === "" || w.key.indexOf(key) >= 0
        const byWord = (a, b) => a.word.localeCompare(b.word)
        const names = words.filter(w => w.kind === "name" && match(w)).sort(byWord)
        const terms = words.filter(w => w.kind !== "name" && match(w)).sort(byWord)
        return [{ header: "Имена", empty: names.length === 0 }].concat(names, [{ header: "Термины", empty: terms.length === 0 }], terms)
    }

    readonly property string vaultText: {
        const s = vaultState
        if (!s || s.folder === "")
            return ""
        if (s.error)
            return "Не удалось выгрузить: " + s.error
        if (!s.synced)
            return ""
        return "Выгружено " + Platform.ago(s.synced) + (s.written + s.removed > 0 ? ": обновлено " + s.written + ", убрано " + s.removed : "")
    }

    // Пока помощник качает модель, ход виден без перезахода в настройки.
    Timer {
        interval: 2000
        repeat: true
        running: page.visible && page.options.assistant && !Api.helper
        onTriggered: Api.refreshStatus()
    }

    function load() {
        options.load()
        atLogin = Platform.launchAtLogin()
        Api.call("GET", "/voices", {}, (ok, data) => { if (ok) page.voices = data })
        Api.call("GET", "/words", {}, (ok, data) => { if (ok) page.words = data })
        Api.call("GET", "/folders", {}, (ok, data) => { if (ok) page.folders = data })
        Api.call("GET", "/vault", {}, (ok, data) => { if (ok) page.vaultState = data })
        Api.call("GET", "/usage", {}, (ok, data) => { if (ok) page.usage = data })
        loadChats()
    }

    function loadChats() {
        Api.call("GET", "/chats", {}, (ok, data) => { if (ok) page.chats = data })
    }

    function chatStatus(c) {
        if (c.decision === "ask")
            return "ждёт ответа"
        if (c.decision === "no")
            return "не трогать"
        return Platform.count(c.messages, "сообщение", "сообщения", "сообщений") + ", "
            + Platform.count(c.voices, "голосовое", "голосовых", "голосовых")
            + (c.gaps > 0 ? ", возможен пропуск между выгрузками: " + c.gaps : "")
            + (c.folder ? ", текст в " + c.folder : "")
    }

    function isSelf(name) {
        const me = options.selfName.trim().toLowerCase()
        return name === "я" || (me !== "" && name.toLowerCase() === me)
    }

    function forget(name) {
        forgetting = ""
        Api.call("DELETE", "/voices/" + encodeURIComponent(name), {}, ok => {
            if (!ok)
                page.notice("Голос не забылся: движок не ответил")
            Api.call("GET", "/voices", {}, (ok, data) => { if (ok) page.voices = data })
        })
    }

    function addWords(text) {
        for (const part of text.split(",")) {
            const w = part.trim()
            if (w === "")
                continue
            const kind = w[0] !== w[0].toLowerCase() ? "name" : "term"
            for (const word of w.split(/\s+/))
                Api.call("POST", "/words", { word: word, kind: kind }, (ok, data) => {
                    if (ok)
                        page.words = data
                    else
                        page.notice("Слово не добавилось: " + (data && data.error ? data.error : "движок не ответил"))
                })
        }
    }

    function removeWord(key) {
        Api.call("DELETE", "/words/" + encodeURIComponent(key), {}, () => {
            Api.call("GET", "/words", {}, (ok, data) => { if (ok) page.words = data })
        })
    }

    function addFolder(path, existing) {
        Api.call("POST", "/folders", { path: path, importExisting: existing }, (ok, data) => {
            if (ok)
                page.folders = data
            else
                page.notice("Папка не добавилась: " + (data && data.error ? data.error : "движок не ответил"))
        })
    }

    function removeFolder(path) {
        Api.call("DELETE", "/folders?path=" + encodeURIComponent(path), {}, () => {
            Api.call("GET", "/folders", {}, (ok, data) => { if (ok) page.folders = data })
        })
    }

    function syncVault() {
        Api.call("POST", "/vault/sync", {}, (ok, data) => { if (ok) page.vaultState = data })
    }

    onVisibleChanged: if (visible && Api.ready) load()
    // Страница создаётся при первом открытии уже видимой: смены видимости не будет.
    Component.onCompleted: if (visible && Api.ready) load()
    Connections {
        target: Api
        function onReadyChanged() { if (Api.ready && page.visible) page.load() }
        function onChanged(e) { if (e.kind === "chats" && page.visible) page.loadChats() }
    }
    // Новая папка Obsidian: выгрузить сразу и показать, чем кончилось.
    Connections {
        target: page.options
        function onSaved() {
            if (page.vaultPending) {
                page.vaultPending = false
                page.syncVault()
            }
        }
    }

    // Вкладка: колонка читаемой ширины с прокруткой.
    component Tab: Flickable {
        id: tab
        default property alias content: body.data
        readonly property real side: Math.max(32, (width - Theme.column) / 2)

        clip: true
        contentWidth: width
        contentHeight: body.implicitHeight + 56
        boundsBehavior: Flickable.StopAtBounds
        ScrollBar.vertical: ScrollBar {}

        ColumnLayout {
            id: body
            x: tab.side
            y: 20
            width: Math.min(Theme.column, tab.width - 64)
            spacing: 28
        }
    }

    // Группа: название, карточка со строками, пояснение под ней.
    component Group: ColumnLayout {
        id: group
        property string title
        property string note
        default property alias rows: card.data

        Layout.fillWidth: true
        spacing: 8

        Label {
            visible: group.title !== ""
            text: group.title
            color: Theme.text
            font.pixelSize: 15
            font.weight: Font.DemiBold
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: card.implicitHeight + 28
            radius: 8
            color: Theme.card
            border.color: Theme.line

            ColumnLayout {
                id: card
                x: 16
                y: 14
                width: parent.width - 32
                spacing: 14
            }
        }
        Label {
            Layout.fillWidth: true
            visible: group.note !== ""
            text: group.note
            color: Theme.secondary
            font.pixelSize: 12
            wrapMode: Text.Wrap
        }
    }

    // Строка: название и пояснение слева, переключатель или выбор справа.
    component Setting: RowLayout {
        id: setting
        property string title
        property string note
        default property alias control: slot.data

        Layout.fillWidth: true
        spacing: 16

        ColumnLayout {
            Layout.fillWidth: true
            spacing: 2
            Label {
                Layout.fillWidth: true
                text: setting.title
                color: Theme.text
                font.pixelSize: 14
                wrapMode: Text.Wrap
            }
            Label {
                Layout.fillWidth: true
                visible: setting.note !== ""
                text: setting.note
                color: Theme.secondary
                font.pixelSize: 12
                wrapMode: Text.Wrap
            }
        }
        RowLayout {
            id: slot
            spacing: 8
        }
    }

    // Название и значение в одну строку.
    component Info: RowLayout {
        id: info
        property string title
        property string value

        Layout.fillWidth: true
        spacing: 16

        Label {
            text: info.title
            color: Theme.text
            font.pixelSize: 14
        }
        Item { Layout.fillWidth: true }
        Label {
            text: info.value
            color: Theme.secondary
            font.pixelSize: 14
            font.features: { "tnum": 1 }
        }
    }

    ColumnLayout {
        anchors.fill: parent
        spacing: 0

        PageHeader {
            Layout.fillWidth: true
            title: "Настройки"
        }
        // Вкладки как в настройках Windows 11: текст и полоса под выбранной, одинаково во всех стилях Qt.
        Row {
            id: tabs
            property int currentIndex: 0
            // Голос могли подписать в записи, а папку добавить с другой вкладки: каждая вкладка показывает свежее.
            onCurrentIndexChanged: page.load()

            Layout.leftMargin: Math.max(32, (page.width - Theme.column) / 2) - 12
            spacing: 4

            Repeater {
                model: ["Расшифровка", "Источники", "Голоса", "Словарь", "Состояние"]
                delegate: Item {
                    id: tab
                    required property string modelData
                    required property int index
                    readonly property bool selected: tabs.currentIndex === index

                    implicitWidth: name.implicitWidth + 24
                    implicitHeight: 42
                    activeFocusOnTab: true

                    Rectangle {
                        anchors.fill: parent
                        anchors.bottomMargin: 5
                        radius: 6
                        color: tabHover.hovered && !tab.selected ? Theme.line : "transparent"
                        border.width: tab.activeFocus ? 2 : 0
                        border.color: Theme.ink
                    }
                    Label {
                        id: name
                        anchors.centerIn: parent
                        anchors.verticalCenterOffset: -2
                        text: tab.modelData
                        color: tab.selected ? Theme.ink : Theme.text
                        font.pixelSize: 14
                    }
                    Rectangle {
                        visible: tab.selected
                        anchors.bottom: parent.bottom
                        anchors.horizontalCenter: parent.horizontalCenter
                        width: name.implicitWidth
                        height: 3
                        radius: 1.5
                        color: Theme.ink
                    }
                    Keys.onSpacePressed: tabs.currentIndex = index
                    Keys.onReturnPressed: tabs.currentIndex = index
                    Accessible.role: Accessible.PageTab
                    Accessible.name: tab.modelData
                    Accessible.onPressAction: tabs.currentIndex = index
                    HoverHandler {
                        id: tabHover
                        cursorShape: Qt.PointingHandCursor
                    }
                    TapHandler { onTapped: tabs.currentIndex = tab.index }
                }
            }
        }
        Rectangle {
            Layout.fillWidth: true
            implicitHeight: 1
            color: Theme.line
        }

        StackLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            currentIndex: tabs.currentIndex

            Tab {
                Group {
                    Setting {
                        title: "Как вас зовут"
                        note: "Так подписываются ваша сторона звонка и ваш голос в записях; в списке людей вас нет."
                        TextField {
                            Layout.preferredWidth: 220
                            text: page.options.selfName
                            placeholderText: "Имя"
                            Accessible.name: "Ваше имя"
                            onEditingFinished: if (text.trim() !== page.options.selfName) page.options.set({ selfName: text.trim() })
                        }
                    }
                }
                Group {
                    title: "Распознавание"
                    Setting {
                        title: "Модели"
                        note: "Точное сверяет две модели и ставит знаки препинания. Быстрое - одна модель, для слабого компьютера. "
                              + "Действует на новые записи."
                        ComboBox {
                            Layout.preferredWidth: 260
                            textRole: "text"
                            valueRole: "value"
                            model: [
                                { text: "Точное: две модели", value: "v3_e2e_rnnt,v3_rnnt" },
                                { text: "Быстрое: одна модель", value: "v3_e2e_rnnt" },
                                { text: "Без знаков препинания", value: "v3_rnnt" }
                            ]
                            currentIndex: indexOfValue(page.options.models.join(","))
                            Accessible.name: "Модели распознавания"
                            // Не onActivated: выбор через специальные возможности его не вызывает.
                            onCurrentIndexChanged: {
                                const value = valueAt(currentIndex)
                                if (currentIndex >= 0 && value !== page.options.models.join(","))
                                    page.options.set({ models: value.split(",") })
                            }
                        }
                    }
                    Setting {
                        title: "Делить записи по голосам"
                        note: "Для диктофона и созвонов: видно, кто что сказал. Без деления расшифровка быстрее."
                        Switch {
                            checked: page.options.diarize
                            Accessible.name: "Делить записи по голосам"
                            // Не onToggled: переключение через специальные возможности его не вызывает.
                            onCheckedChanged: if (checked !== page.options.diarize) page.options.set({ diarize: checked })
                        }
                    }
                }
                Group {
                    title: "Помощник"
                    note: "Модель работает на этом компьютере, в сеть ничего не уходит. Без видеокарты выжимка часовой встречи "
                          + "пишется несколько минут в фоне."
                    Setting {
                        title: "Помощник включён"
                        note: "Выжимки и задачи из разговоров, ответы на вопросы по записям."
                        Switch {
                            checked: page.options.assistant
                            Accessible.name: "Помощник включён"
                            onCheckedChanged: if (checked !== page.options.assistant) page.options.set({ assistant: checked })
                        }
                    }
                    Setting {
                        title: "Модель"
                        note: "Быстрее: 5 ГБ, идёт и без видеокарты. Точнее: 9 ГБ, нужна видеокарта от 12 ГБ, иначе очень медленно."
                        ComboBox {
                            Layout.preferredWidth: 200
                            textRole: "text"
                            valueRole: "value"
                            enabled: page.options.assistant
                            model: [
                                { text: "Быстрее: 5 ГБ", value: "google/gemma-4-E4B-it-qat-q4_0-gguf" },
                                { text: "Точнее: 9 ГБ", value: "unsloth/Qwen3-14B-GGUF" }
                            ]
                            currentIndex: indexOfValue(page.options.llm)
                            Accessible.name: "Модель помощника"
                            onCurrentIndexChanged: {
                                const value = valueAt(currentIndex)
                                if (currentIndex >= 0 && value !== page.options.llm)
                                    page.options.set({ llm: value })
                            }
                        }
                    }
                    Setting {
                        title: "Выжимка сразу после расшифровки"
                        note: "Иначе выжимку пишут по кнопке в записи."
                        Switch {
                            checked: page.options.summaryNow
                            enabled: page.options.assistant
                            Accessible.name: "Выжимка сразу после расшифровки"
                            onCheckedChanged: if (checked !== page.options.summaryNow) page.options.set({ summaryNow: checked })
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: page.options.assistant && Api.helperState !== ""
                        text: Api.helperState
                        color: Theme.secondary
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                    }
                }
                Group {
                    title: "Запись созвона"
                    visible: Api.canRecord
                    Setting {
                        visible: Api.detects
                        title: "Когда начинается созвон"
                        note: "Созвон замечается, когда Telegram, Zoom, Телемост или браузер держат микрофон дольше 5 секунд. "
                              + "Запись останавливается сама, когда приложение отпустит микрофон."
                        ComboBox {
                            Layout.preferredWidth: 220
                            textRole: "text"
                            valueRole: "value"
                            model: [
                                { text: "Предлагать запись", value: "ask" },
                                { text: "Записывать сразу", value: "auto" },
                                { text: "Ничего не делать", value: "off" }
                            ]
                            currentIndex: indexOfValue(page.options.autoRecord)
                            Accessible.name: "Когда начинается созвон"
                            onCurrentIndexChanged: {
                                const value = valueAt(currentIndex)
                                if (currentIndex >= 0 && value !== page.options.autoRecord)
                                    page.options.set({ autoRecord: value })
                            }
                        }
                    }
                    Setting {
                        title: "Расшифровывать запись сразу после остановки"
                        note: "Если выключено, запись ждёт в списке, пока вы не нажмёте «Расшифровать» в ней самой."
                        Switch {
                            checked: page.options.transcribeNow
                            Accessible.name: "Расшифровывать запись сразу после остановки"
                            onCheckedChanged: if (checked !== page.options.transcribeNow) page.options.set({ transcribeNow: checked })
                        }
                    }
                }
            }

            Tab {
                Group {
                    Setting {
                        title: "Открывать Simple Talk при входе в систему"
                        note: Tray.available ? "Программа ждёт в трее без окна: записи с телефона и из папок приходят и после перезагрузки."
                                             : "Записи с телефона и из папок приходят, только пока программа открыта."
                        Switch {
                            checked: page.atLogin
                            Accessible.name: "Открывать при входе в систему"
                            onCheckedChanged: {
                                if (checked === page.atLogin)
                                    return
                                if (!Platform.setLaunchAtLogin(checked))
                                    page.notice("Не получилось " + (checked ? "включить" : "выключить") + " запуск при входе")
                                page.atLogin = Platform.launchAtLogin()
                            }
                        }
                    }
                }
                Group {
                    title: "Папки"
                    note: "Новые записи из этих папок расшифровываются сами: например, папка, куда синхронизируются звонки с телефона "
                          + "(Syncthing, Яндекс Диск, Google Drive). Части звонка ждут друг друга."
                    Label {
                        visible: page.folders.length === 0
                        text: "Пока ни одной"
                        color: Theme.secondary
                    }
                    Repeater {
                        model: page.folders
                        delegate: RowLayout {
                            id: folder
                            required property string modelData
                            Layout.fillWidth: true
                            spacing: 10
                            Icon { glyph: "\uE8B7" }
                            Label {
                                Layout.fillWidth: true
                                text: folder.modelData
                                color: Theme.text
                                elide: Text.ElideMiddle
                            }
                            Button {
                                text: "Убрать"
                                flat: true
                                Accessible.name: "Убрать папку " + folder.modelData
                                onClicked: page.removeFolder(folder.modelData)
                            }
                        }
                    }
                    Button {
                        text: "Добавить папку..."
                        enabled: Api.ready
                        onClicked: folderPicker.open()
                    }
                }
                Group {
                    title: "Переписки Telegram"
                    visible: page.chats !== null
                    note: "Выгрузите чат в Telegram Desktop (чат -> ... -> Экспорт истории чата, формат JSON, с голосовыми) - "
                          + "программа заметит её в папке " + (page.chats ? page.chats.folder : "") + ". Новый чат сначала спросит. "
                          + "Голосовые расшифруются и встанут к людям, переписка целиком ляжет текстом для агента. "
                          + "Выгрузку из другого места можно перетащить в окно."
                    Setting {
                        title: "Следить за выгрузками Telegram"
                        Switch {
                            checked: page.chats ? page.chats.watching : false
                            Accessible.name: "Следить за выгрузками Telegram"
                            onCheckedChanged: {
                                if (page.chats && checked !== page.chats.watching)
                                    Api.call("PUT", "/chats/watch", { on: checked }, (ok, data) => { if (ok) page.chats = data })
                            }
                        }
                    }
                    Repeater {
                        model: page.chats ? page.chats.chats : []
                        delegate: RowLayout {
                            id: chat
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 8
                            ColumnLayout {
                                Layout.fillWidth: true
                                spacing: 2
                                Label {
                                    Layout.fillWidth: true
                                    text: chat.modelData.name
                                    color: Theme.text
                                    font.pixelSize: 14
                                    elide: Text.ElideRight
                                }
                                Label {
                                    Layout.fillWidth: true
                                    text: page.chatStatus(chat.modelData)
                                    color: chat.modelData.decision === "ask" ? Theme.ink : Theme.secondary
                                    font.pixelSize: 12
                                    wrapMode: Text.Wrap
                                }
                            }
                            Button {
                                visible: chat.modelData.decision === "yes" && !!chat.modelData.text
                                text: "Показать текст"
                                flat: true
                                onClicked: Platform.showFile(chat.modelData.text)
                            }
                            Button {
                                visible: chat.modelData.decision !== "no"
                                text: chat.modelData.decision === "ask" ? "Разобрать..." : "Настроить..."
                                highlighted: chat.modelData.decision === "ask"
                                Accessible.name: (chat.modelData.decision === "ask" ? "Разобрать " : "Настроить ") + chat.modelData.name
                                onClicked: page.openChat(chat.modelData)
                            }
                            Button {
                                visible: chat.modelData.decision === "no"
                                text: "Разбирать"
                                ToolTip.visible: hovered
                                ToolTip.text: "Возьмётся со следующей выгрузки этого чата"
                                onClicked: Api.call("PATCH", "/chats/" + encodeURIComponent(chat.modelData.id), { decision: "yes" }, () => page.loadChats())
                            }
                        }
                    }
                }
                Group {
                    title: "Выгрузка в Obsidian"
                    note: "Каждый разговор - файл с текстом и пометками, у людей свои страницы со ссылками. Обновляется само. "
                          + "Свои правки в этих файлах перезапишутся - пишите заметки в другие файлы и ссылайтесь на эти."
                    RowLayout {
                        Layout.fillWidth: true
                        spacing: 10
                        Icon { glyph: "\uE8B7" }
                        Label {
                            Layout.fillWidth: true
                            text: page.options.vault !== "" ? page.options.vault : "Папка не выбрана"
                            color: page.options.vault !== "" ? Theme.text : Theme.secondary
                            elide: Text.ElideMiddle
                        }
                        Button {
                            visible: page.options.vault !== ""
                            text: "Выгрузить сейчас"
                            onClicked: page.syncVault()
                        }
                        Button {
                            visible: page.options.vault !== ""
                            text: "Отключить"
                            flat: true
                            onClicked: page.options.set({ vault: "" })
                        }
                        Button {
                            text: "Выбрать..."
                            enabled: Api.ready
                            Accessible.name: "Выбрать папку Obsidian"
                            onClicked: vaultPicker.open()
                        }
                    }
                    Label {
                        Layout.fillWidth: true
                        visible: page.vaultText !== ""
                        text: page.vaultText
                        color: page.vaultState && page.vaultState.error ? Theme.recording : Theme.secondary
                        font.pixelSize: 12
                        wrapMode: Text.Wrap
                    }
                }
            }

            Tab {
                Group {
                    note: "Отпечаток голоса - набор чисел, по которому голос узнаётся; сам звук не хранится. Всё остаётся на этом компьютере."
                    Label {
                        Layout.fillWidth: true
                        visible: page.voices.length === 0
                        text: "Пока никого. Подпишите голос в любой записи - и в следующих он подпишется сам."
                        color: Theme.secondary
                        wrapMode: Text.Wrap
                    }
                    Repeater {
                        model: page.voices
                        delegate: RowLayout {
                            id: voice
                            required property var modelData
                            Layout.fillWidth: true
                            spacing: 10
                            Label {
                                text: page.isSelf(voice.modelData.name) ? "Вы" : voice.modelData.name
                                color: Theme.text
                                font.pixelSize: 14
                            }
                            Label {
                                Layout.fillWidth: true
                                text: Platform.count(voice.modelData.count, "отпечаток", "отпечатка", "отпечатков")
                                      + (page.forgetting === voice.modelData.name ? ". В новых записях его придётся подписать заново" : "")
                                color: page.forgetting === voice.modelData.name ? Theme.recording : Theme.secondary
                                font.pixelSize: 12
                                wrapMode: Text.Wrap
                            }
                            Button {
                                visible: page.forgetting === voice.modelData.name
                                text: "Оставить"
                                flat: true
                                onClicked: page.forgetting = ""
                            }
                            Button {
                                text: "Забыть"
                                Accessible.name: "Забыть голос " + voice.modelData.name
                                onClicked: {
                                    if (page.forgetting === voice.modelData.name)
                                        page.forget(voice.modelData.name)
                                    else
                                        page.forgetting = voice.modelData.name
                                }
                            }
                        }
                    }
                }
            }

            // Словарь бывает длинным (имена из телефона): список подгружает только видимое.
            ListView {
                id: dictionary
                readonly property real side: Math.max(32, (width - Theme.column) / 2)
                readonly property real column: Math.min(Theme.column, width - 64)

                clip: true
                model: page.shownWords
                boundsBehavior: Flickable.StopAtBounds
                ScrollBar.vertical: ScrollBar {}

                header: Item {
                    width: dictionary.width
                    height: top.implicitHeight + 20

                    ColumnLayout {
                        id: top
                        x: dictionary.side
                        y: 20
                        width: dictionary.column
                        spacing: 10

                        Label {
                            Layout.fillWidth: true
                            text: "Словарь копится сам: имена, которые вы дали голосам, имена, исправленные в расшифровке, и словарь телефона. "
                                  + "По словарю распознавание лучше узнаёт ваших людей и пишет их с заглавной; здесь можно убрать лишнее."
                            color: Theme.secondary
                            wrapMode: Text.Wrap
                        }
                        RowLayout {
                            Layout.fillWidth: true
                            spacing: 8
                            TextField {
                                id: draft
                                Layout.fillWidth: true
                                placeholderText: "Злата, ромашка"
                                Accessible.name: "Добавить в словарь"
                                onAccepted: add.clicked()
                            }
                            Button {
                                id: add
                                text: "Добавить"
                                enabled: Api.ready && draft.text.trim() !== ""
                                onClicked: {
                                    page.addWords(draft.text)
                                    draft.text = ""
                                }
                            }
                        }
                        Label {
                            Layout.fillWidth: true
                            text: "С заглавной - имя, с маленькой - термин; только русские слова."
                            color: Theme.secondary
                            font.pixelSize: 12
                        }
                        TextField {
                            Layout.fillWidth: true
                            visible: page.words.length > 20
                            placeholderText: "Найти в словаре"
                            Accessible.name: "Найти в словаре"
                            onTextChanged: page.wordFilter = text
                        }
                    }
                }

                delegate: Item {
                    id: entry
                    required property var modelData
                    readonly property bool heading: !!modelData.header

                    width: dictionary.width
                    height: line.implicitHeight + (heading ? 4 : 2)

                    ColumnLayout {
                        id: line
                        x: dictionary.side
                        width: dictionary.column
                        spacing: 4

                        Label {
                            visible: entry.heading
                            topPadding: 18
                            text: entry.modelData.header || ""
                            color: Theme.text
                            font.pixelSize: 15
                            font.weight: Font.DemiBold
                        }
                        Label {
                            visible: entry.heading && entry.modelData.empty
                            text: "Пока пусто"
                            color: Theme.secondary
                        }
                        RowLayout {
                            visible: !entry.heading
                            Layout.fillWidth: true
                            spacing: 10
                            Label {
                                text: entry.modelData.word || ""
                                color: Theme.text
                                font.pixelSize: 14
                            }
                            Label {
                                Layout.fillWidth: true
                                text: page.sources[entry.modelData.source] || entry.modelData.source || ""
                                color: Theme.secondary
                                font.pixelSize: 12
                            }
                            Button {
                                text: "Убрать"
                                flat: true
                                Accessible.name: "Убрать слово " + (entry.modelData.word || "")
                                onClicked: page.removeWord(entry.modelData.key)
                            }
                        }
                    }
                }
                footer: Item { width: dictionary.width; height: 32 }
            }

            Tab {
                Group {
                    title: "Программа"
                    Info { title: "Версия"; value: Api.version }
                    Info {
                        title: "Записей"
                        value: page.usage ? page.usage.records + (page.usage.seconds > 0 ? ", расшифровано " + Platform.span(page.usage.seconds) : "") : ""
                    }
                    Info { title: "Людей"; value: page.usage ? page.usage.people : "" }
                    Info { title: "Распознавание"; value: Api.installed ? "готово" : "не установлено" }
                }
                Group {
                    title: "Место на диске"
                    Info {
                        title: "Модели распознавания"
                        value: page.usage ? Platform.bytes(page.usage.models) : "считаю..."
                    }
                    Info {
                        title: "Записи, индекс, голоса"
                        value: page.usage ? Platform.bytes(page.usage.other) : "считаю..."
                    }
                    RowLayout {
                        spacing: 8
                        Button {
                            text: "Открыть папку данных"
                            enabled: page.usage !== null
                            onClicked: Platform.openFolder(page.usage.data)
                        }
                        Button {
                            text: "Открыть журнал"
                            enabled: page.usage !== null
                            onClicked: {
                                if (page.usage.log)
                                    Platform.showFile(page.usage.log)
                                else
                                    page.notice("Журнал пуст: ошибок не было")
                            }
                        }
                    }
                }
            }
        }
    }

    FolderDialog {
        id: folderPicker
        title: "Папка, куда приходят записи"
        onAccepted: {
            importAsk.path = Platform.nativePath(selectedFolder)
            importAsk.open()
        }
    }
    FolderDialog {
        id: vaultPicker
        title: "Папка в хранилище Obsidian, например Хранилище/Разговоры"
        onAccepted: {
            page.vaultPending = true
            page.options.set({ vault: Platform.nativePath(selectedFolder) })
        }
    }
    Dialog {
        id: importAsk
        property string path

        title: "Расшифровать записи, которые уже лежат в папке?"
        width: Math.min(520, parent.width - 48)
        modal: true
        parent: Overlay.overlay
        anchors.centerIn: parent
        footer: DialogButtonBox {
            Button {
                text: "Все"
                DialogButtonBox.buttonRole: DialogButtonBox.AcceptRole
            }
            Button {
                text: "Только новые"
                highlighted: true
                DialogButtonBox.buttonRole: DialogButtonBox.ApplyRole
            }
        }
        onAccepted: page.addFolder(path, true)
        onApplied: {
            page.addFolder(path, false)
            close()
        }

        Label {
            width: importAsk.availableWidth
            text: "Иначе возьмём только новые: то, что придёт в папку с этой минуты."
            color: Theme.secondary
            wrapMode: Text.Wrap
        }
    }
}
