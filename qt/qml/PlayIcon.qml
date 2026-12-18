import QtQuick
import QtQuick.Shapes

Item {
    id: icon
    property bool playing
    property color color: "white"
    implicitWidth: 14
    implicitHeight: 16

    Shape {
        anchors.fill: parent
        visible: !icon.playing
        preferredRendererType: Shape.CurveRenderer
        ShapePath {
            fillColor: icon.color
            strokeWidth: -1
            startX: 2; startY: 0
            PathLine { x: 14; y: 8 }
            PathLine { x: 2; y: 16 }
            PathLine { x: 2; y: 0 }
        }
    }
    Row {
        anchors.centerIn: parent
        visible: icon.playing
        spacing: 4
        Rectangle { width: 4; height: 14; radius: 1; color: icon.color }
        Rectangle { width: 4; height: 14; radius: 1; color: icon.color }
    }
}
