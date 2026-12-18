import QtQuick 2.7
import QtQuick.Window 2.2

// Draws app/icon.png, the FreeStore / "Mes Applications" icon (150x150 like Free's appletrailers sample):
//   /opt/homebrew/opt/qt@5/bin/qmlscene tools/make_icon.qml
// The app's colours: page background, focus yellow play sign, white name.
Window {
    id: w
    width: 150
    height: 150
    visible: true
    color: "#00000000"

    Rectangle {
        id: icon
        anchors.fill: parent
        radius: 26
        color: "#101014"
        border.color: "#2a2a32"
        border.width: 2

        Canvas {   // ▶ with two speed lines
            x: 0; y: 18; width: 150; height: 76
            onPaint: {
                var c = getContext("2d");
                c.fillStyle = "#E5A00D";
                c.beginPath();
                c.moveTo(62, 6); c.lineTo(62, 70); c.lineTo(114, 38); c.closePath();
                c.fill();
                c.fillRect(30, 26, 24, 7);
                c.fillRect(38, 43, 16, 7);
            }
        }
        Text {
            anchors { horizontalCenter: parent.horizontalCenter; bottom: parent.bottom; bottomMargin: 18 }
            text: "PerfPlay"
            color: "white"
            font { pixelSize: 30; bold: true }
        }
    }

    Timer {
        interval: 300
        running: true
        onTriggered: icon.grabToImage(function (r) {
            r.saveToFile(decodeURIComponent(Qt.resolvedUrl("../app/icon.png").toString().replace("file://", "")));
            Qt.quit();
        })
    }
}
