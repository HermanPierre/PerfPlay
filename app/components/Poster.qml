import QtQuick 2.7
import "../plex/Plex.js" as Plex

// width x height = image size; the title hangs below it, so callers reserve ~34 px under the tile.
// Used as the view delegate itself: the view gives focus to its current item, hence activeFocus.
Rectangle {
    id: root

    property string thumb
    property string title
    property real progress: 0   // 0..1, 0 = no bar

    width: 150
    height: 225
    color: "#26262c"
    border.color: "#E5A00D"
    border.width: activeFocus ? 4 : 0
    scale: activeFocus ? 1.08 : 1

    Text {
        anchors.centerIn: parent
        visible: img.status !== Image.Ready
        text: root.title.charAt(0).toUpperCase()
        color: "#5a5a66"
        font.pixelSize: 64
    }

    Image {
        id: img
        anchors.fill: parent
        anchors.margins: root.border.width
        source: Plex.imageUrl(root.thumb, root.width, root.height)
        sourceSize.width: root.width
        sourceSize.height: root.height
        asynchronous: true
        cache: true
        fillMode: Image.PreserveAspectCrop
    }

    Rectangle {
        visible: root.progress > 0
        y: root.height - height
        width: root.width * Math.min(root.progress, 1)
        height: 6
        color: "#E5A00D"
    }

    Text {
        y: root.height + 6
        width: root.width
        text: root.title
        elide: Text.ElideRight
        color: root.activeFocus ? "white" : "#b4b4bc"
        font.pixelSize: 22
    }
}
