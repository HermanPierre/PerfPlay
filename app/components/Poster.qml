import QtQuick 2.7
import "../plex/Plex.js" as Plex

// width x height = image size; the title hangs below it, so callers reserve ~34 px under the tile.
// Used as the view delegate itself: the view gives focus to its current item, hence activeFocus.
Rectangle {
    id: root

    property string thumb
    property string title
    property real progress: 0   // 0..1, 0 = no bar
    property bool watched: false
    property bool downloaded: false   // a copy is on the Freebox: blue tick, left of the green one
    property bool downloading: false  // ...still coming (download or Plex conversion): the tick is yellow
    signal imageDone()

    width: 150
    height: 225
    color: "#26262c"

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
        source: Plex.imageUrl(root.thumb, root.width, root.height)
        sourceSize.width: root.width
        sourceSize.height: root.height
        asynchronous: true
        cache: true
        smooth: false
        fillMode: Image.PreserveAspectCrop
        onStatusChanged: if (status === Image.Ready || status === Image.Error) root.imageDone()
    }

    Rectangle {
        visible: root.progress > 0
        y: root.height - height
        width: root.width * Math.min(root.progress, 1)
        height: 6
        color: "#E5A00D"
    }

    Tick {   // watched badge
        id: seen
        visible: root.watched
        anchors { top: parent.top; right: parent.right; margins: 6 }
    }
    Tick {   // on the Freebox disk
        visible: root.downloaded
        color: root.downloading ? "#E5A00D" : "#1F6FD6"
        icon: "../images/download.png"
        anchors { top: parent.top; right: root.watched ? seen.left : parent.right; margins: 6 }
    }

    // Drawn over the image (a parent's own border is hidden by its children); fixed image size = no re-layout on focus.
    Rectangle {
        visible: root.activeFocus
        width: root.width
        height: root.height
        color: "transparent"
        border.color: "#E5A00D"
        border.width: 4
    }

    Text {
        y: root.height + 6
        width: root.width
        text: root.title
        textFormat: Text.PlainText   // server titles: no rich text (an <img> would be fetched)
        elide: Text.ElideRight
        color: root.activeFocus ? "white" : "#b4b4bc"
        font.pixelSize: 22
    }
}
