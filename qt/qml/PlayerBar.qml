import QtQuick
import QtQuick.Controls
import QtQuick.Layouts
import QtMultimedia
import SimpleTalk

Rectangle {
    id: bar
    property alias source: player.source
    property Replies replies
    readonly property bool playing: player.playbackState === MediaPlayer.PlayingState
    readonly property int currentIndex: replies && player.position > 0 ? replies.indexAt(player.position / 1000) : -1

    property real pending: -1
    property string problem

    function seek(seconds) {
        if (player.mediaStatus === MediaPlayer.LoadingMedia || player.mediaStatus === MediaPlayer.NoMedia) {
            pending = seconds
            return
        }
        player.position = seconds * 1000
        player.play()
    }

    implicitHeight: 64
    color: Theme.shelf

    Rectangle { width: parent.width; height: 1; color: Theme.line }

    MediaPlayer {
        id: player
        audioOutput: AudioOutput {}
        onMediaStatusChanged: {
            if (mediaStatus === MediaPlayer.LoadedMedia && bar.pending >= 0) {
                position = bar.pending * 1000
                bar.pending = -1
                play()
            }
        }
        onErrorOccurred: (error, errorString) => bar.problem = "Звук не открылся: " + errorString
        onSourceChanged: bar.problem = ""
    }

    RowLayout {
        anchors.fill: parent
        anchors.leftMargin: 20
        anchors.rightMargin: 20
        spacing: 16

        Rectangle {
            implicitWidth: 40
            implicitHeight: 40
            radius: 20
            color: tap.pressed ? Qt.darker(Theme.ink, 1.2) : Theme.ink
            opacity: player.hasAudio || player.source.toString() !== "" ? 1 : 0.4
            PlayIcon {
                anchors.centerIn: parent
                anchors.horizontalCenterOffset: bar.playing ? 0 : 1
                playing: bar.playing
                color: Theme.dark ? "#191B2B" : "white"
            }
            Accessible.role: Accessible.Button
            Accessible.name: bar.playing ? "Пауза" : "Слушать"
            Accessible.onPressAction: bar.playing ? player.pause() : player.play()
            TapHandler {
                id: tap
                onTapped: bar.playing ? player.pause() : player.play()
            }
            HoverHandler { cursorShape: Qt.PointingHandCursor }
        }

        Label {
            text: clock(player.position) + " / " + clock(player.duration)
            color: Theme.secondary
            font.features: { "tnum": 1 }
            Layout.preferredWidth: 110
        }

        Label {
            Layout.fillWidth: true
            visible: bar.problem !== ""
            text: bar.problem
            color: Theme.recording
            elide: Text.ElideRight
        }
        Slider {
            Layout.fillWidth: true
            visible: bar.problem === ""
            from: 0
            to: Math.max(1, player.duration)
            value: player.position
            onMoved: player.position = value
        }

        Button {
            readonly property var rates: [1, 1.25, 1.5, 2]
            flat: true
            text: String(player.playbackRate).replace(".", ",") + "×"
            onClicked: player.playbackRate = rates[(rates.indexOf(player.playbackRate) + 1) % rates.length]
        }
    }

    function clock(ms) {
        const s = Math.floor(Math.max(0, ms) / 1000)
        const two = n => (n < 10 ? "0" : "") + n
        return s >= 3600 ? Math.floor(s / 3600) + ":" + two(Math.floor(s / 60) % 60) + ":" + two(s % 60)
                         : Math.floor(s / 60) + ":" + two(s % 60)
    }
}
