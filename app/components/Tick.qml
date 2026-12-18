import QtQuick 2.7

// Green tick: "vu" on posters, "téléchargé sur la Freebox" on the download button.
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
