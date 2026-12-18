import QtQuick
import SimpleTalk

Text {
    property string glyph
    text: glyph
    visible: Theme.icons !== ""
    font.family: Theme.icons
    font.pixelSize: Theme.iconSize
    color: Theme.text
    verticalAlignment: Text.AlignVCenter
}
