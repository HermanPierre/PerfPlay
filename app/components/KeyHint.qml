import QtQuick 2.7

// Remote-key hints drawn like the Freebox remote buttons: keys: [{key: "green", text: "menu"}, ...]
// key: red | green | yellow | blue | ok | back | leftright | updown | digits
Row {
    id: root
    property var keys: []
    property color textColor: "#B0B0B8"
    property int fontSize: 22
    spacing: 22

    Repeater {
        model: root.keys
        Row {
            spacing: 8
            Rectangle {
                id: cap
                readonly property string k: modelData.key
                readonly property string fill: ({ red: "#E2231A", green: "#2BA84A", yellow: "#F2C200", blue: "#1F6FD6" })[k] || ""
                readonly property string glyph: k === "back" || k === "leftright" || k === "updown" ? "../images/key-" + k + ".png" : ""
                anchors.verticalCenter: parent.verticalCenter
                width: fill ? 24 : Math.max(36, (glyph ? icon.width : label.width) + 16)
                height: 24
                radius: fill ? 12 : 6
                color: fill || "#3A3A40"
                border.width: fill ? 0 : 1
                border.color: "#8A8A92"
                Text {
                    id: label
                    visible: !cap.fill && !cap.glyph
                    anchors.centerIn: parent
                    text: cap.k === "ok" ? "OK" : cap.k === "digits" ? "0-9" : ""
                    color: "white"
                    font.pixelSize: 15
                    font.bold: true
                }
                Image {
                    id: icon
                    visible: cap.glyph !== ""
                    anchors.centerIn: parent
                    source: cap.glyph
                    smooth: false
                }
            }
            Text {
                anchors.verticalCenter: parent.verticalCenter
                text: modelData.text
                color: root.textColor
                font.pixelSize: root.fontSize
            }
        }
    }
}
