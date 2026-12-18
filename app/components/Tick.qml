import QtQuick 2.7

// Tick badge: green check = "vu"; callers set the blue colour and download icon for "copie sur la Freebox".
Rectangle {
    width: 26
    height: 26
    radius: 13
    color: "#2BA84A"
    property url icon: "../images/check.png"
    Image {
        anchors.centerIn: parent
        source: icon
        smooth: false
    }
}
