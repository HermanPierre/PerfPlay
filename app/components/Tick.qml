import QtQuick 2.7

// Tick badge: green = "vu"; callers set color: "#1F6FD6" (blue) for "copie sur la Freebox".
Rectangle {
    width: 26
    height: 26
    radius: 13
    color: "#2BA84A"
    Image {
        anchors.centerIn: parent
        source: "../images/check.png"
        smooth: false
    }
}
