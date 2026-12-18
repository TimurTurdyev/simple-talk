import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import SimpleTalk

ApplicationWindow {
    id: root
    width: Math.min(1240, Screen.desktopAvailableWidth * 0.9)
    height: Math.min(820, Screen.desktopAvailableHeight * 0.9)
    minimumWidth: 760
    minimumHeight: 480
    // При входе в систему программа запускается в трей без окна.
    visible: !(Tray.available && Platform.startHidden)
    title: "Simple Talk"
    color: Theme.paper

    // Что справа: запись или раздел; для разработки - --section=settings.
    property string section: argument("--section=") || "overview"
    property bool settingsOpened: section === "settings"
    onSectionChanged: if (section === "settings") settingsOpened = true
    readonly property var sections: ["record", "ask", "tasks", "people", "topics", "trash", "phone", "overview", "settings"]

    // Файлы из "Открыть с помощью" и второго запуска: в очередь, как только движок на связи.
    property var pendingFiles: []
    function addFiles(urls) {
        pendingFiles = pendingFiles.concat(urls)
        flushFiles()
    }
    function flushFiles() {
        if (!Api.ready || pendingFiles.length === 0)
            return
        records.add(pendingFiles)
        pendingFiles = []
    }

    // Window.show() здесь закрыт функцией show(): окно из трея поднимается так.
    function reveal() {
        if (visibility === Window.Minimized)
            showNormal()
        visible = true
        raise()
        requestActivate()
    }

    function show(recordId, at) {
        section = "record"
        if (at >= 0)
            page.openAt(recordId, at)
        else
            page.open(recordId)
    }

    Records {
        id: records
        onNotice: (text, undo) => toast.show(text, undo)
        onRestored: recordId => root.show(recordId, -1)
    }
    Setup { id: installer }
    Options {
        id: engineOptions
        onFailed: text => toast.show("Настройка не сохранилась: " + text)
    }

    // Закрытое окно уходит в трей: очередь, приём с телефона и запись созвона работают дальше.
    onClosing: close => {
        if (!Tray.available)
            return
        close.accepted = false
        visible = false
        if (Platform.once("tray"))
            Tray.notify("Simple Talk работает в трее", "Расшифровка, приём с телефона и запись созвонов продолжаются. Выйти - в меню значка.")
    }
    Binding { target: Tray; property: "canRecord"; value: Api.canRecord }
    Binding { target: Tray; property: "recording"; value: recorderBar.active }
    Connections {
        target: Tray
        function onOpenRequested() { root.reveal() }
        function onRecordRequested() { recorderBar.command(recorderBar.active ? "stop" : "start") }
        function onQuitRequested() { Qt.quit() }
    }

    // Созвон в другом приложении: спросить, сказать о начатой записи, закрыть вопрос, когда созвон кончился.
    function detected(d) {
        if (d.active && !d.recording)
            return callPrompt.ask(d)
        if (d.active) {
            if (!root.visible)
                Tray.notify("Пишу созвон: " + d.name, "Запись остановится сама, когда созвон кончится.")
            return
        }
        callPrompt.dismiss(d.app)
        if (!d.record)
            return
        if (root.visible) {
            toast.show(engineOptions.transcribeNow ? "Созвон кончился, запись сохранена, расшифровываю" : "Созвон кончился, запись сохранена")
            root.show(d.record, -1)
        } else {
            Tray.notify("Созвон записан", engineOptions.transcribeNow ? "Расшифровываю." : "Запись ждёт в списке.")
        }
    }
    CallPrompt {
        id: callPrompt
        onRecord: app => recorderBar.command("start", { app: app })
    }

    // Выгрузки Telegram: новый чат ждёт ответа, разбирать ли его.
    property var chats: []
    readonly property var waitingChats: chats.filter(c => c.decision === "ask")
    function loadChats() {
        Api.call("GET", "/chats", {}, (ok, data) => { if (ok) root.chats = data.chats })
    }
    ChatDialog {
        id: chatDialog
        onNotice: text => toast.show(text)
    }

    RowLayout {
        anchors.fill: parent
        spacing: 0

        RecordList {
            id: sidebar
            Layout.preferredWidth: 320
            Layout.fillHeight: true
            model: records
            current: page.replies.selected
            section: root.section
            recording: recorderBar.active
            onRecord: recorderBar.command("start")
            onOpened: recordId => root.show(recordId, -1)
            onNavigate: key => root.section = key
        }
        Rectangle {
            Layout.fillHeight: true
            implicitWidth: 1
            color: Theme.line
        }
        ColumnLayout {
            Layout.fillWidth: true
            Layout.fillHeight: true
            spacing: 0

            RecorderBar {
                id: recorderBar
                Layout.fillWidth: true
                onNotice: text => toast.show(text)
                onStopped: recordId => {
                    toast.show(engineOptions.transcribeNow ? "Запись сохранена, расшифровываю" : "Запись сохранена")
                    root.show(recordId, -1)
                }
            }
            Rectangle {
                Layout.fillWidth: true
                visible: root.waitingChats.length > 0
                implicitHeight: visible ? chatRow.implicitHeight + 20 : 0
                color: Theme.tints[0]

                Rectangle { anchors.bottom: parent.bottom; width: parent.width; height: 1; color: Theme.line }
                RowLayout {
                    id: chatRow
                    anchors.verticalCenter: parent.verticalCenter
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.leftMargin: 24
                    anchors.rightMargin: 24
                    spacing: 16
                    Label {
                        Layout.fillWidth: true
                        text: root.waitingChats.length === 1 ? "Выгрузка Telegram: " + root.waitingChats[0].name
                                                             : "Выгрузки Telegram ждут ответа: " + root.waitingChats.length
                        color: Theme.text
                        elide: Text.ElideRight
                    }
                    Button {
                        text: "Разобрать..."
                        onClicked: chatDialog.show(root.waitingChats[0])
                    }
                }
            }
            SetupBanner {
                Layout.fillWidth: true
                setup: installer
            }
            StackLayout {
                Layout.fillWidth: true
                Layout.fillHeight: true
                currentIndex: Math.max(0, root.sections.indexOf(root.section))

                RecordPage {
                    id: page
                    onNotice: text => toast.show(text)
                    onRemoved: recordId => {
                        records.remove(recordId)
                        page.replies.clear()
                    }
                    onRetried: recordId => records.retry(recordId)
                }
                AskPage { onOpenRecord: (recordId, at) => root.show(recordId, at) }
                TasksPage { onOpenRecord: (recordId, at) => root.show(recordId, at) }
                PeoplePage {
                    records: records
                    onOpenRecord: (recordId, at) => root.show(recordId, at)
                }
                TopicsPage {
                    records: records
                    onOpenRecord: (recordId, at) => root.show(recordId, at)
                }
                TrashPage { onNotice: text => toast.show(text) }
                PhonePage { onNotice: text => toast.show(text) }
                OverviewPage {
                    onOpenRecord: (recordId, at) => root.show(recordId, at)
                    onAdd: sidebar.pick()
                    onRecord: recorderBar.command("start")
                }
                // Настройки открывают редко: страница создаётся при первом заходе, а не при запуске.
                Loader {
                    active: root.settingsOpened
                    sourceComponent: SettingsPage {
                        options: engineOptions
                        onNotice: text => toast.show(text)
                        onOpenChat: chat => chatDialog.show(chat)
                    }
                }
            }
        }
    }

    // Файлы можно бросить в любое место окна.
    DropArea {
        id: drop
        anchors.fill: parent
        onDropped: event => {
            records.add(event.urls)
            event.acceptProposedAction()
        }
    }
    Rectangle {
        anchors.fill: parent
        anchors.margins: 12
        visible: drop.containsDrag
        radius: 12
        color: Theme.tints[0]
        border.width: 2
        border.color: Theme.ink
        Label {
            anchors.centerIn: parent
            text: "Отпустите, чтобы добавить записи"
            color: Theme.ink
            font.family: Theme.serif
            font.pixelSize: 24
            font.bold: true
        }
    }

    Toast {
        id: toast
        anchors.horizontalCenter: parent.horizontalCenter
        anchors.bottom: parent.bottom
        anchors.bottomMargin: 84
        onUndone: recordId => records.restore(recordId)
    }

    // Состояние записи созвона: при подключении спрашиваем, дальше приходит событиями.
    Connections {
        target: Api
        function onChanged(e) {
            if (e.kind === "recorder" && e.recorder)
                recorderBar.status = e.recorder
            else if (e.kind === "detected" && e.detected)
                root.detected(e.detected)
            else if (e.kind === "chats")
                root.loadChats()
        }
        function onReadyChanged() {
            if (!Api.ready)
                return
            engineOptions.load()
            root.loadChats()
            root.flushFiles()
            Api.call("GET", "/rec", {}, (ok, data) => { if (ok) recorderBar.status = data })
        }
    }

    function caption() {
        Platform.caption(root, Theme.shelf, Theme.text, Theme.dark)
    }
    Connections {
        target: Theme
        function onDarkChanged() { root.caption() }
    }

    Component.onCompleted: {
        x = Screen.virtualX + (Screen.desktopAvailableWidth - width) / 2
        y = Screen.virtualY + (Screen.desktopAvailableHeight - height) / 2
        caption()
        Probe.watch(root)
    }

    // Для разработки: --open=<название записи> --play-at=<секунда>.
    QtObject {
        id: dev
        property string open: root.argument("--open=")
        readonly property string playAt: root.argument("--play-at=")
    }
    function argument(prefix) {
        for (const a of Qt.application.arguments)
            if (a.startsWith(prefix))
                return a.slice(prefix.length)
        return ""
    }
    Connections {
        target: records
        enabled: dev.open !== ""
        function onCountChanged() {
            const id = records.byTitle(dev.open)
            if (!id)
                return
            dev.open = ""
            root.show(id, dev.playAt !== "" ? Number(dev.playAt) : -1)
        }
    }

    // Замер: список -> самая длинная запись -> прокрутка до конца -> прыжки по репликам -> итог.
    Item {
        id: scenario
        property int step: 0

        Connections {
            target: records
            enabled: Probe.enabled
            function onCountChanged() {
                if (scenario.step === 0 && records.count > 0) {
                    scenario.step = 1
                    Probe.mark("list")
                    page.open(records.longest())
                }
            }
        }
        Connections {
            target: page.replies
            enabled: Probe.enabled
            function onLoaded() {
                if (scenario.step === 1) {
                    scenario.step = 2
                    shown.start()
                }
            }
        }
        Timer {
            id: shown
            interval: 0
            onTriggered: {
                Probe.mark("record_" + page.replies.count)
                pause.start()
            }
        }
        Timer {
            id: pause
            interval: 1000
            onTriggered: {
                Probe.framesStart()
                scroller.running = true
            }
        }
        FrameAnimation {
            id: scroller
            onTriggered: {
                page.view.contentY += 2400 * frameTime
                if (page.view.atYEnd) {
                    running = false
                    Probe.framesStop("scroll")
                    Probe.mark("scrolled")
                    jumps.start()
                }
            }
        }
        Timer {
            id: jumps
            property int n: 0
            interval: 250
            repeat: true
            onTriggered: {
                if (n === 0)
                    Probe.framesStart()
                page.view.positionViewAtIndex(Math.floor(Math.random() * page.replies.count), ListView.Beginning)
                if (++n >= 20) {
                    stop()
                    Probe.framesStop("jumps")
                    Probe.finish()
                }
            }
        }
    }
}
