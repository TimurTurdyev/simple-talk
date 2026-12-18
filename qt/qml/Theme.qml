pragma Singleton
import QtQuick

// Цвета и шрифты как в окне Мака: бумага, чернила голосов, разговор антиквой PT Serif.
QtObject {
    readonly property bool dark: Qt.styleHints.colorScheme === Qt.ColorScheme.Dark

    readonly property color paper: dark ? "#191B2B" : "#FAFAFD"
    readonly property color shelf: dark ? "#141522" : "#F2F3F9"
    readonly property color text: dark ? "#E7E8F3" : "#1C1E2C"
    readonly property color secondary: dark ? "#989BB4" : "#6A6E85"
    readonly property color line: dark ? "#2A2D44" : "#E2E4EE"
    // Карточка группы настроек на бумаге страницы.
    readonly property color card: dark ? "#202338" : "#FFFFFF"
    readonly property color recording: "#E64749"

    // Чернила, мох, слива, охра, сланец, ржавчина; в тёмной теме светлее.
    readonly property var voices: dark
        ? ["#8F9BF0", "#7CC791", "#D291C9", "#E2B266", "#7FBCD2", "#E39A86"]
        : ["#3E4BA8", "#3F7F52", "#8E4F86", "#A8742A", "#3F7489", "#A4513C"]
    // Подложка звучащей реплики - тот же цвет голоса, почти прозрачный.
    readonly property var tints: dark
        ? ["#268F9BF0", "#267CC791", "#26D291C9", "#26E2B266", "#267FBCD2", "#26E39A86"]
        : ["#143E4BA8", "#143F7F52", "#148E4F86", "#14A8742A", "#143F7489", "#14A4513C"]
    readonly property color ink: voices[0]

    readonly property string serif: "PT Serif"
    // Значки из шрифта Windows: Fluent в Windows 11, MDL2 в Windows 10; на других системах - свой шрифт с теми же кодами.
    readonly property string icons: {
        const all = Qt.fontFamilies()
        for (const name of ["Segoe Fluent Icons", "Segoe MDL2 Assets", "Simple Talk Icons"])
            if (all.indexOf(name) >= 0)
                return name
        return ""
    }
    // Свой шрифт нарисован в сетке 20 точек: в этом размере он чёткий и ростом как Segoe в 16.
    readonly property int iconSize: icons === "Simple Talk Icons" ? 20 : 16
    // Колонка текста читаемой ширины.
    readonly property int column: 720
}
